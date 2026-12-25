import 'dart:async';
import 'dart:convert';

import 'package:core/core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Immutable pair holding a cached per-chart symmetric [key] alongside its
/// rotation identifier [keyId].
@immutable
class StoredChartKey {
  final String keyId;
  final SecretKey key;

  const StoredChartKey({required this.keyId, required this.key});

  /// Intentionally omits key material so logs never print secrets.
  @override
  String toString() => 'StoredChartKey(keyId: $keyId)';
}

/// Abstract device-local secure key and security-preference storage.
///
/// Backed by OS Keychain / Android Keystore (or browser `sessionStorage` on
/// Web) via [SecureKeyStoreService], with [InMemoryKeyStoreService] available
/// for unit and widget tests.
abstract class KeyStoreService {
  /// Synchronously returns the last known App Lock setting if already loaded,
  /// or `null` before [isAppLockEnabled] has completed at least once.
  bool? get cachedAppLockEnabled;

  /// Broadcast stream emitting whenever the App Lock preference changes.
  Stream<bool> get appLockEnabledChanges;

  /// Persists the 256-bit User Master Key (UMK) cached for [userId].
  Future<void> saveUserMasterKey({
    required String userId,
    required SecretKey key,
  });

  /// Reads the cached 256-bit UMK for [userId], or `null` if absent/corrupt.
  Future<SecretKey?> readUserMasterKey(String userId);

  /// Removes the cached UMK for [userId].
  Future<void> deleteUserMasterKey(String userId);

  /// Persists the 256-bit per-chart key and [keyId] cached for [chartId].
  Future<void> saveChartKey({
    required String chartId,
    required String keyId,
    required SecretKey key,
  });

  /// Reads the cached per-chart key for [chartId], or `null` if absent/corrupt.
  Future<StoredChartKey?> readChartKey(String chartId);

  /// Removes the cached per-chart key for [chartId].
  Future<void> deleteChartKey(String chartId);

  /// Persists the 256-bit encryption key for the local SQLCipher database.
  Future<void> saveLocalDatabaseKey(SecretKey key);

  /// Reads the local SQLCipher database key, or `null` if not configured.
  Future<SecretKey?> readLocalDatabaseKey();

  /// Removes the local SQLCipher database key.
  Future<void> deleteLocalDatabaseKey();

  /// Reads whether Biometric/PIN App Lock is enabled on this device.
  Future<bool> isAppLockEnabled();

  /// Persists whether Biometric/PIN App Lock is enabled on this device.
  Future<void> setAppLockEnabled(bool enabled);

  /// Deletes all cached cloud keys (UMKs and Chart Keys) on sign-out while
  /// preserving local-only database keys and device preferences.
  Future<void> clearCloudKeys();

  /// Deletes all keys and security preferences stored by this service.
  Future<void> clearAll();

  /// Releases internal stream resources when this instance is no longer needed.
  void dispose();
}

final RegExp _controlOrWhitespaceRegex = RegExp(r'[\s\x00-\x1F\x7F]');

void _validateStorageIdentifier(String value, String name) {
  if (value.isEmpty ||
      value != value.trim() ||
      value == '.' ||
      value == '..' ||
      value.contains('/') ||
      value.contains(':') ||
      _controlOrWhitespaceRegex.hasMatch(value)) {
    throw ArgumentError.value(
      value,
      name,
      '$name must be non-empty without whitespace, control chars, "/", ":", '
      'or dot-segments.',
    );
  }
}

Future<Uint8List> _extractValidatedKeyBytes(SecretKey key) async {
  final bytes = await key.extractBytes();
  if (bytes.length != PetalCrypto.keyLengthBytes) {
    throw ArgumentError.value(
      bytes.length,
      'key',
      'Expected a ${PetalCrypto.keyLengthBytes}-byte symmetric key.',
    );
  }
  return Uint8List.fromList(bytes);
}

void _zeroBytes(Uint8List bytes) {
  bytes.fillRange(0, bytes.length, 0);
}

