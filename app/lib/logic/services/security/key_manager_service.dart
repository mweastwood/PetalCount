import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:core/core.dart';
import 'package:flutter/foundation.dart';

import '../../app_config.dart';
import 'key_store_service.dart';
import 'passkey_prf_service.dart';

/// Lifecycle state of the signed-in user's End-to-End Encryption User Master
/// Key (UMK).
enum UserKeyStatus {
  /// Key management is not required (e.g. non-cloud / in-memory test preview).
  notRequired,

  /// Resolving `users/{uid}` and local [KeyStoreService] cache.
  loading,

  /// User has not completed E2EE key onboarding yet (`e2eeReady != true`).
  needsSetup,

  /// User has E2EE wraps on `users/{uid}`, but UMK is not cached on this
  /// device (new device or post sign-out).
  needsUnlock,

  /// User Master Key is unlocked and cached in memory + [KeyStoreService].
  unlocked,

  /// Transient failure reading E2EE profile or local keystore (fail closed).
  error,
}

/// Thrown when initial E2EE setup races with another device that has already
/// initialized `e2eeReady == true` on `users/{uid}`.
class E2eeAlreadyInitializedException implements Exception {
  final String message;

  const E2eeAlreadyInitializedException([
    this.message =
        'Encryption was already set up on another device. Please unlock with '
        'your Passkey or Recovery Key.',
  ]);

  @override
  String toString() => 'E2eeAlreadyInitializedException: $message';
}

/// Non-sensitive E2EE key-wrapping metadata stored on `users/{uid}`.
@immutable
class UserE2eeProfile {
  static const int currentE2eeVersion = 1;

  final bool e2eeReady;
  final int e2eeVersion;
  final EncryptedEnvelope? umkRecoveryWrap;
  final EncryptedEnvelope? umkPasskeyWrap;
  final String? umkPasskeyCredentialId;
  final String? umkPasskeyPrfSalt;
  final String? umkPasskeyRpId;

  const UserE2eeProfile({
    required this.e2eeReady,
    this.e2eeVersion = currentE2eeVersion,
    this.umkRecoveryWrap,
    this.umkPasskeyWrap,
    this.umkPasskeyCredentialId,
    this.umkPasskeyPrfSalt,
    this.umkPasskeyRpId,
  });

  const UserE2eeProfile.uninitialized()
    : e2eeReady = false,
      e2eeVersion = currentE2eeVersion,
      umkRecoveryWrap = null,
      umkPasskeyWrap = null,
      umkPasskeyCredentialId = null,
      umkPasskeyPrfSalt = null,
      umkPasskeyRpId = null;

  bool get hasPasskeyWrap =>
      umkPasskeyWrap != null &&
      umkPasskeyCredentialId != null &&
      umkPasskeyCredentialId!.isNotEmpty &&
      umkPasskeyPrfSalt != null &&
      umkPasskeyPrfSalt!.isNotEmpty;

  factory UserE2eeProfile.fromMap(Map<String, dynamic>? data) {
    if (data == null) return const UserE2eeProfile.uninitialized();
    final e2eeReady = data['e2eeReady'] == true;
    final e2eeVersion =
        (data['e2eeVersion'] as num?)?.toInt() ?? currentE2eeVersion;

    EncryptedEnvelope? parseEnvelope(Object? raw) {
      if (raw is! Map) return null;
      final map = Map<String, dynamic>.from(raw);
      if (!EncryptedEnvelope.isEncryptedDocument(map)) return null;
      try {
        return EncryptedEnvelope.fromMap(map);
      } on FormatException {
        return null;
      }
    }

    return UserE2eeProfile(
      e2eeReady: e2eeReady,
      e2eeVersion: e2eeVersion,
      umkRecoveryWrap: parseEnvelope(data['umkRecoveryWrap']),
      umkPasskeyWrap: parseEnvelope(data['umkPasskeyWrap']),
      umkPasskeyCredentialId: data['umkPasskeyCredentialId'] as String?,
      umkPasskeyPrfSalt: data['umkPasskeyPrfSalt'] as String?,
      umkPasskeyRpId: data['umkPasskeyRpId'] as String?,
    );
  }

