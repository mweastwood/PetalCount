import 'package:meta/meta.dart';

/// Self-describing encrypted Firestore document envelope for PetalCount E2EE.
///
/// Legacy unencrypted documents omit [encryptionVersion] (or have it set to
/// `null`), allowing dual-read clients to distinguish plaintext from encrypted
/// documents unambiguously during migration.
@immutable
class EncryptedEnvelope {
  static const int currentVersion = 1;

  final int encryptionVersion;
  final String keyId;
  final String nonce;
  final String ciphertext;

  const EncryptedEnvelope({
    this.encryptionVersion = currentVersion,
    required this.keyId,
    required this.nonce,
    required this.ciphertext,
  }) : assert(encryptionVersion >= 1, 'encryptionVersion must be >= 1'),
       assert(keyId != '', 'keyId must not be empty'),
       assert(nonce != '', 'nonce must not be empty'),
       assert(ciphertext != '', 'ciphertext must not be empty');

  /// Returns `true` when [data] carries an `encryptionVersion` field (even if
  /// other fields are corrupted), distinguishing encrypted documents from
  /// legacy plaintext documents so dual-read clients never silently misread
  /// corrupted ciphertext documents as plaintext.
  static bool isEncryptedDocument(Map<String, dynamic>? data) {
    if (data == null) return false;
    return data['encryptionVersion'] != null;
  }

  /// Parses an [EncryptedEnvelope] from a Firestore document map.
  ///
  /// Throws a [FormatException] if required fields are missing or malformed.
  factory EncryptedEnvelope.fromMap(Map<String, dynamic> map) {
    final version = map['encryptionVersion'];
    final keyId = map['keyId'];
    final nonce = map['nonce'];
    final ciphertext = map['ciphertext'];

    if (version is! int || version < 1) {
      throw const FormatException(
        'EncryptedEnvelope missing valid encryptionVersion.',
      );
    }
    if (keyId is! String || keyId.isEmpty) {
      throw const FormatException('EncryptedEnvelope missing valid keyId.');
    }
    if (nonce is! String || nonce.isEmpty) {
      throw const FormatException('EncryptedEnvelope missing valid nonce.');
    }
    if (ciphertext is! String || ciphertext.isEmpty) {
      throw const FormatException(
        'EncryptedEnvelope missing valid ciphertext.',
      );
    }

    return EncryptedEnvelope(
      encryptionVersion: version,
      keyId: keyId,
      nonce: nonce,
      ciphertext: ciphertext,
    );
  }

  /// Returns `null` if [data] is a legacy plaintext document (no
  /// `encryptionVersion`), or parses and returns the [EncryptedEnvelope].
  ///
  /// Throws [FormatException] if `encryptionVersion` is present but the
  /// envelope is malformed or corrupted.
  static EncryptedEnvelope? tryFromMap(Map<String, dynamic>? data) {
    if (!isEncryptedDocument(data)) return null;
    return EncryptedEnvelope.fromMap(data!);
  }

  Map<String, dynamic> toMap() => {
    'encryptionVersion': encryptionVersion,
    'keyId': keyId,
    'nonce': nonce,
    'ciphertext': ciphertext,
  };

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is EncryptedEnvelope &&
            other.encryptionVersion == encryptionVersion &&
            other.keyId == keyId &&
            other.nonce == nonce &&
            other.ciphertext == ciphertext);
  }

  @override
  int get hashCode => Object.hash(encryptionVersion, keyId, nonce, ciphertext);

  /// Intentionally omits [nonce] and [ciphertext] so logs never print secrets.
  @override
  String toString() =>
      'EncryptedEnvelope(v: $encryptionVersion, keyId: $keyId)';
}