/// Hardware-backed [KeyStoreService] built on `flutter_secure_storage`.
///
/// - **Android**: AES-256-GCM encrypted storage wrapped by Android Keystore
///   with `resetOnError: false` so transient Keystore errors never silently
///   wipe `local_db_key` or `app_lock_enabled`.
/// - **iOS**: Keychain with `first_unlock_this_device` and
///   `synchronizable: false` (never backed up to iCloud/iTunes, readable by
///   background notification handlers after first device unlock).
/// - **macOS**: Keychain with `first_unlock_this_device`,
///   `synchronizable: false`, and `usesDataProtectionKeychain: false` so local
///   and ad-hoc builds operate without `-34018` missing-entitlement failures.
/// - **Web**: `sessionStorage`-backed storage so keys clear automatically when
///   the browser tab closes (note: tab-scoped, not XSS-proof).
class SecureKeyStoreService implements KeyStoreService {
  static const String _namespacePrefix = 'petalcount.v1.';
  static const String _umkPrefix = 'petalcount.v1.umk.';
  static const String _chartKeyPrefix = 'petalcount.v1.ck.';
  static const String _cloudKeyIndexName = 'petalcount.v1.cloud_key_index';
  static const String _localDbKeyName = 'petalcount.v1.local_db_key';
  static const String _appLockEnabledKey = 'petalcount.v1.app_lock_enabled';

