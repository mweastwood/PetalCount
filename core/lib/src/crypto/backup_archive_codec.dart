import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:meta/meta.dart';

import '../models/cycle.dart';
import '../models/notification_preferences.dart';
import '../models/supplement.dart';
import 'petal_crypto.dart';

/// Thrown when decrypting a `.petalbackup` archive fails (e.g., wrong
/// passphrase or tampered file).
class BackupDecryptionException implements Exception {
  final String message;

  const BackupDecryptionException(this.message);

  @override
  String toString() => 'BackupDecryptionException: $message';
}

/// Argon2id parameters embedded in a `.petalbackup` archive header.
@immutable
class BackupKdfParams {
  /// OWASP recommended interactive baseline: 19 MiB memory, 2 iterations, 1 lane.
  static const BackupKdfParams standard = BackupKdfParams(
    memoryKiB: 19456,
    iterations: 2,
    parallelism: 1,
  );

  /// Minimum memory (KiB) allowed when creating new backups.
  static const int minEncodeMemoryKiB = 1024;

  /// Upper bounds protecting clients against maliciously huge KDF headers
  /// (OOM / UI freeze DoS) when decrypting untrusted `.petalbackup` files.
  static const int maxMemoryKiB = 128 * 1024; // 128 MiB
  static const int maxIterations = 20;
  static const int maxParallelism = 8;
  static const int maxWorkFactor = 256 * 1024; // memoryKiB * iterations

  final int memoryKiB;
  final int iterations;
  final int parallelism;

  const BackupKdfParams({
    required this.memoryKiB,
    required this.iterations,
    required this.parallelism,
  });

  /// Returns an error description if these Argon2id parameters violate RFC 9106
  /// invariants (`memoryKiB >= 8 * parallelism`) or safety caps, or `null` if
  /// valid.
  String? validateError({bool forEncode = false}) {
    if (parallelism < 1 || parallelism > maxParallelism) {
      return 'Backup KDF parallelism must be between 1 and $maxParallelism '
          '(got $parallelism).';
    }
    if (iterations < 1 || iterations > maxIterations) {
      return 'Backup KDF iterations must be between 1 and $maxIterations '
          '(got $iterations).';
    }
    final minMemory = 8 * parallelism;
    if (memoryKiB < minMemory || memoryKiB > maxMemoryKiB) {
      return 'Backup KDF memoryKiB must be between $minMemory and '
          '$maxMemoryKiB (got $memoryKiB).';
    }
    if (forEncode && memoryKiB < minEncodeMemoryKiB) {
      return 'Backup KDF memoryKiB for encoding must be at least '
          '$minEncodeMemoryKiB KiB (got $memoryKiB).';
    }
    if (memoryKiB * iterations > maxWorkFactor) {
      return 'Backup KDF work factor (memoryKiB * iterations) exceeds '
          'safe cap of $maxWorkFactor.';
    }
    return null;
  }
}

/// Plaintext payload serialized inside an encrypted `.petalbackup` file.
@immutable
class BackupArchiveData {
  static const int currentSchemaVersion = 1;

  final int schemaVersion;
  final DateTime exportedAt;
  final List<Cycle> cycles;
  final List<SupplementItem> supplements;
  final Map<String, DailySupplementLog> supplementLogs;
  final NotificationPreferences? notificationPreferences;

  const BackupArchiveData({
    this.schemaVersion = currentSchemaVersion,
    required this.exportedAt,
    required this.cycles,
    required this.supplements,
    required this.supplementLogs,
    this.notificationPreferences,
  });

  Map<String, dynamic> toMap() => {
    'schemaVersion': schemaVersion,
    'exportedAt': exportedAt.toUtc().toIso8601String(),
    'cycles': cycles.map((c) => c.toMap()).toList(),
    'supplements': supplements.map((s) => s.toMap()).toList(),
    'supplementLogs': supplementLogs.map((k, v) => MapEntry(k, v.toMap())),
    if (notificationPreferences != null)
      'notificationPreferences': notificationPreferences!.toMap(),
  };