  Map<String, dynamic> toFirestoreMap() {
    return {
      'e2eeReady': e2eeReady,
      'e2eeVersion': e2eeVersion,
      if (umkRecoveryWrap != null) 'umkRecoveryWrap': umkRecoveryWrap!.toMap(),
      if (umkPasskeyWrap != null) 'umkPasskeyWrap': umkPasskeyWrap!.toMap(),
      if (umkPasskeyCredentialId != null)
        'umkPasskeyCredentialId': umkPasskeyCredentialId,
      if (umkPasskeyPrfSalt != null) 'umkPasskeyPrfSalt': umkPasskeyPrfSalt,
      if (umkPasskeyRpId != null) 'umkPasskeyRpId': umkPasskeyRpId,
    };
  }

  UserE2eeProfile copyWithPasskey({
    required EncryptedEnvelope passkeyWrap,
    required String credentialId,
    required String prfSalt,
    required String rpId,
  }) {
    return UserE2eeProfile(
      e2eeReady: e2eeReady,
      e2eeVersion: e2eeVersion,
      umkRecoveryWrap: umkRecoveryWrap,
      umkPasskeyWrap: passkeyWrap,
      umkPasskeyCredentialId: credentialId,
      umkPasskeyPrfSalt: prfSalt,
      umkPasskeyRpId: rpId,
    );
  }

  @override
  String toString() =>
      'UserE2eeProfile(e2eeReady: $e2eeReady, version: $e2eeVersion, hasPasskeyWrap: $hasPasskeyWrap)';
}

/// Ephemeral in-memory key material prepared during onboarding before the user
/// confirms they have saved their Recovery Key.
@immutable
class KeySetupDraft {
  final String userId;
  final SecretKey userMasterKey;
  final SecretKey recoveryKey;
  final String formattedRecoveryKey;

  const KeySetupDraft({
    required this.userId,
    required this.userMasterKey,
    required this.recoveryKey,
    required this.formattedRecoveryKey,
  });

  /// Intentionally redacts all key material.
  @override
  String toString() => 'KeySetupDraft(userId: $userId)';
}

/// Abstract remote persistence for a user's wrapped UMK metadata (`users/{uid}`).
abstract class UserKeyRemoteStore {
  Future<UserE2eeProfile> readProfile(String userId);

  /// Transactionally writes the initial E2EE profile on `users/{uid}`, throwing
  /// [E2eeAlreadyInitializedException] if `e2eeReady == true` already exists.
  Future<void> saveInitialProfile(String userId, UserE2eeProfile profile);

  /// Updates an existing E2EE profile (e.g. adding or replacing a Passkey wrap).
  Future<void> saveProfile(String userId, UserE2eeProfile profile);
}

/// Firestore implementation storing E2EE wraps on `users/{uid}` with `merge: true`.
class FirestoreUserKeyRemoteStore implements UserKeyRemoteStore {
  final FirebaseFirestore? _firestoreInstance;

  FirestoreUserKeyRemoteStore({FirebaseFirestore? firestore})
    : _firestoreInstance = firestore;

  FirebaseFirestore get _db => _firestoreInstance ?? FirebaseFirestore.instance;

  @override
  Future<UserE2eeProfile> readProfile(String userId) async {
    final doc = await _db.collection('users').doc(userId).get();
    return UserE2eeProfile.fromMap(doc.exists ? doc.data() : null);
  }

  @override
  Future<void> saveInitialProfile(
    String userId,
    UserE2eeProfile profile,
  ) async {
    final userRef = _db.collection('users').doc(userId);
    await _db.runTransaction((tx) async {
      final snap = await tx.get(userRef);
      final existing = UserE2eeProfile.fromMap(
        snap.exists ? snap.data() : null,
      );
      if (existing.e2eeReady && existing.umkRecoveryWrap != null) {
        throw const E2eeAlreadyInitializedException();
      }
      tx.set(userRef, profile.toFirestoreMap(), SetOptions(merge: true));
    });
  }

