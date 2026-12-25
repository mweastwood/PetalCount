import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:meta/meta.dart';

import 'petal_crypto.dart';

/// Out-of-band spouse pairing payload transferred via QR code, copy-paste
/// pairing code, or `#pair=...` URL fragment (never sent to servers).
@immutable
class PairingPayload {
  static const int currentVersion = 1;

  static final RegExp _invalidIdChars = RegExp(r'[\s\x00-\x1F\x7F:/]');

  /// Returns `true` when [value] is a safe single-segment identifier for
  /// Firestore document paths and key-wrap context strings.
  static bool isValidIdentifierSegment(String value) {
    if (value.isEmpty || value != value.trim()) return false;
    if (value == '.' || value == '..') return false;
    if (_invalidIdChars.hasMatch(value)) return false;
    return true;
  }

  final int version;
  final String chartId;
  final String keyId;
  final Uint8List _chartKeyBytes;

  PairingPayload({
    this.version = currentVersion,
    required this.chartId,
    required this.keyId,
    required List<int> chartKeyBytes,
  }) : _chartKeyBytes = Uint8List.fromList(chartKeyBytes) {
    if (version != currentVersion) {
      throw ArgumentError.value(
        version,
        'version',
        'Unsupported pairing payload version (expected $currentVersion).',
      );
    }
    if (!isValidIdentifierSegment(chartId)) {
      throw ArgumentError.value(
        chartId,
        'chartId',
        'chartId must be a valid non-empty identifier without whitespace, ":", "/" or relative path dots',
      );
    }
    if (!isValidIdentifierSegment(keyId)) {
      throw ArgumentError.value(
        keyId,
        'keyId',
        'keyId must be a valid non-empty identifier without whitespace, ":", "/" or relative path dots',
      );
    }
    if (_chartKeyBytes.length != PetalCrypto.keyLengthBytes) {
      throw ArgumentError.value(
        _chartKeyBytes.length,
        'chartKeyBytes',
        'chartKeyBytes must be ${PetalCrypto.keyLengthBytes} bytes',
      );
    }
  }

  /// Returns a defensive copy of the 32-byte chart key so callers cannot
  /// mutate this [PairingPayload].
  Uint8List get chartKeyBytes => Uint8List.fromList(_chartKeyBytes);

  /// Returns a [SecretKey] wrapping a fresh copy of the chart key bytes.
  SecretKey toSecretKey() => SecretKey(Uint8List.fromList(_chartKeyBytes));

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! PairingPayload) return false;
    if (other.version != version ||
        other.chartId != chartId ||
        other.keyId != keyId ||
        other._chartKeyBytes.length != _chartKeyBytes.length) {
      return false;
    }
    int diff = 0;
    for (int i = 0; i < _chartKeyBytes.length; i++) {
      diff |= _chartKeyBytes[i] ^ other._chartKeyBytes[i];
    }
    return diff == 0;
  }

  @override
  int get hashCode =>
      Object.hash(version, chartId, keyId, Object.hashAll(_chartKeyBytes));

  /// Intentionally omits raw key bytes so logs never print secrets.
  @override
  String toString() =>
      'PairingPayload(v: $version, chartId: $chartId, keyId: $keyId)';
}

/// Encodes and decodes [PairingPayload] tokens for QR codes, pairing codes,
/// and `#pair=...` URL fragments.
class PairingPayloadCodec {
  const PairingPayloadCodec._();

  static const String prefix = 'petalpair1:';
  static const String fragmentKey = 'pair';

  /// Encodes [payload] into a compact `petalpair1:<base64url>` pairing string.
  static String encode(PairingPayload payload) {
    final jsonBytes = utf8.encode(
      jsonEncode({
        'v': payload.version,
        'c': payload.chartId,
        'id': payload.keyId,
        'k': PetalCrypto.encodeBase64Url(payload._chartKeyBytes),
      }),
    );
    return '$prefix${PetalCrypto.encodeBase64Url(jsonBytes)}';
  }

  /// Builds a shareable URL carrying the encoded pairing token strictly inside
  /// the URL fragment (`#pair=...`) so it is never sent in HTTP requests.
  static Uri toFragmentUrl({
    required Uri baseUri,
    required PairingPayload payload,
  }) {
    final token = encode(payload);
    return baseUri.replace(
      fragment: '$fragmentKey=${Uri.encodeComponent(token)}',
    );
  }

