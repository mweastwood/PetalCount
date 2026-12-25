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

  final int version;
  final String chartId;
  final String keyId;
  final Uint8List chartKeyBytes;

  PairingPayload({
    this.version = currentVersion,
    required this.chartId,
    required this.keyId,
    required List<int> chartKeyBytes,
  }) : chartKeyBytes = Uint8List.fromList(chartKeyBytes) {
    if (chartId.trim().isEmpty) {
      throw ArgumentError.value(
        chartId,
        'chartId',
        'chartId must not be empty',
      );
    }
    if (keyId.trim().isEmpty) {
      throw ArgumentError.value(keyId, 'keyId', 'keyId must not be empty');
    }
    if (this.chartKeyBytes.length != PetalCrypto.keyLengthBytes) {
      throw ArgumentError.value(
        this.chartKeyBytes.length,
        'chartKeyBytes',
        'chartKeyBytes must be ${PetalCrypto.keyLengthBytes} bytes',
      );
    }
  }

  SecretKey toSecretKey() => SecretKey(chartKeyBytes);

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
        'k': PetalCrypto.encodeBase64Url(payload.chartKeyBytes),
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
  /// - a `#pair=petalpair1:...` fragment string, or
  /// - a full URL containing `#pair=petalpair1:...`.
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
    if (chartId is! String || chartId.trim().isEmpty) {
      throw const FormatException('Pairing code missing chartId.');
    }
    if (keyId is! String || keyId.trim().isEmpty) {
      throw const FormatException('Pairing code missing keyId.');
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
  /// returns `null` if the URI does not contain a `#pair=` fragment.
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

    // Check if input is a full URI with a fragment
    final hashIndex = trimmed.indexOf('#');
    if (hashIndex != -1) {
      final fragment = trimmed.substring(hashIndex + 1);
      final fromFragment = _extractFromFragment(fragment);
      if (fromFragment != null) return fromFragment;
    }

    // Check bare fragment (`pair=petalpair1:...`)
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
        return Uri.decodeComponent(part.substring(eqIndex + 1)).trim();
      }
    }
    return null;
  }
}
