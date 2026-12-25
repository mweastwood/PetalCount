import 'dart:convert';
import 'dart:typed_data';

import 'package:core/core.dart';

/// Exception thrown when WebAuthn CBOR, authenticatorData, or COSE public key
/// parsing or validation fails.
class WebAuthnFormatException implements Exception {
  final String message;

  const WebAuthnFormatException(this.message);

  @override
  String toString() => 'WebAuthnFormatException: $message';
}

/// Decoded COSE public key normalized to a JWK suitable for signature
/// verification (ES256, RS256, or EdDSA).
class CosePublicKey {
  final int coseAlg;
  final Map<String, dynamic> jwk;

  const CosePublicKey({required this.coseAlg, required this.jwk});
}

/// Parsed WebAuthn authenticator data (`authData`).
class ParsedAuthenticatorData {
  final Uint8List rpIdHash;
  final int flags;
  final int signCount;
  final Uint8List? aaguid;
  final Uint8List? credentialId;
  final CosePublicKey? publicKey;

  const ParsedAuthenticatorData({
    required this.rpIdHash,
    required this.flags,
    required this.signCount,
    this.aaguid,
    this.credentialId,
    this.publicKey,
  });

  /// Bit 0 (UP): User Present.
  bool get userPresent => (flags & 0x01) != 0;

  /// Bit 2 (UV): User Verified.
  bool get userVerified => (flags & 0x04) != 0;

  /// Bit 6 (AT): Attested credential data included.
  bool get hasAttestedCredentialData => (flags & 0x40) != 0;

  /// Bit 7 (ED): Extension data included.
  bool get hasExtensionData => (flags & 0x80) != 0;
}

/// Parsed WebAuthn attestation object (`attestationObject`).
class ParsedAttestationObject {
  final String format;
  final Uint8List rawAuthData;
  final ParsedAuthenticatorData authData;

  const ParsedAttestationObject({
    required this.format,
    required this.rawAuthData,
    required this.authData,
  });
}

/// Maximum CBOR payload size accepted by WebAuthn parsing (16 KiB).
const int _maxCborPayloadBytes = 16 * 1024;

/// Maximum CBOR container nesting depth to guard against stack-overflow DoS.
const int _maxCborDepth = 16;

/// Maximum IEEE-754 safe integer value for JS/dart2js fidelity (`2^53 - 1`).
const int _maxSafeJsInt = 9007199254740991;

/// Decodes a single CBOR item from [bytes] starting at [offset], returning the
/// decoded Dart object along with the byte offset immediately following it.
({Object? value, int nextOffset}) decodeCborWithOffset(
  Uint8List bytes, {
  int offset = 0,
}) {
  if (bytes.length > _maxCborPayloadBytes) {
    throw const WebAuthnFormatException('CBOR payload exceeds maximum size.');
  }
  final reader = _CborReader(bytes, offset);
  final value = reader.readItem(depth: 0);
  return (value: value, nextOffset: reader.offset);
}

/// Decodes a CBOR payload that must consume the entirety of [bytes].
Object? decodeCbor(Uint8List bytes) {
  final decoded = decodeCborWithOffset(bytes);
  if (decoded.nextOffset != bytes.length) {
    throw const WebAuthnFormatException(
      'CBOR payload contains trailing bytes.',
    );
  }
  return decoded.value;
}

class _CborReader {
  final Uint8List _bytes;
  int offset;

  _CborReader(this._bytes, this.offset);

  int _readByte() {
    if (offset >= _bytes.length) {
      throw const WebAuthnFormatException('Unexpected end of CBOR input.');
    }
    return _bytes[offset++];
  }