  @override
  Future<void> saveProfile(String userId, UserE2eeProfile profile) async {
    await _db
        .collection('users')
        .doc(userId)
        .set(profile.toFirestoreMap(), SetOptions(merge: true));
  }
}

/// In-memory [UserKeyRemoteStore] for deterministic unit and widget tests.
class InMemoryUserKeyRemoteStore implements UserKeyRemoteStore {
  final Map<String, UserE2eeProfile> _profiles = {};
  Exception? nextReadError;
  Exception? nextWriteError;

  @override
  Future<UserE2eeProfile> readProfile(String userId) async {
    if (nextReadError != null) {
      final err = nextReadError!;
      nextReadError = null;
      throw err;
    }
    return _profiles[userId] ?? const UserE2eeProfile.uninitialized();
  }

  @override
  Future<void> saveInitialProfile(
    String userId,
    UserE2eeProfile profile,
  ) async {
    if (nextWriteError != null) {
      final err = nextWriteError!;
      nextWriteError = null;
      throw err;
    }
    final existing = _profiles[userId];
    if (existing != null &&
        existing.e2eeReady &&
        existing.umkRecoveryWrap != null) {
      throw const E2eeAlreadyInitializedException();
    }
    _profiles[userId] = profile;
  }

  @override
  Future<void> saveProfile(String userId, UserE2eeProfile profile) async {
    if (nextWriteError != null) {
      final err = nextWriteError!;
      nextWriteError = null;
      throw err;
    }
    _profiles[userId] = profile;
  }

  void seedProfile(String userId, UserE2eeProfile profile) {
    _profiles[userId] = profile;
  }
}

/// Manages the User Master Key (UMK) lifecycle: onboarding setup (Passkey PRF
/// + mandatory Recovery Key), new-device unlock, optional post-onboarding
/// Passkey enrollment, and sign-out lock/wipe.
class KeyManagerService extends ChangeNotifier {
  static const String _recoveryWrappingKeyId = 'recovery:v1';

  final KeyStoreService _keyStore;
  final PasskeyPrfService _passkeyPrf;
  final UserKeyRemoteStore _remoteStore;
  final AppLogger? logger;

  UserKeyStatus _status = UserKeyStatus.loading;
  String? _activeUserId;
  UserE2eeProfile? _activeProfile;
  SecretKey? _cachedUmk;
  String? _lastErrorMessage;
  int _syncGeneration = 0;

  KeyManagerService({
    required this._keyStore,
    required this._passkeyPrf,
    required this._remoteStore,
    this.logger,
  });

  /// Constructs an enforcing [KeyManagerService] locked in a fail-closed error
  /// state (used when cloud key-manager initialization fails unexpectedly).
  factory KeyManagerService.failed({
    required KeyStoreService keyStore,
    required PasskeyPrfService passkeyPrf,
    required String errorMessage,
    AppLogger? logger,
  }) {
    final service = KeyManagerService(
      keyStore: keyStore,
      passkeyPrf: passkeyPrf,
      remoteStore: _AlwaysFailingUserKeyRemoteStore(errorMessage),
      logger: logger,
    );
    service._status = UserKeyStatus.error;
    service._lastErrorMessage = errorMessage;
    return service;
  }

  /// Whether this key manager enforces E2EE setup/unlock before entering the app.
  bool get isEnforced => true;

  UserKeyStatus get status => _status;
  String? get activeUserId => _activeUserId;
  UserE2eeProfile? get activeProfile => _activeProfile;
  SecretKey? get cachedUserMasterKey => _cachedUmk;
  String? get lastErrorMessage => _lastErrorMessage;
  PasskeyPrfService get passkeyPrf => _passkeyPrf;

  static String recoveryWrapContext(String userId) => 'umk:recovery:$userId';

  static String passkeyWrapContext(String userId, String credentialId) =>
      'umk:passkey:$userId:$credentialId';