  static const FlutterSecureStorage _defaultStorage = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: false, migrateWithBackup: true),
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
      synchronizable: false,
    ),
    mOptions: MacOsOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
      synchronizable: false,
      usesDataProtectionKeychain: false,
    ),
    webOptions: WebOptions(
      dbName: 'PetalCountKeyStore',
      publicKey: 'PetalCountKeyStore',
      useSessionStorage: true,
    ),
  );

  final FlutterSecureStorage _storage;
  final AppLogger? logger;
  final StreamController<bool> _appLockController =
      StreamController<bool>.broadcast();
  bool? _cachedAppLockEnabled;
  int _appLockWriteGeneration = 0;
  Future<void> _cloudIndexQueue = Future<void>.value();

  SecureKeyStoreService({FlutterSecureStorage? storage, this.logger})
    : _storage = storage ?? _defaultStorage;

  Future<T> _withCloudIndexLock<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _cloudIndexQueue = _cloudIndexQueue.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  @override
  bool? get cachedAppLockEnabled => _cachedAppLockEnabled;

  @override
  Stream<bool> get appLockEnabledChanges => _appLockController.stream;

  @override
  Future<void> saveUserMasterKey({
    required String userId,
    required SecretKey key,
  }) async {
    _validateStorageIdentifier(userId, 'userId');
    final storageKey = '$_umkPrefix$userId';
    final bytes = await _extractValidatedKeyBytes(key);
    try {
      await _storage.write(
        key: storageKey,
        value: PetalCrypto.encodeBase64Url(bytes),
      );
      await _trackCloudKey(storageKey);
    } finally {
      _zeroBytes(bytes);
    }
  }

  @override
  Future<SecretKey?> readUserMasterKey(String userId) async {
    _validateStorageIdentifier(userId, 'userId');
    return _readSecretKey('$_umkPrefix$userId');
  }

  @override
  Future<void> deleteUserMasterKey(String userId) async {
    _validateStorageIdentifier(userId, 'userId');
    final storageKey = '$_umkPrefix$userId';
    await _storage.delete(key: storageKey);
    await _untrackCloudKey(storageKey);
  }

  @override
  Future<void> saveChartKey({
    required String chartId,
    required String keyId,
    required SecretKey key,
  }) async {
    _validateStorageIdentifier(chartId, 'chartId');
    _validateStorageIdentifier(keyId, 'keyId');
    final storageKey = '$_chartKeyPrefix$chartId';
    final bytes = await _extractValidatedKeyBytes(key);
    try {
      final payload = jsonEncode({
        'keyId': keyId,
        'key': PetalCrypto.encodeBase64Url(bytes),
      });
      await _storage.write(key: storageKey, value: payload);
      await _trackCloudKey(storageKey);
    } finally {
      _zeroBytes(bytes);
    }
  }

  @override
  Future<StoredChartKey?> readChartKey(String chartId) async {
    _validateStorageIdentifier(chartId, 'chartId');
    final raw = await _storage.read(key: '$_chartKeyPrefix$chartId');
    if (raw == null || raw.isEmpty) return null;

    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final keyId = decoded['keyId'];
      final encodedKey = decoded['key'];
      if (keyId is! String ||
          keyId.trim().isEmpty ||
          encodedKey is! String ||
          encodedKey.isEmpty) {
        return null;
      }
      final keyBytes = PetalCrypto.decodeBase64Url(encodedKey);
      if (keyBytes.length != PetalCrypto.keyLengthBytes) {
        _zeroBytes(keyBytes);
        return null;
      }
      return StoredChartKey(keyId: keyId, key: SecretKey(keyBytes));
    } catch (_) {
      logger?.warning(
        'Corrupt cached chart key entry ignored',
        category: 'security',
      );
      return null;
    }
  }

  @override
  Future<void> deleteChartKey(String chartId) async {
    _validateStorageIdentifier(chartId, 'chartId');
    final storageKey = '$_chartKeyPrefix$chartId';
    await _storage.delete(key: storageKey);
    await _untrackCloudKey(storageKey);
  }

  @override
  Future<void> saveLocalDatabaseKey(SecretKey key) async {
    final bytes = await _extractValidatedKeyBytes(key);
    try {
      await _storage.write(
        key: _localDbKeyName,
        value: PetalCrypto.encodeBase64Url(bytes),
      );
    } finally {
      _zeroBytes(bytes);
    }
  }

  @override
  Future<SecretKey?> readLocalDatabaseKey() async {
    return _readSecretKey(_localDbKeyName);
  }

  @override
  Future<void> deleteLocalDatabaseKey() async {
    await _storage.delete(key: _localDbKeyName);
  }

  @override
  Future<bool> isAppLockEnabled() async {
    final generationAtStart = _appLockWriteGeneration;
    final raw = await _storage.read(key: _appLockEnabledKey);
    final enabled = raw == 'true';
    if (generationAtStart == _appLockWriteGeneration) {
      _cachedAppLockEnabled = enabled;
      return enabled;
    }
    return _cachedAppLockEnabled ?? enabled;
  }

  @override
  Future<void> setAppLockEnabled(bool enabled) async {
    _appLockWriteGeneration++;
    await _storage.write(
      key: _appLockEnabledKey,
      value: enabled ? 'true' : 'false',
    );
    _cachedAppLockEnabled = enabled;
    if (!_appLockController.isClosed) {
      _appLockController.add(enabled);
    }
  }

  @override
  Future<void> clearCloudKeys() {
    // Serialize index operations and delete tracked cloud keys via the
    // dedicated non-secret index so `local_db_key` is never decrypted into
    // Dart heap memory on sign-out.
    return _withCloudIndexLock(() async {
      final tracked = await _readCloudKeyIndex();
      for (final key in tracked) {
        if (key.startsWith(_umkPrefix) || key.startsWith(_chartKeyPrefix)) {
          await _storage.delete(key: key);
        }
      }
      await _storage.delete(key: _cloudKeyIndexName);
    });
  }

  @override
  Future<void> clearAll() async {
    _appLockWriteGeneration++;
    await clearCloudKeys();
    await _storage.delete(key: _localDbKeyName);
    await _storage.delete(key: _appLockEnabledKey);

    // Best-effort cleanup of any legacy/untracked entries in our namespace
    // without touching keys owned by other plugins.
    try {
      final all = await _storage.readAll();
      final keysToDelete = all.keys
          .where((key) => key.startsWith(_namespacePrefix))
          .toList();
      for (final key in keysToDelete) {
        await _storage.delete(key: key);
      }
    } catch (_) {
      logger?.warning(
        'Secondary namespace sweep failed during clearAll',
        category: 'security',
      );
    }

    _cachedAppLockEnabled = false;
    if (!_appLockController.isClosed) {
      _appLockController.add(false);
    }
  }

  @override
  void dispose() {
    if (!_appLockController.isClosed) {
      _appLockController.close();
    }
  }

  Future<Set<String>> _readCloudKeyIndex() async {
    final raw = await _storage.read(key: _cloudKeyIndexName);
    if (raw == null || raw.isEmpty) return <String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <String>{};
      return decoded.whereType<String>().toSet();
    } catch (_) {
      return <String>{};
    }
  }

  Future<void> _trackCloudKey(String storageKey) {
    return _withCloudIndexLock(() async {
      final index = await _readCloudKeyIndex();
      if (index.add(storageKey)) {
        await _storage.write(
          key: _cloudKeyIndexName,
          value: jsonEncode(index.toList()),
        );
      }
    });
  }

  Future<void> _untrackCloudKey(String storageKey) {
    return _withCloudIndexLock(() async {
      final index = await _readCloudKeyIndex();
      if (index.remove(storageKey)) {
        if (index.isEmpty) {
          await _storage.delete(key: _cloudKeyIndexName);
        } else {
          await _storage.write(
            key: _cloudKeyIndexName,
            value: jsonEncode(index.toList()),
          );
        }
      }
    });
  }

  Future<SecretKey?> _readSecretKey(String storageKey) async {
    final raw = await _storage.read(key: storageKey);
    if (raw == null || raw.isEmpty) return null;

    try {
      final bytes = PetalCrypto.decodeBase64Url(raw);
      if (bytes.length != PetalCrypto.keyLengthBytes) {
        _zeroBytes(bytes);
        return null;
      }
      return SecretKey(bytes);
    } catch (_) {
      logger?.warning(
        'Corrupt cached symmetric key entry ignored',
        category: 'security',
      );
      return null;
    }
  }
}