  /// Extracts and decodes a [PairingPayload] from:
  /// - a raw `petalpair1:...` token,
  /// - a `#pair=petalpair1:...` or `pair=petalpair1:...` fragment string, or
  /// - a full URL containing `#pair=petalpair1:...`.
  ///
  /// Rejects URLs carrying `pair=` in query parameters (`?pair=...`) to
  /// prevent accidental server-side leakage of chart keys.
  static PairingPayload decode(String rawInput) {
    final token = _extractToken(rawInput);
    if (!token.startsWith(prefix)) {
      throw const FormatException(
        'Invalid pairing code format (missing petalpair1: prefix).',
      );
    }

    final encodedBody = token.substring(prefix.length);
    if (encodedBody.isEmpty) {
      throw const FormatException('Pairing code payload is empty.');
    }

    final Map<String, dynamic> map;
    try {
      final decodedBytes = PetalCrypto.decodeBase64Url(encodedBody);
      final parsed = jsonDecode(utf8.decode(decodedBytes));
      if (parsed is! Map<String, dynamic>) {
        throw const FormatException('Pairing payload is not a JSON object.');
      }
      map = parsed;
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('Pairing code is corrupted or malformed.');
    }

    final version = map['v'];
    final chartId = map['c'];
    final keyId = map['id'];
    final encodedKey = map['k'];

    if (version is! int || version != PairingPayload.currentVersion) {
      throw FormatException('Unsupported pairing code version: $version.');
    }
    if (chartId is! String ||
        !PairingPayload.isValidIdentifierSegment(chartId)) {
      throw const FormatException('Pairing code has invalid chartId.');
    }
    if (keyId is! String || !PairingPayload.isValidIdentifierSegment(keyId)) {
      throw const FormatException('Pairing code has invalid keyId.');
    }
    if (encodedKey is! String || encodedKey.isEmpty) {
      throw const FormatException('Pairing code missing key material.');
    }

    final Uint8List keyBytes;
    try {
      keyBytes = PetalCrypto.decodeBase64Url(encodedKey);
    } catch (_) {
      throw const FormatException('Pairing code contains invalid key bytes.');
    }

    if (keyBytes.length != PetalCrypto.keyLengthBytes) {
      throw FormatException(
        'Pairing code key has invalid length: ${keyBytes.length}.',
      );
    }

    return PairingPayload(
      version: version,
      chartId: chartId,
      keyId: keyId,
      chartKeyBytes: keyBytes,
    );
  }

  /// Extracts a [PairingPayload] from a [Uri]'s fragment if present, or
  /// returns `null` if the URI does not contain a `#pair=` fragment parameter.
  ///
  /// Throws [FormatException] when a `#pair=` fragment parameter is present
  /// but contains malformed percent-encoding or an invalid pairing payload.
  static PairingPayload? tryDecodeFromUri(Uri uri) {
    if (uri.fragment.isEmpty) return null;
    final token = _extractFromFragment(uri.fragment);
    if (token == null) return null;
    return decode(token);
  }

  static String _extractToken(String rawInput) {
    final trimmed = rawInput.trim();
    if (trimmed.startsWith(prefix)) {
      return trimmed;
    }

    // Full URI or fragment string containing '#'
    final hashIndex = trimmed.indexOf('#');
    if (hashIndex != -1) {
      final fragment = trimmed.substring(hashIndex + 1);
      final fromFragment = _extractFromFragment(fragment);
      if (fromFragment != null) return fromFragment;
      throw const FormatException(
        'URL fragment does not contain a pairing code.',
      );
    }

    // Explicitly reject URLs or query strings without a '#' fragment so
    // pairing keys passed in HTTP query parameters (?pair=...) are never accepted.
    if (trimmed.contains('://') || trimmed.contains('?')) {
      throw const FormatException(
        'Pairing codes must be passed in a URL fragment (#pair=...), never a query parameter.',
      );
    }

    // Bare fragment (`pair=petalpair1:...` or `a=1&pair=petalpair1:...`)
    final fromBareFragment = _extractFromFragment(trimmed);
    if (fromBareFragment != null) return fromBareFragment;

    return trimmed;
  }

  static String? _extractFromFragment(String fragment) {
    for (final part in fragment.split('&')) {
      final eqIndex = part.indexOf('=');
      if (eqIndex == -1) continue;
      final key = part.substring(0, eqIndex);
      if (key == fragmentKey) {
        final rawValue = part.substring(eqIndex + 1);
        try {
          return Uri.decodeComponent(rawValue).trim();
        } on ArgumentError {
          throw const FormatException(
            'Pairing code fragment contains invalid percent-encoding.',
          );
        }
      }
    }
    return null;
  }
}