  /// Synchronizes key state for signed-in [userId] by checking `users/{uid}`
  /// and the device's [KeyStoreService].
  Future<void> syncForUser(String userId) async {
    final generation = ++_syncGeneration;
    _activeUserId = userId;
    _cachedUmk = null;
    _activeProfile = null;
    _lastErrorMessage = null;
    _status = UserKeyStatus.loading;
    notifyListeners();

    try {
      final profile = await _remoteStore.readProfile(userId);
      if (generation != _syncGeneration) return;
      _activeProfile = profile;

      if (!profile.e2eeReady || profile.umkRecoveryWrap == null) {
        _status = UserKeyStatus.needsSetup;
        notifyListeners();
        return;
      }

      final cached = await _keyStore.readUserMasterKey(userId);
      if (generation != _syncGeneration) return;

      if (cached != null) {
        _cachedUmk = cached;
        _status = UserKeyStatus.unlocked;
      } else {
        _status = UserKeyStatus.needsUnlock;
      }
      notifyListeners();
    } catch (e, st) {
      if (generation != _syncGeneration) return;
      logger?.error(
        'Failed to synchronize E2EE key state for user',
        category: 'security',
        error: e,
        stackTrace: st,
      );
      _lastErrorMessage =
          'Could not verify your encryption key status. Please check your '
          'connection and retry.';
      _status = UserKeyStatus.error;
      notifyListeners();
    }
  }

  /// Generates fresh 256-bit UMK and Recovery Key material in memory for
  /// [KeySetupScreen]. Nothing is written to Firestore until [completeSetup].
  Future<KeySetupDraft> createSetupDraft(String userId) async {
    final umk = await PetalCrypto.generateRandomKey();
    final recoveryKey = await PetalCrypto.generateRandomKey();
    final formatted = await RecoveryKeyCodec.encode(recoveryKey);
    return KeySetupDraft(
      userId: userId,
      userMasterKey: umk,
      recoveryKey: recoveryKey,
      formattedRecoveryKey: formatted,
    );
  }

  /// Wraps the UMK from [draft] with the mandatory Recovery Key and optional
  /// Passkey PRF wrapping key, verifies round-trip decryption in memory,
  /// transactionally persists the initial wraps on `users/{uid}`, and caches
  /// UMK in [KeyStoreService].
  ///
  /// Aborts cleanly without persisting UMK into [KeyStoreService] if the user
  /// signs out or switches accounts while setup is in flight.
  Future<void> completeSetup({
    required KeySetupDraft draft,
    PasskeyPrfRegistrationOutcome? passkeyOutcome,
  }) async {
    if (_activeUserId != null && _activeUserId != draft.userId) {
      return;
    }
    final generation = ++_syncGeneration;
    _activeUserId = draft.userId;

    final recoveryWrap = await PetalCrypto.wrapKey(
      keyToWrap: draft.userMasterKey,
      wrappingKey: draft.recoveryKey,
      wrappingKeyId: _recoveryWrappingKeyId,
      context: recoveryWrapContext(draft.userId),
    );

    // Self-check Recovery Key unwrap in memory before persisting.
    final verifiedRecoveryUmk = await PetalCrypto.unwrapKey(
      wrapped: recoveryWrap,
      wrappingKey: draft.recoveryKey,
      context: recoveryWrapContext(draft.userId),
    );
    await _assertSameKey(draft.userMasterKey, verifiedRecoveryUmk);

    EncryptedEnvelope? passkeyWrap;
    String? passkeyCredId;
    String? passkeySalt;
    String? passkeyRpId;

    if (passkeyOutcome != null && passkeyOutcome.isSucceeded) {
      passkeyCredId = passkeyOutcome.credentialId!;
      passkeySalt = passkeyOutcome.prfSalt!;
      passkeyRpId = passkeyOutcome.rpId!;
      final wrappingKey = passkeyOutcome.wrappingKey!;
      passkeyWrap = await PetalCrypto.wrapKey(
        keyToWrap: draft.userMasterKey,
        wrappingKey: wrappingKey,
        wrappingKeyId: 'passkey:$passkeyCredId',
        context: passkeyWrapContext(draft.userId, passkeyCredId),
      );
      final verifiedPasskeyUmk = await PetalCrypto.unwrapKey(
        wrapped: passkeyWrap,
        wrappingKey: wrappingKey,
        context: passkeyWrapContext(draft.userId, passkeyCredId),
      );
      await _assertSameKey(draft.userMasterKey, verifiedPasskeyUmk);
    }

    if (generation != _syncGeneration) return;

    final profile = UserE2eeProfile(
      e2eeReady: true,
      e2eeVersion: UserE2eeProfile.currentE2eeVersion,
      umkRecoveryWrap: recoveryWrap,
      umkPasskeyWrap: passkeyWrap,
      umkPasskeyCredentialId: passkeyCredId,
      umkPasskeyPrfSalt: passkeySalt,
      umkPasskeyRpId: passkeyRpId,
    );

    await _remoteStore.saveInitialProfile(draft.userId, profile);
    if (generation != _syncGeneration) return;

    await _saveUmkIfGenerationCurrent(
      userId: draft.userId,
      umk: draft.userMasterKey,
      profile: profile,
      generation: generation,
    );
  }