  int _readLength(int additionalInfo) {
    if (additionalInfo < 24) {
      return additionalInfo;
    }
    if (additionalInfo == 24) {
      return _readByte();
    }
    if (additionalInfo == 25) {
      final b0 = _readByte();
      final b1 = _readByte();
      return (b0 << 8) | b1;
    }
    if (additionalInfo == 26) {
      if (offset + 4 > _bytes.length) {
        throw const WebAuthnFormatException('Unexpected end of CBOR uint32.');
      }
      final val = ByteData.sublistView(_bytes, offset, offset + 4)
          .getUint32(0, Endian.big);
      offset += 4;
      return val;
    }
    if (additionalInfo == 27) {
      if (offset + 8 > _bytes.length) {
        throw const WebAuthnFormatException('Unexpected end of CBOR uint64.');
      }
      final high = ByteData.sublistView(_bytes, offset, offset + 4)
          .getUint32(0, Endian.big);
      final low = ByteData.sublistView(_bytes, offset + 4, offset + 8)
          .getUint32(0, Endian.big);
      offset += 8;
      // Ensure value fits within JS safe integer precision (53 bits).
      if (high > 0x001FFFFF) {
        throw const WebAuthnFormatException(
          'CBOR integer exceeds supported 53-bit range.',
        );
      }
      final val = high * 4294967296 + low;
      if (val > _maxSafeJsInt) {
        throw const WebAuthnFormatException(
          'CBOR integer exceeds supported 53-bit range.',
        );
      }
      return val;
    }
    throw WebAuthnFormatException(
      'Unsupported CBOR additional info: $additionalInfo.',
    );
  }

  Object? readItem({required int depth}) {
    if (depth > _maxCborDepth) {
      throw const WebAuthnFormatException('CBOR nesting depth exceeded.');
    }
    final initial = _readByte();
    final majorType = (initial >> 5) & 0x07;
    final additionalInfo = initial & 0x1F;

    switch (majorType) {
      case 0: // Unsigned integer
        return _readLength(additionalInfo);
      case 1: // Negative integer (-1 - n)
        final n = _readLength(additionalInfo);
        return -1 - n;
      case 2: // Byte string
        final len = _readLength(additionalInfo);
        if (offset + len > _bytes.length) {
          throw const WebAuthnFormatException(
            'CBOR byte string extends past end of input.',
          );
        }
        final out = Uint8List.fromList(_bytes.sublist(offset, offset + len));
        offset += len;
        return out;
      case 3: // Text string
        final len = _readLength(additionalInfo);
        if (offset + len > _bytes.length) {
          throw const WebAuthnFormatException(
            'CBOR text string extends past end of input.',
          );
        }
        final slice = _bytes.sublist(offset, offset + len);
        offset += len;
        try {
          return utf8.decode(slice);
        } catch (_) {
          throw const WebAuthnFormatException(
            'CBOR text string is not valid UTF-8.',
          );
        }
      case 4: // Array
        final count = _readLength(additionalInfo);
        if (count > _bytes.length - offset) {
          throw const WebAuthnFormatException(
              'CBOR array count out of bounds.');
        }
        final list = <Object?>[];
        for (var i = 0; i < count; i++) {
          list.add(readItem(depth: depth + 1));
        }
        return list;
      case 5: // Map
        final count = _readLength(additionalInfo);
        if (count > (_bytes.length - offset) ~/ 2) {
          throw const WebAuthnFormatException('CBOR map count out of bounds.');
        }
        final map = <Object?, Object?>{};
        for (var i = 0; i < count; i++) {
          final key = readItem(depth: depth + 1);
          if (map.containsKey(key)) {
            throw const WebAuthnFormatException(
              'CBOR map contains duplicate key.',
            );
          }
          map[key] = readItem(depth: depth + 1);
        }
        return map;
      case 7: // Simple values
        switch (additionalInfo) {
          case 20:
            return false;
          case 21:
            return true;
          case 22:
          case 23:
            return null;
          default:
            throw WebAuthnFormatException(
              'Unsupported CBOR simple/float value: $additionalInfo.',
            );
        }
      default:
        throw WebAuthnFormatException(
          'Unsupported CBOR major type: $majorType.',
        );
    }
  }
}

