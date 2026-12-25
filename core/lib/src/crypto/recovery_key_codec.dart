import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'petal_crypto.dart';

/// Human-friendly Base32 codec for 256-bit Recovery Keys with an embedded
/// domain-separated 24-bit SHA-256 checksum.
///
/// Format: 32 key bytes + 3 checksum bytes = 35 bytes (280 bits) -> exactly
/// 56 unambiguous Base32 characters grouped as 14 hyphen-separated 4-char
/// blocks (`XXXX-XXXX-...`), excluding easily confused characters (`0`, `1`,
/// `I`, `O`).
class RecoveryKeyCodec {
  const RecoveryKeyCodec._();

  static const String _alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  static final List<int> _checksumDomain = utf8.encode(
    'petalcount:v1:recovery-checksum:',
  );
  static const int _checksumBytes = 3;
  static const int _totalPayloadBytes =
      PetalCrypto.keyLengthBytes + _checksumBytes; // 35 bytes = 280 bits
  static const int _encodedCharCount = 56; // 280 / 5
  static const int _groupSize = 4;

  static final Sha256 _sha256 = Sha256();

  static final Map<int, int> _charToValue = {
    for (int i = 0; i < _alphabet.length; i++) _alphabet.codeUnitAt(i): i,
  };

  /// Encodes a 256-bit [key] into a formatted grouped Recovery Key string
  /// (`XXXX-XXXX-...`).
  static Future<String> encode(SecretKey key) async {
    final keyBytes = await key.extractBytes();
    if (keyBytes.length != PetalCrypto.keyLengthBytes) {
      throw ArgumentError.value(
        keyBytes.length,
        'key',
        'Recovery key must be ${PetalCrypto.keyLengthBytes} bytes.',
      );
    }

    final checksum = await _computeChecksum(keyBytes);
    final payload = Uint8List(_totalPayloadBytes);
    payload.setAll(0, keyBytes);
    payload.setAll(PetalCrypto.keyLengthBytes, checksum);

    final encoded = _encodeBase32(payload);
    final buffer = StringBuffer();
    for (int i = 0; i < encoded.length; i++) {
      if (i > 0 && i % _groupSize == 0) {
        buffer.write('-');
      }
      buffer.write(encoded[i]);
    }
    return buffer.toString();
  }

  /// Decodes a Recovery Key string (ignoring hyphens, Unicode smart-dashes,
  /// and whitespace; ASCII case-insensitive) and verifies its 24-bit SHA-256
  /// checksum.
  ///
  /// Throws a [FormatException] on invalid length, illegal characters, or
  /// checksum mismatch.
  static Future<SecretKey> decode(String rawInput) async {
    final cleanedRunes = _normalizeRunes(rawInput);
    if (cleanedRunes.length != _encodedCharCount) {
      throw FormatException(
        'Recovery key must contain $_encodedCharCount characters '
        '(found ${cleanedRunes.length}).',
      );
    }

    final payload = _decodeBase32(cleanedRunes);
    final keyBytes = payload.sublist(0, PetalCrypto.keyLengthBytes);
    final providedChecksum = payload.sublist(PetalCrypto.keyLengthBytes);

    final expectedChecksum = await _computeChecksum(keyBytes);

    int diff = 0;
    for (int i = 0; i < _checksumBytes; i++) {
      diff |= providedChecksum[i] ^ expectedChecksum[i];
    }
    if (diff != 0) {
      throw const FormatException(
        'Recovery key checksum mismatch — please check for typos.',
      );
    }

    return SecretKey(keyBytes);
  }

  /// Returns `true` if [rawInput] is a syntactically and checksum-valid
  /// Recovery Key.
  static Future<bool> isValid(String rawInput) async {
    try {
      await decode(rawInput);
      return true;
    } on FormatException {
      return false;
    }
  }

  static Future<List<int>> _computeChecksum(List<int> keyBytes) async {
    final input = Uint8List(_checksumDomain.length + keyBytes.length);
    input.setAll(0, _checksumDomain);
    input.setAll(_checksumDomain.length, keyBytes);
    final digest = await _sha256.hash(input);
    return digest.bytes.sublist(0, _checksumBytes);
  }

  static List<int> _normalizeRunes(String input) {
    final runes = <int>[];
    for (final rune in input.runes) {
      // Skip whitespace, non-breaking spaces, ASCII hyphens, and Unicode dashes
      if (rune == 0x2D || // '-'
          rune == 0x20 || // ' '
          rune == 0x0A || // '\n'
          rune == 0x0D || // '\r'
          rune == 0x09 || // '\t'
          rune == 0x00A0 || // NBSP
          rune == 0x2011 || // non-breaking hyphen
          rune == 0x2012 || // figure dash
          rune == 0x2013 || // en-dash
          rune == 0x2014 || // em-dash
          rune == 0x2212) {
        continue;
      }
      // Uppercase ASCII lowercase letters only (avoiding e.g. 'ß' -> 'SS')
      if (rune >= 0x61 && rune <= 0x7A) {
        runes.add(rune - 0x20);
      } else {
        runes.add(rune);
      }
    }
    return runes;
  }

  static String _encodeBase32(Uint8List bytes) {
    final buffer = StringBuffer();
    int bitBuffer = 0;
    int bitsInBuffer = 0;

    for (final byte in bytes) {
      bitBuffer = (bitBuffer << 8) | byte;
      bitsInBuffer += 8;
      while (bitsInBuffer >= 5) {
        bitsInBuffer -= 5;
        final index = (bitBuffer >> bitsInBuffer) & 0x1F;
        bitBuffer &= (1 << bitsInBuffer) - 1;
        buffer.write(_alphabet[index]);
      }
    }
    return buffer.toString();
  }

  static Uint8List _decodeBase32(List<int> runes) {
    final output = Uint8List(_totalPayloadBytes);
    int outIndex = 0;
    int bitBuffer = 0;
    int bitsInBuffer = 0;

    for (final rune in runes) {
      final value = _charToValue[rune];
      if (value == null) {
        throw FormatException(
          'Illegal character "${String.fromCharCode(rune)}" in recovery key.',
        );
      }
      bitBuffer = (bitBuffer << 5) | value;
      bitsInBuffer += 5;
      if (bitsInBuffer >= 8) {
        bitsInBuffer -= 8;
        output[outIndex++] = (bitBuffer >> bitsInBuffer) & 0xFF;
        bitBuffer &= (1 << bitsInBuffer) - 1;
      }
    }
    return output;
  }
}