  /// Unlocks the UMK on a new device using the user's registered Passkey PRF.
  Future<PasskeyPrfAuthOutcome> unlockWithPasskey({
    required String userId,
    required String idToken,
  }) async {
    if (_activeUserId != null && _activeUserId != userId) {
      return const PasskeyPrfAuthOutcome(
        status: PasskeyPrfStatus.cancelled,
        errorMessage: 'Active account changed. Please retry.',
      );
    }
    final generation = _syncGeneration;

    final profile = (_activeUserId == userId && _activeProfile != null)
        ? _activeProfile!
        : await _remoteStore.readProfile(userId);
    if (generation != _syncGeneration) {
      return const PasskeyPrfAuthOutcome(
        status: PasskeyPrfStatus.cancelled,
        errorMessage: 'Sign-in session changed before unlock completed.',
      );
    }
    if (!profile.hasPasskeyWrap) {
      return const PasskeyPrfAuthOutcome(
        status: PasskeyPrfStatus.failed,
        errorMessage:
            'No Passkey encryption wrap is configured for this account. '
            'Please unlock with your Recovery Key.',
      );
    }

    final expectedCredId = profile.umkPasskeyCredentialId!;
    final outcome = await _passkeyPrf.authenticateAndDeriveWrappingKey(
      userId: userId,
      idToken: idToken,
      rpId: profile.umkPasskeyRpId ?? AppConfig.webAuthnRpId,
      credentialId: expectedCredId,
      expectedPrfSalt: profile.umkPasskeyPrfSalt,
    );
    if (generation != _syncGeneration) {
      return const PasskeyPrfAuthOutcome(
        status: PasskeyPrfStatus.cancelled,
        errorMessage: 'Sign-in session changed before unlock completed.',
      );
    }
    if (!outcome.isSucceeded) {
      return outcome;
    }

    if (outcome.credentialId != expectedCredId) {
      return const PasskeyPrfAuthOutcome(
        status: PasskeyPrfStatus.failed,
        errorMessage:
            'The selected Passkey does not match this account\'s encrypted '
            'key. Please try again or use your Recovery Key.',
      );
    }

    try {
      final umk = await PetalCrypto.unwrapKey(
        wrapped: profile.umkPasskeyWrap!,
        wrappingKey: outcome.wrappingKey!,
        context: passkeyWrapContext(userId, expectedCredId),
      );
      final persisted = await _saveUmkIfGenerationCurrent(
        userId: userId,
        umk: umk,
        profile: profile,
        generation: generation,
      );
      if (!persisted) {
        return const PasskeyPrfAuthOutcome(
          status: PasskeyPrfStatus.cancelled,
          errorMessage: 'Sign-in session changed before unlock completed.',
        );
      }
      return outcome;
    } on PetalCryptoException catch (e, st) {
      logger?.warning(
        'Passkey PRF wrapping key failed to unwrap UMK',
        category: 'security',
        error: e,
        stackTrace: st,
      );
      return const PasskeyPrfAuthOutcome(
        status: PasskeyPrfStatus.failed,
        errorMessage:
            'Could not decrypt your account key with this Passkey. Please '
            'unlock with your Recovery Key instead.',
      );
    }
  }