/// Pure in-memory [KeyStoreService] for unit/widget tests and fallback when
/// platform secure storage is unavailable.
class InMemoryKeyStoreService implements KeyStoreService {
  final Map<String, Uint8List> _userMasterKeys = {};
  final Map<String, ({String keyId, Uint8List bytes})> _chartKeys = {};
  Uint8List? _localDatabaseKey;
  bool _appLockEnabled;
  final StreamController<bool> _appLockController =
      StreamController<bool>.broadcast();

  InMemoryKeyStoreService({bool initialAppLockEnabled = false})
    : _appLockEnabled = initialAppLockEnabled;

  @override
  bool? get cachedAppLockEnabled => _appLockEnabled;

  @override
  Stream<bool> get appLockEnabledChanges => _appLockController.stream;

  @override
  Future<void> saveUserMasterKey({
    required String userId,
    required SecretKey key,
  }) async {
    _validateStorageIdentifier(userId, 'userId');
    final previous = _userMasterKeys[userId];
    _userMasterKeys[userId] = await _extractValidatedKeyBytes(key);
    if (previous != null) _zeroBytes(previous);
  }

  @override
  Future<SecretKey?> readUserMasterKey(String userId) async {
    _validateStorageIdentifier(userId, 'userId');
    final bytes = _userMasterKeys[userId];
    return bytes == null ? null : SecretKey(Uint8List.fromList(bytes));
  }

  @override
  Future<void> deleteUserMasterKey(String userId) async {
    _validateStorageIdentifier(userId, 'userId');
    final removed = _userMasterKeys.remove(userId);
    if (removed != null) _zeroBytes(removed);
  }

  @override
  Future<void> saveChartKey({
    required String chartId,
    required String keyId,
    required SecretKey key,
  }) async {
    _validateStorageIdentifier(chartId, 'chartId');
    _validateStorageIdentifier(keyId, 'keyId');
    final previous = _chartKeys[chartId];
    final bytes = await _extractValidatedKeyBytes(key);
    _chartKeys[chartId] = (keyId: keyId, bytes: bytes);
    if (previous != null) _zeroBytes(previous.bytes);
  }

  @override
  Future<StoredChartKey?> readChartKey(String chartId) async {
    _validateStorageIdentifier(chartId, 'chartId');
    final entry = _chartKeys[chartId];
    if (entry == null) return null;
    return StoredChartKey(
      keyId: entry.keyId,
      key: SecretKey(Uint8List.fromList(entry.bytes)),
    );
  }

  @override
  Future<void> deleteChartKey(String chartId) async {
    _validateStorageIdentifier(chartId, 'chartId');
    final removed = _chartKeys.remove(chartId);
    if (removed != null) _zeroBytes(removed.bytes);
  }

  @override
  Future<void> saveLocalDatabaseKey(SecretKey key) async {
    final previous = _localDatabaseKey;
    _localDatabaseKey = await _extractValidatedKeyBytes(key);
    if (previous != null) _zeroBytes(previous);
  }

  @override
  Future<SecretKey?> readLocalDatabaseKey() async {
    final bytes = _localDatabaseKey;
    return bytes == null ? null : SecretKey(Uint8List.fromList(bytes));
  }

  @override
  Future<void> deleteLocalDatabaseKey() async {
    final previous = _localDatabaseKey;
    _localDatabaseKey = null;
    if (previous != null) _zeroBytes(previous);
  }

  @override
  Future<bool> isAppLockEnabled() async => _appLockEnabled;

  @override
  Future<void> setAppLockEnabled(bool enabled) async {
    _appLockEnabled = enabled;
    if (!_appLockController.isClosed) {
      _appLockController.add(enabled);
    }
  }

  @override
  Future<void> clearCloudKeys() async {
    for (final bytes in _userMasterKeys.values) {
      _zeroBytes(bytes);
    }
    _userMasterKeys.clear();
    for (final entry in _chartKeys.values) {
      _zeroBytes(entry.bytes);
    }
    _chartKeys.clear();
  }

  @override
  Future<void> clearAll() async {
    await clearCloudKeys();
    await deleteLocalDatabaseKey();
    _appLockEnabled = false;
    if (!_appLockController.isClosed) {
      _appLockController.add(false);
    }
  }

  @override
  void dispose() {
    if (!_appLockController.isClosed) {
      _appLockController.close();
    }
  }
}
