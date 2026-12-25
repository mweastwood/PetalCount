import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'encrypted_envelope.dart';

/// Exception thrown when AEAD decryption or authentication fails (wrong key,
/// tampered ciphertext, or mismatched associated authenticated data).
class PetalCryptoException implements Exception {
  final String message;

  const PetalCryptoException(this.message);

  @override
  String toString() => 'PetalCryptoException: $message';
}

/// Core pure-Dart cryptographic primitives for PetalCount zero-knowledge E2EE.
///
/// Uses:
/// - `AES-256-GCM` (12-byte random nonce, 16-byte MAC) for AEAD encryption
///   and key wrapping.
/// - `HKDF-SHA256` for deriving wrapping keys from WebAuthn PRF outputs.
/// - `HMAC-SHA256` for deriving opaque, keyed Firestore document IDs.
class PetalCrypto {
  const PetalCrypto._();

  static const int keyLengthBytes = 32;
  static const int nonceLengthBytes = 12;
  static const int macLengthBytes = 16;
  static const int opaqueLogIdBytes = 16;

  static final AesGcm _aesGcm = AesGcm.with256bits();
  static final Hmac _hmacSha256 = Hmac.sha256();
  static final Hkdf _hkdfSha256 = Hkdf(
    hmac: Hmac.sha256(),
    outputLength: keyLengthBytes,
  );
  static final Random _secureRandom = Random.secure();

  /// Generates [length] cryptographically secure random bytes.
  static Uint8List randomBytes(int length) {
    final bytes = Uint8List(length);
    for (int i = 0; i < length; i++) {
      bytes[i] = _secureRandom.nextInt(256);
    }
    return bytes;
  }

  /// Generates a fresh 256-bit random symmetric key (e.g., User Master Key
  /// or per-chart Chart Key).
  static Future<SecretKey> generateRandomKey() async {
    return SecretKey(randomBytes(keyLengthBytes));
  }

  /// Generates an RFC 4122 Version 4 UUID using [Random.secure] for opaque
  /// Firestore document identifiers and key IDs.
  static String generateOpaqueDocId() {
    final bytes = randomBytes(16);
    bytes[6] = (bytes[6] & 0x0f) | 0x40; // Version 4
    bytes[8] = (bytes[8] & 0x3f) | 0x80; // Variant RFC 4122

    String hex(int start, int end) {
      final buffer = StringBuffer();
      for (int i = start; i < end; i++) {
        buffer.write(bytes[i].toRadixString(16).padLeft(2, '0'));
      }
      return buffer.toString();
    }

    return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
  }