  /// Unlocks the UMK using the user's 56-character formatted Recovery Key.
  ///
  /// Throws [FormatException] if the Recovery Key syntax or 24-bit checksum is
  /// invalid, or [PetalCryptoException] if the key does not match this account.
  Future<void> unlockWithRecoveryKey({
    required String userId,
    required String rawRecoveryKey,
  }) async {
    if (_activeUserId != null && _activeUserId != userId) {
      return;
    }
    final generation = _syncGeneration;

    final profile = (_activeUserId == userId && _activeProfile != null)
        ? _activeProfile!
        : await _remoteStore.readProfile(userId);
    if (generation != _syncGeneration) return;
    if (profile.umkRecoveryWrap == null) {
      throw const PetalCryptoException(
        'No Recovery Key wrap is configured for this account.',
      );
    }

    final recoveryKey = await RecoveryKeyCodec.decode(rawRecoveryKey);
    final umk = await PetalCrypto.unwrapKey(
      wrapped: profile.umkRecoveryWrap!,
      wrappingKey: recoveryKey,
      context: recoveryWrapContext(userId),
    );
    if (generation != _syncGeneration) return;

    await _saveUmkIfGenerationCurrent(
      userId: userId,
      umk: umk,
      profile: profile,
      generation: generation,
    );
  }

  /// Enrolls (or replaces) a Passkey PRF wrap for an already-unlocked user
  /// (for example from Settings → Security & Privacy after skipping Passkey
  /// during initial setup or upgrading to a PRF-capable device).
  Future<PasskeyPrfRegistrationOutcome> enrollPasskeyForUnlockedUser({
    required String idToken,
    String? displayName,
  }) async {
    final generation = _syncGeneration;
    final userId = _activeUserId;
    final umk = _cachedUmk;
    final profile = _activeProfile;
    if (userId == null ||
        umk == null ||
        profile == null ||
        _status != UserKeyStatus.unlocked) {
      return const PasskeyPrfRegistrationOutcome(
        status: PasskeyPrfStatus.failed,
        errorMessage:
            'Encryption keys must be unlocked before adding a Passkey.',
      );
    }

    final outcome = await _passkeyPrf.registerAndDeriveWrappingKey(
      userId: userId,
      idToken: idToken,
      displayName: displayName,
      replaceCredentialId: profile.umkPasskeyCredentialId,
      allowReplace: profile.hasPasskeyWrap,
    );
    if (generation != _syncGeneration ||
        _activeUserId != userId ||
        _status != UserKeyStatus.unlocked) {
      return const PasskeyPrfRegistrationOutcome(
        status: PasskeyPrfStatus.cancelled,
        errorMessage: 'Sign-in session changed before Passkey setup finished.',
      );
    }
    if (!outcome.isSucceeded) {
      return outcome;
    }

    final credId = outcome.credentialId!;
    final passkeyWrap = await PetalCrypto.wrapKey(
      keyToWrap: umk,
      wrappingKey: outcome.wrappingKey!,
      wrappingKeyId: 'passkey:$credId',
      context: passkeyWrapContext(userId, credId),
    );
    final verifiedUmk = await PetalCrypto.unwrapKey(
      wrapped: passkeyWrap,
      wrappingKey: outcome.wrappingKey!,
      context: passkeyWrapContext(userId, credId),
    );
    await _assertSameKey(umk, verifiedUmk);

    if (generation != _syncGeneration ||
        _activeUserId != userId ||
        _status != UserKeyStatus.unlocked) {
      return const PasskeyPrfRegistrationOutcome(
        status: PasskeyPrfStatus.cancelled,
        errorMessage: 'Sign-in session changed before Passkey setup finished.',
      );
    }

    final updatedProfile = profile.copyWithPasskey(
      passkeyWrap: passkeyWrap,
      credentialId: credId,
      prfSalt: outcome.prfSalt!,
      rpId: outcome.rpId!,
    );
    await _remoteStore.saveProfile(userId, updatedProfile);
    if (generation != _syncGeneration || _activeUserId != userId) {
      return const PasskeyPrfRegistrationOutcome(
        status: PasskeyPrfStatus.cancelled,
        errorMessage: 'Sign-in session changed before Passkey setup finished.',
      );
    }
    _activeProfile = updatedProfile;
    notifyListeners();
    return outcome;
  }

