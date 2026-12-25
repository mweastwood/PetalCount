import 'dart:convert';
import 'dart:js' as js;
import 'dart:typed_data';

final Map<String, String?> _testEnvOverrides = {};

void setTestEnvOverride(String name, String? value) {
  _testEnvOverrides[name] = value;
}

void clearTestEnvOverrides() {
  _testEnvOverrides.clear();
}

String? getEnv(String name) {
  if (_testEnvOverrides.containsKey(name)) {
    return _testEnvOverrides[name];
  }
  final process = js.context['process'];
  if (process != null) {
    final env = process['env'];
    if (env != null) {
      return env[name] as String?;
    }
  }
  return null;
}

void exportFunction(String name, dynamic fn) {
  final exports = js.context['exports'];
  if (exports != null) {
    exports[name] = fn;
  }
}

void Function(String message)? onLogInfo;
void Function(String message)? onLogWarn;
void Function(String message, dynamic error)? onLogError;

js.JsObject? _loggerInstance;
js.JsObject get _logger {
  _loggerInstance ??= js.context
      .callMethod('require', ['firebase-functions/logger']) as js.JsObject;
  return _loggerInstance!;
}

void logInfo(String message) {
  onLogInfo?.call(message);
  try {
    _logger.callMethod('info', [message]);
  } catch (_) {
    // ignore: avoid_print
    print('[INFO] $message');
  }
}

void logWarn(String message) {
  onLogWarn?.call(message);
  try {
    _logger.callMethod('warn', [message]);
  } catch (_) {
    // ignore: avoid_print
    print('[WARN] $message');
  }
}

void logError(String message, [dynamic error]) {
  onLogError?.call(message, error);
  try {
    if (error != null) {
      _logger.callMethod('error', [message, error]);
    } else {
      _logger.callMethod('error', [message]);
    }
  } catch (_) {
    // ignore: avoid_print
    print('[ERROR] $message ${error ?? ""}');
  }
}

({int hour, String dateKey}) formatLocalTimeInZone(
  DateTime now,
  String timeZone,
) {
  final intl = js.context['Intl'] as js.JsObject;
  final dateTimeFormatCtor = intl['DateTimeFormat'] as js.JsFunction;
  final jsDate = js.JsObject(js.context['Date'], [now.millisecondsSinceEpoch]);

  final hourFormatter = js.JsObject(dateTimeFormatCtor, [
    'en-US',
    js.JsObject.jsify({
      'hour': 'numeric',
      'hourCycle': 'h23',
      'timeZone': timeZone,
    }),
  ]);
  final hourStr = hourFormatter.callMethod('format', [jsDate]) as String;
  final hour = int.parse(hourStr);

  final dateFormatter = js.JsObject(dateTimeFormatCtor, [
    'en-CA',
    js.JsObject.jsify({
      'year': 'numeric',
      'month': '2-digit',
      'day': '2-digit',
      'timeZone': timeZone,
    }),
  ]);
  final dateKey = dateFormatter.callMethod('format', [jsDate]) as String;

  return (hour: hour, dateKey: dateKey);
}

js.JsObject? _nodeCrypto;
js.JsObject get _crypto {
  _nodeCrypto ??= js.context.callMethod('require', ['crypto']) as js.JsObject;
  return _nodeCrypto!;
}

dynamic _toNodeBuffer(List<int> bytes) {
  final bufferCtor = js.context['Buffer'] as js.JsObject;
  return bufferCtor.callMethod('from', [base64Encode(bytes), 'base64']);
}

Uint8List randomSecureBytes(int length) {
  if (length < 0) {
    throw ArgumentError.value(length, 'length', 'Length must be >= 0.');
  }
  if (length == 0) return Uint8List(0);
  final raw = _crypto.callMethod('randomBytes', [length]);
  if (raw is Uint8List) {
    return Uint8List.fromList(raw);
  }
  if (raw is List<int>) {
    return Uint8List.fromList(raw);
  }
  final b64 = (raw as js.JsObject).callMethod('toString', ['base64']) as String;
  return Uint8List.fromList(base64Decode(b64));
}

Future<Uint8List> sha256Bytes(List<int> data) async {
  final hash = _crypto.callMethod('createHash', ['sha256']) as js.JsObject;
  hash.callMethod('update', [_toNodeBuffer(data)]);
  final b64 = hash.callMethod('digest', ['base64']) as String;
  return Uint8List.fromList(base64Decode(b64));
}

bool _jwkMatchesCoseAlg(Map<String, dynamic> jwk, int coseAlg) {
  return switch (coseAlg) {
    -7 => jwk['kty'] == 'EC' && jwk['crv'] == 'P-256',
    -257 => jwk['kty'] == 'RSA',
    -8 => jwk['kty'] == 'OKP' && jwk['crv'] == 'Ed25519',
    _ => false,
  };
}

Future<bool> validateWebAuthnPublicKey({
  required Map<String, dynamic> jwk,
  required int coseAlg,
}) async {
  if (!_jwkMatchesCoseAlg(jwk, coseAlg)) return false;
  try {
    final parsedJwk = js.context['JSON'].callMethod('parse', [jsonEncode(jwk)]);
    final keyInput = js.JsObject.jsify({
      'key': parsedJwk,
      'format': 'jwk',
    });
    _crypto.callMethod('createPublicKey', [keyInput]);
    return true;
  } catch (_) {
    return false;
  }
}

Future<bool> verifyWebAuthnSignature({
  required Map<String, dynamic> jwk,
  required int coseAlg,
  required List<int> signedData,
  required List<int> signature,
}) async {
  if (!_jwkMatchesCoseAlg(jwk, coseAlg)) return false;
  try {
    final String? digestAlg = switch (coseAlg) {
      -7 => 'sha256', // ES256 (ECDSA P-256 + SHA-256)
      -257 => 'sha256', // RS256 (RSASSA-PKCS1-v1_5 + SHA-256)
      -8 => null, // EdDSA (Ed25519)
      _ => '__unsupported__',
    };
    if (digestAlg == '__unsupported__') {
      return false;
    }

    final parsedJwk = js.context['JSON'].callMethod('parse', [jsonEncode(jwk)]);
    final keyInput = js.JsObject.jsify({
      'key': parsedJwk,
      'format': 'jwk',
    });
    final publicKey = _crypto.callMethod('createPublicKey', [keyInput]);
    final dataBuf = _toNodeBuffer(signedData);
    final sigBuf = _toNodeBuffer(signature);

    final verified = _crypto.callMethod('verify', [
      digestAlg,
      dataBuf,
      publicKey,
      sigBuf,
    ]);
    return verified == true;
  } catch (_) {
    return false;
  }
}