  /// Encodes [bytes] as unpadded URL-safe Base64.
  static String encodeBase64Url(List<int> bytes) {
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  /// Decodes padded or unpadded URL-safe Base64.
  static Uint8List decodeBase64Url(String encoded) {
    final normalized = base64Url.normalize(encoded.trim());
    return Uint8List.fromList(base64Url.decode(normalized));
  }

  /// Derives a deterministic, opaque Firestore document ID for a daily
  /// supplement log on [dateKey] (`YYYY-MM-DD`) keyed by [chartKey].
  ///
  /// Without [chartKey], the resulting 22-character URL-safe token is
  /// computationally indistinguishable from a random identifier, while allowing
  /// collaborators with [chartKey] to perform O(1) Firestore transactions.
  static Future<String> deriveOpaqueLogId({
    required SecretKey chartKey,
    required String dateKey,
  }) async {
    final mac = await _hmacSha256.calculateMac(
      utf8.encode('petalcount:v1:supplementLog:$dateKey'),
      secretKey: chartKey,
    );
    return encodeBase64Url(mac.bytes.sublist(0, opaqueLogIdBytes));
  }

  /// Derives a 256-bit wrapping key from a WebAuthn PRF output secret bound
  /// to [userId] via HKDF-SHA256.
  static Future<SecretKey> deriveWrappingKeyFromPrf({
    required List<int> prfSecret,
    required String userId,
  }) async {
    if (prfSecret.length < 16) {
      throw const PetalCryptoException(
        'PRF secret must be at least 16 bytes long.',
      );
    }
    return _hkdfSha256.deriveKey(
      secretKey: SecretKey(prfSecret),
      nonce: utf8.encode('petalcount:v1:umk-prf-wrap'),
      info: utf8.encode(userId),
    );
  }

  /// Builds canonical Associated Authenticated Data (AAD) binding a Firestore
  /// ciphertext strictly to its chart, collection, and document path.
  static List<int> buildDocumentAad({
    required String chartId,
    required String collection,
    required String docId,
  }) {
    return utf8.encode('petalcount:v1:doc:$chartId/$collection/$docId');
  }

  /// Encrypts a JSON-serializable [plaintext] map using AES-256-GCM with [aad].
  static Future<EncryptedEnvelope> encryptJsonMap({
    required Map<String, dynamic> plaintext,
    required SecretKey key,
    required String keyId,
    required List<int> aad,
    List<int>? nonceOverride,
  }) async {
    final encoded = utf8.encode(jsonEncode(plaintext));
    return _encryptBytes(
      plaintextBytes: encoded,
      key: key,
      keyId: keyId,
      aad: aad,
      nonceOverride: nonceOverride,
    );
  }

  /// Decrypts an [EncryptedEnvelope] back into a JSON map, verifying the GCM
  /// tag against [key] and [aad].
  static Future<Map<String, dynamic>> decryptJsonMap({
    required EncryptedEnvelope envelope,
    required SecretKey key,
    required List<int> aad,
  }) async {
    final bytes = await _decryptBytes(envelope: envelope, key: key, aad: aad);
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic>) {
        throw const PetalCryptoException(
          'Decrypted payload is not a JSON object.',
        );
      }
      return decoded;
    } on PetalCryptoException {
      rethrow;
    } catch (_) {
      throw const PetalCryptoException(
        'Decrypted payload is not valid UTF-8 JSON.',
      );
    }
  }

  /// Wraps a 256-bit [keyToWrap] (e.g., UMK or Chart Key) using [wrappingKey]
  /// and domain-separated [context] AAD (e.g. `'umk:recovery:<uid>'` or
  /// `'ck:<chartId>:<uid>'`).
  static Future<EncryptedEnvelope> wrapKey({
    required SecretKey keyToWrap,
    required SecretKey wrappingKey,
    required String wrappingKeyId,
    required String context,
    List<int>? nonceOverride,
  }) async {
    final rawKeyBytes = await keyToWrap.extractBytes();
    if (rawKeyBytes.length != keyLengthBytes) {
      throw PetalCryptoException(
        'Expected $keyLengthBytes-byte key to wrap, got ${rawKeyBytes.length}.',
      );
    }
    return _encryptBytes(
      plaintextBytes: rawKeyBytes,
      key: wrappingKey,
      keyId: wrappingKeyId,
      aad: utf8.encode('petalcount:v1:keywrap:$context'),
      nonceOverride: nonceOverride,
    );
  }

  /// Unwraps a 256-bit key previously wrapped by [wrapKey].
  static Future<SecretKey> unwrapKey({
    required EncryptedEnvelope wrapped,
    required SecretKey wrappingKey,
    required String context,
  }) async {
    final rawKeyBytes = await _decryptBytes(
      envelope: wrapped,
      key: wrappingKey,
      aad: utf8.encode('petalcount:v1:keywrap:$context'),
    );
    if (rawKeyBytes.length != keyLengthBytes) {
      throw PetalCryptoException(
        'Unwrapped key has invalid length: ${rawKeyBytes.length}.',
      );
    }
    return SecretKey(rawKeyBytes);
  }

  static Future<EncryptedEnvelope> _encryptBytes({
    required List<int> plaintextBytes,
    required SecretKey key,
    required String keyId,
    required List<int> aad,
    List<int>? nonceOverride,
  }) async {
    final keyBytes = await key.extractBytes();
    if (keyBytes.length != keyLengthBytes) {
      throw PetalCryptoException(
        'AES-256-GCM requires a $keyLengthBytes-byte key, got ${keyBytes.length}.',
      );
    }

    final nonce = nonceOverride ?? randomBytes(nonceLengthBytes);
    if (nonce.length != nonceLengthBytes) {
      throw PetalCryptoException(
        'AES-256-GCM requires a $nonceLengthBytes-byte nonce, got ${nonce.length}.',
      );
    }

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

    return EncryptedEnvelope(
      encryptionVersion: EncryptedEnvelope.currentVersion,
      keyId: keyId,
      nonce: encodeBase64Url(nonce),
      ciphertext: encodeBase64Url(combinedCiphertext),
    );
  }

  static Future<Uint8List> _decryptBytes({
    required EncryptedEnvelope envelope,
    required SecretKey key,
    required List<int> aad,
  }) async {
    if (envelope.encryptionVersion != EncryptedEnvelope.currentVersion) {
      throw PetalCryptoException(
        'Unsupported encryptionVersion: ${envelope.encryptionVersion}.',
      );
    }

    final Uint8List nonce;
    final Uint8List combined;
    try {
      nonce = decodeBase64Url(envelope.nonce);
      combined = decodeBase64Url(envelope.ciphertext);
    } catch (_) {
      throw const PetalCryptoException(
        'Encrypted envelope contains invalid Base64URL data.',
      );
    }

    if (nonce.length != nonceLengthBytes) {
      throw const PetalCryptoException('Encrypted envelope has invalid nonce.');
    }
    if (combined.length < macLengthBytes) {
      throw const PetalCryptoException(
        'Encrypted envelope ciphertext is truncated.',
      );
    }

    final cipherTextLength = combined.length - macLengthBytes;
    final secretBox = SecretBox(
      combined.sublist(0, cipherTextLength),
      nonce: nonce,
      mac: Mac(combined.sublist(cipherTextLength)),
    );

    try {
      final clear = await _aesGcm.decrypt(secretBox, secretKey: key, aad: aad);
      return Uint8List.fromList(clear);
    } on SecretBoxAuthenticationError {
      throw const PetalCryptoException(
        'Decryption failed: authentication tag mismatch.',
      );
    } catch (_) {
      throw const PetalCryptoException('Decryption failed.');
    }
  }
}
