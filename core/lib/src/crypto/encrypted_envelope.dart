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
  });

  /// Returns `true` when [data] represents an encrypted envelope document
  /// rather than a legacy plaintext document.
  static bool isEncryptedDocument(Map<String, dynamic>? data) {
    if (data == null) return false;
    final version = data['encryptionVersion'];
    return version is int &&
        version >= 1 &&
        data['keyId'] is String &&
        (data['keyId'] as String).isNotEmpty &&
        data['nonce'] is String &&
        (data['nonce'] as String).isNotEmpty &&
        data['ciphertext'] is String &&
        (data['ciphertext'] as String).isNotEmpty;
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

  /// Attempts to parse an [EncryptedEnvelope], returning `null` if [data] is
  /// not an encrypted document.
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