/// Parses a CBOR-encoded WebAuthn `attestationObject`.
ParsedAttestationObject parseAttestationObject(Uint8List attestationBytes) {
  final decoded = decodeCbor(attestationBytes);
  if (decoded is! Map) {
    throw const WebAuthnFormatException(
      'Attestation object must be a CBOR map.',
    );
  }
  final fmt = decoded['fmt'];
  final authData = decoded['authData'];
  if (fmt is! String || fmt.isEmpty) {
    throw const WebAuthnFormatException(
      'Attestation object is missing valid "fmt".',
    );
  }
  if (authData is! Uint8List) {
    throw const WebAuthnFormatException(
      'Attestation object is missing byte string "authData".',
    );
  }

  final parsedAuthData = parseAuthenticatorData(
    authData,
    requireAttestedCredentialData: true,
  );
  return ParsedAttestationObject(
    format: fmt,
    rawAuthData: authData,
    authData: parsedAuthData,
  );
}

/// Parses binary WebAuthn `authenticatorData`.
ParsedAuthenticatorData parseAuthenticatorData(
  Uint8List authDataBytes, {
  required bool requireAttestedCredentialData,
}) {
  if (authDataBytes.length < 37) {
    throw const WebAuthnFormatException(
      'authenticatorData must be at least 37 bytes.',
    );
  }
  if (authDataBytes.length > _maxCborPayloadBytes) {
    throw const WebAuthnFormatException(
      'authenticatorData exceeds maximum length.',
    );
  }

  final rpIdHash = Uint8List.fromList(authDataBytes.sublist(0, 32));
  final flags = authDataBytes[32];
  final signCount =
      ByteData.sublistView(authDataBytes, 33, 37).getUint32(0, Endian.big);

  final hasAt = (flags & 0x40) != 0;
  final hasEd = (flags & 0x80) != 0;

  if (requireAttestedCredentialData && !hasAt) {
    throw const WebAuthnFormatException(
      'Registration authenticatorData is missing attested credential data.',
    );
  }
  if (!requireAttestedCredentialData && hasAt) {
    throw const WebAuthnFormatException(
      'Assertion authenticatorData must not include attested credential data.',
    );
  }

  var cursor = 37;
  Uint8List? aaguid;
  Uint8List? credentialId;
  CosePublicKey? publicKey;

  if (hasAt) {
    if (authDataBytes.length < cursor + 18) {
      throw const WebAuthnFormatException(
        'Attested credential data is truncated.',
      );
    }
    aaguid = Uint8List.fromList(authDataBytes.sublist(cursor, cursor + 16));
    cursor += 16;

    final credIdLen = ByteData.sublistView(
      authDataBytes,
      cursor,
      cursor + 2,
    ).getUint16(0, Endian.big);
    cursor += 2;

    if (credIdLen == 0 || credIdLen > 1023) {
      throw WebAuthnFormatException(
        'Invalid WebAuthn credentialId length: $credIdLen.',
      );
    }
    if (cursor + credIdLen > authDataBytes.length) {
      throw const WebAuthnFormatException(
        'Credential ID extends past end of authenticatorData.',
      );
    }
    credentialId = Uint8List.fromList(
      authDataBytes.sublist(cursor, cursor + credIdLen),
    );
    cursor += credIdLen;

    final coseDecoded = decodeCborWithOffset(authDataBytes, offset: cursor);
    cursor = coseDecoded.nextOffset;
    if (coseDecoded.value is! Map) {
      throw const WebAuthnFormatException(
        'COSE credential public key must be a CBOR map.',
      );
    }
    publicKey = parseCosePublicKey(coseDecoded.value as Map);
  }

  if (hasEd) {
    final extDecoded = decodeCborWithOffset(authDataBytes, offset: cursor);
    cursor = extDecoded.nextOffset;
    if (extDecoded.value is! Map) {
      throw const WebAuthnFormatException(
        'Authenticator extension data must be a CBOR map.',
      );
    }
  }

  if (cursor != authDataBytes.length) {
    throw const WebAuthnFormatException(
      'authenticatorData contains unexpected trailing bytes.',
    );
  }

  return ParsedAuthenticatorData(
    rpIdHash: rpIdHash,
    flags: flags,
    signCount: signCount,
    aaguid: aaguid,
    credentialId: credentialId,
    publicKey: publicKey,
  );
}