  /// Clears all in-memory key state (called on sign-out or auth state drop).
  void lock() {
    _syncGeneration++;
    _cachedUmk = null;
    _activeUserId = null;
    _activeProfile = null;
    _lastErrorMessage = null;
    _status = UserKeyStatus.loading;
    notifyListeners();
  }

  /// Persists [umk] into [_keyStore] only if [generation] is still current,
  /// immediately deleting the key again if [lock] or another [syncForUser]
  /// invalidated [generation] while the keystore write was in flight.
  Future<bool> _saveUmkIfGenerationCurrent({
    required String userId,
    required SecretKey umk,
    required UserE2eeProfile profile,
    required int generation,
  }) async {
    if (generation != _syncGeneration) return false;
    await _keyStore.saveUserMasterKey(userId: userId, key: umk);
    if (generation != _syncGeneration) {
      try {
        await _keyStore.deleteUserMasterKey(userId);
      } catch (e, st) {
        logger?.warning(
          'Failed to delete stale UMK written during concurrent sign-out',
          category: 'security',
          error: e,
          stackTrace: st,
        );
      }
      return false;
    }

    _activeUserId = userId;
    _activeProfile = profile;
    _cachedUmk = umk;
    _lastErrorMessage = null;
    _status = UserKeyStatus.unlocked;
    notifyListeners();
    return true;
  }

  Future<void> _assertSameKey(SecretKey a, SecretKey b) async {
    final aBytes = Uint8List.fromList(await a.extractBytes());
    final bBytes = Uint8List.fromList(await b.extractBytes());
    try {
      if (aBytes.length != bBytes.length) {
        throw const PetalCryptoException('Key wrap self-verification failed.');
      }
      var diff = 0;
      for (var i = 0; i < aBytes.length; i++) {
        diff |= aBytes[i] ^ bBytes[i];
      }
      if (diff != 0) {
        throw const PetalCryptoException('Key wrap self-verification failed.');
      }
    } finally {
      aBytes.fillRange(0, aBytes.length, 0);
      bBytes.fillRange(0, bBytes.length, 0);
    }
  }
}

/// Non-enforcing [KeyManagerService] used for non-cloud preview/in-memory
/// database tests so legacy widget tests do not hit cloud E2EE onboarding.
class NoOpKeyManagerService extends KeyManagerService {
  NoOpKeyManagerService()
    : super(
        keyStore: InMemoryKeyStoreService(),
        passkeyPrf: const UnsupportedPasskeyPrfService(),
        remoteStore: InMemoryUserKeyRemoteStore(),
      );

  @override
  bool get isEnforced => false;

  @override
  UserKeyStatus get status => UserKeyStatus.notRequired;

  @override
  Future<void> syncForUser(String userId) async {}

  @override
  void lock() {}
}

class _AlwaysFailingUserKeyRemoteStore implements UserKeyRemoteStore {
  final String message;

  const _AlwaysFailingUserKeyRemoteStore(this.message);

  @override
  Future<UserE2eeProfile> readProfile(String userId) async {
    throw StateError(message);
  }

  @override
  Future<void> saveInitialProfile(
    String userId,
    UserE2eeProfile profile,
  ) async {
    throw StateError(message);
  }

  @override
  Future<void> saveProfile(String userId, UserE2eeProfile profile) async {
    throw StateError(message);
  }
}