  factory BackupArchiveData.fromMap(Map<String, dynamic> map) {
    final rawSchemaVersion = map['schemaVersion'];
    if (rawSchemaVersion is! int ||
        rawSchemaVersion < 1 ||
        rawSchemaVersion > currentSchemaVersion) {
      throw FormatException(
        'Unsupported backup schemaVersion: $rawSchemaVersion.',
      );
    }

    final exportedAtRaw = map['exportedAt'];
    final exportedAt = exportedAtRaw is String
        ? DateTime.tryParse(exportedAtRaw)?.toUtc()
        : null;
    if (exportedAt == null) {
      throw const FormatException('Backup payload missing valid exportedAt.');
    }

    final rawCycles = (map['cycles'] as List?) ?? const [];
    final cycles = rawCycles
        .whereType<Map>()
        .map((m) => Cycle.fromMap(Map<String, dynamic>.from(m)))
        .toList();

    final rawSupplements = (map['supplements'] as List?) ?? const [];
    final supplements = rawSupplements
        .whereType<Map>()
        .map((m) => SupplementItem.fromMap(Map<String, dynamic>.from(m)))
        .toList();

    final rawLogs = (map['supplementLogs'] as Map?) ?? const {};
    final supplementLogs = <String, DailySupplementLog>{};
    rawLogs.forEach((key, value) {
      if (value is Map) {
        supplementLogs[key.toString()] = DailySupplementLog.fromMap(
          Map<String, dynamic>.from(value),
        );
      }
    });

    final rawPrefs = map['notificationPreferences'];
    final preferences = rawPrefs is Map
        ? NotificationPreferences.fromMap(Map<String, dynamic>.from(rawPrefs))
        : null;

    return BackupArchiveData(
      schemaVersion: rawSchemaVersion,
      exportedAt: exportedAt,
      cycles: cycles,
      supplements: supplements,
      supplementLogs: supplementLogs,
      notificationPreferences: preferences,
    );
  }
}

/// Encodes and decodes portable, passphrase-encrypted `.petalbackup` archives
/// using Argon2id + AES-256-GCM.
class BackupArchiveCodec {
  const BackupArchiveCodec._();

  static const String magic = 'PETALCOUNT_BACKUP';
  static const int currentFormatVersion = 1;
  static const String kdfName = 'argon2id';
  static const int saltLengthBytes = 16;

  static final AesGcm _aesGcm = AesGcm.with256bits();

  /// Encrypts [data] with [passphrase] into UTF-8 JSON `.petalbackup` bytes.
  static Future<Uint8List> encode({
    required BackupArchiveData data,
    required String passphrase,
    BackupKdfParams kdfParams = BackupKdfParams.standard,
  }) async {
    if (passphrase.trim().isEmpty) {
      throw ArgumentError.value(
        '',
        'passphrase',
        'Backup passphrase must not be empty or whitespace-only.',
      );
    }

    final kdfError = kdfParams.validateError(forEncode: true);
    if (kdfError != null) {
      throw ArgumentError.value(kdfParams, 'kdfParams', kdfError);
    }

    final salt = PetalCrypto.randomBytes(saltLengthBytes);
    final nonce = PetalCrypto.randomBytes(PetalCrypto.nonceLengthBytes);
    final key = await _deriveKey(
      passphrase: passphrase,
      salt: salt,
      params: kdfParams,
    );

    final aad = _buildAad(
      formatVersion: currentFormatVersion,
      salt: salt,
      params: kdfParams,
    );

    final plaintextBytes = utf8.encode(
      jsonEncode(data.toMap(), toEncodable: _encodeCustomTimestamp),
    );
    final secretBox = await _aesGcm.encrypt(
      plaintextBytes,
      secretKey: key,
      nonce: nonce,
      aad: aad,
    );

    final combinedCiphertext = Uint8List(
      secretBox.cipherText.length + secretBox.mac.bytes.length,
    );
    combinedCiphertext.setAll(0, secretBox.cipherText);
    combinedCiphertext.setAll(secretBox.cipherText.length, secretBox.mac.bytes);

    final envelope = {
      'magic': magic,
      'formatVersion': currentFormatVersion,
      'kdf': kdfName,
      'salt': PetalCrypto.encodeBase64Url(salt),
      'memoryKiB': kdfParams.memoryKiB,
      'iterations': kdfParams.iterations,
      'parallelism': kdfParams.parallelism,
      'nonce': PetalCrypto.encodeBase64Url(nonce),
      'ciphertext': PetalCrypto.encodeBase64Url(combinedCiphertext),
    };

    return Uint8List.fromList(utf8.encode(jsonEncode(envelope)));
  }