bool _isAllZeroBytes(Uint8List bytes) => bytes.every((b) => b == 0);

/// Converts a decoded CBOR COSE Key map into a normalized [CosePublicKey].
///
/// Supports:
/// - ES256 (`kty: 2`, `alg: -7`, `crv: 1` P-256)
/// - RS256 (`kty: 3`, `alg: -257`, unpadded >=2048-bit modulus & odd exponent >= 3)
/// - EdDSA (`kty: 1`, `alg: -8`, `crv: 6` Ed25519)
CosePublicKey parseCosePublicKey(Map<Object?, Object?> coseMap) {
  final kty = coseMap[1];
  final alg = coseMap[3];

  if (kty == 2 && alg == -7) {
    // EC2 / ES256 / P-256
    final crv = coseMap[-1];
    final x = coseMap[-2];
    final y = coseMap[-3];
    if (crv != 1) {
      throw WebAuthnFormatException('Unsupported EC2 curve: $crv.');
    }
    if (x is! Uint8List ||
        x.length != 32 ||
        y is! Uint8List ||
        y.length != 32 ||
        (_isAllZeroBytes(x) && _isAllZeroBytes(y))) {
      throw const WebAuthnFormatException(
        'Invalid P-256 coordinate values in COSE key.',
      );
    }
    return CosePublicKey(
      coseAlg: -7,
      jwk: {
        'kty': 'EC',
        'crv': 'P-256',
        'x': PetalCrypto.encodeBase64Url(x),
        'y': PetalCrypto.encodeBase64Url(y),
      },
    );
  }

  if (kty == 3 && alg == -257) {
    // RSA / RS256 — enforce minimal big-endian encoding (no leading 0x00),
    // true >=2048-bit modulus, and odd public exponent >= 3.
    final n = coseMap[-1];
    final e = coseMap[-2];
    if (n is! Uint8List ||
        n.length < 256 ||
        n.length > 512 ||
        n[0] == 0x00 ||
        (n.length == 256 && n[0] < 0x80)) {
      throw const WebAuthnFormatException(
        'RSA modulus must be an unpadded 2048-to-4096-bit integer.',
      );
    }
    if (e is! Uint8List ||
        e.isEmpty ||
        e.length > 8 ||
        e[0] == 0x00 ||
        (e.last & 1) == 0 ||
        (e.length == 1 && e[0] < 3)) {
      throw const WebAuthnFormatException(
        'RSA public exponent must be an unpadded odd integer >= 3.',
      );
    }
    return CosePublicKey(
      coseAlg: -257,
      jwk: {
        'kty': 'RSA',
        'n': PetalCrypto.encodeBase64Url(n),
        'e': PetalCrypto.encodeBase64Url(e),
      },
    );
  }

  if (kty == 1 && alg == -8) {
    // OKP / EdDSA / Ed25519
    final crv = coseMap[-1];
    final x = coseMap[-2];
    if (crv != 6) {
      throw WebAuthnFormatException('Unsupported OKP curve: $crv.');
    }
    if (x is! Uint8List || x.length != 32 || _isAllZeroBytes(x)) {
      throw const WebAuthnFormatException(
        'Invalid Ed25519 public key in COSE key.',
      );
    }
    return CosePublicKey(
      coseAlg: -8,
      jwk: {
        'kty': 'OKP',
        'crv': 'Ed25519',
        'x': PetalCrypto.encodeBase64Url(x),
      },
    );
  }

  throw WebAuthnFormatException(
    'Unsupported COSE public key (kty=$kty, alg=$alg).',
  );
}