  /// Decrypts and validates a `.petalbackup` file using [passphrase].
  ///
  /// Throws [FormatException] for malformed/non-backup files and
  /// [BackupDecryptionException] for an empty/incorrect passphrase or tampered
  /// data.
  static Future<BackupArchiveData> decode({
    required Uint8List bytes,
    required String passphrase,
  }) async {
    final Map<String, dynamic> envelope;
    try {
      final parsed = jsonDecode(utf8.decode(bytes));
      if (parsed is! Map<String, dynamic>) {
        throw const FormatException('Backup file is not a JSON object.');
      }
      envelope = parsed;
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('Backup file is not valid UTF-8 JSON.');
    }

    if (envelope['magic'] != magic) {
      throw const FormatException('File is not a valid PetalCount backup.');
    }

    final formatVersion = envelope['formatVersion'];
    if (formatVersion is! int || formatVersion != currentFormatVersion) {
      throw FormatException(
        'Unsupported backup formatVersion: $formatVersion.',
      );
    }

    if (envelope['kdf'] != kdfName) {
      throw FormatException('Unsupported backup KDF: ${envelope['kdf']}.');
    }

    final memoryKiB = envelope['memoryKiB'];
    final iterations = envelope['iterations'];
    final parallelism = envelope['parallelism'];
    final rawSalt = envelope['salt'];
    final rawNonce = envelope['nonce'];
    final rawCiphertext = envelope['ciphertext'];

    if (memoryKiB is! int ||
        iterations is! int ||
        parallelism is! int ||
        rawSalt is! String ||
        rawNonce is! String ||
        rawCiphertext is! String) {
      throw const FormatException('Backup archive header is malformed.');
    }

    final params = BackupKdfParams(
      memoryKiB: memoryKiB,
      iterations: iterations,
      parallelism: parallelism,
    );
    final kdfError = params.validateError();
    if (kdfError != null) {
      throw FormatException(kdfError);
    }

    final Uint8List salt;
    final Uint8List nonce;
    final Uint8List combined;
    try {
      salt = PetalCrypto.decodeBase64Url(rawSalt);
      nonce = PetalCrypto.decodeBase64Url(rawNonce);
      combined = PetalCrypto.decodeBase64Url(rawCiphertext);
    } catch (_) {
      throw const FormatException('Backup archive has invalid Base64URL data.');
    }

    if (salt.length != saltLengthBytes ||
        nonce.length != PetalCrypto.nonceLengthBytes ||
        combined.length < PetalCrypto.macLengthBytes) {
      throw const FormatException('Backup archive is truncated or corrupted.');
    }

    if (passphrase.isEmpty) {
      throw const BackupDecryptionException(
        'Backup passphrase must not be empty.',
      );
    }

    final key = await _deriveKey(
      passphrase: passphrase,
      salt: salt,
      params: params,
    );
    final aad = _buildAad(
      formatVersion: formatVersion,
      salt: salt,
      params: params,
    );

    final cipherTextLength = combined.length - PetalCrypto.macLengthBytes;
    final secretBox = SecretBox(
      combined.sublist(0, cipherTextLength),
      nonce: nonce,
      mac: Mac(combined.sublist(cipherTextLength)),
    );

    final List<int> clearBytes;
    try {
      clearBytes = await _aesGcm.decrypt(secretBox, secretKey: key, aad: aad);
    } on SecretBoxAuthenticationError {
      throw const BackupDecryptionException(
        'Incorrect passphrase or corrupted backup file.',
      );
    } catch (_) {
      throw const BackupDecryptionException('Failed to decrypt backup file.');
    }

    try {
      final decoded = jsonDecode(utf8.decode(clearBytes));
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Decrypted backup payload is malformed.');
      }
      return BackupArchiveData.fromMap(decoded);
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException(
        'Decrypted backup payload is not valid JSON.',
      );
    }
  }

  static Object? _encodeCustomTimestamp(Object? object) {
    if (object is DateTime) {
      return object.toUtc().toIso8601String();
    }
    // Support Firestore Timestamp-like objects if Observation.timestampSerializer
    // is overridden by a platform adapter.
    try {
      final dynamic dynamicObj = object;
      final dynamic converted = dynamicObj.toDate();
      if (converted is DateTime) {
        return converted.toUtc().toIso8601String();
      }
    } catch (_) {}
    throw JsonUnsupportedObjectError(object);
  }

  static Future<SecretKey> _deriveKey({
    required String passphrase,
    required Uint8List salt,
    required BackupKdfParams params,
  }) {
    final argon2id = Argon2id(
      parallelism: params.parallelism,
      memory: params.memoryKiB,
      iterations: params.iterations,
      hashLength: PetalCrypto.keyLengthBytes,
    );
    return argon2id.deriveKeyFromPassword(password: passphrase, nonce: salt);
  }

  static List<int> _buildAad({
    required int formatVersion,
    required Uint8List salt,
    required BackupKdfParams params,
  }) {
    return utf8.encode(
      '$magic:v$formatVersion:$kdfName:'
      '${params.memoryKiB}:${params.iterations}:${params.parallelism}:'
      '${PetalCrypto.encodeBase64Url(salt)}',
    );
  }
}
