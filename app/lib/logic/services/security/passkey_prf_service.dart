import 'dart:async';
import 'dart:convert';

import 'package:core/core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:passkeys/authenticator.dart';
import 'package:passkeys/types.dart';

import '../../app_config.dart';

/// Outcome status for WebAuthn Passkey PRF registration or authentication.
enum PasskeyPrfStatus {
  /// Ceremony succeeded and a 256-bit wrapping key was derived from PRF output.
  succeeded,

  /// Passkey ceremony ran, but the authenticator/OS does not support the PRF
  /// extension. Callers should fall back gracefully to Recovery Key flow.
  prfUnsupported,

  /// Passkeys are not supported on this platform/device.
  passkeysUnavailable,

  /// The user cancelled the platform passkey sheet.
  cancelled,

  /// A transient or RP verification error occurred.
  failed,
}

/// Exception thrown by [WebAuthnRpClient] when the Relying Party server returns
/// a non-200 error response or invalid JSON payload.
class WebAuthnRpClientException implements Exception {
  final int statusCode;
  final String code;
  final String message;

  const WebAuthnRpClientException({
    required this.statusCode,
    required this.code,
    required this.message,
  });

  @override
  String toString() =>
      'WebAuthnRpClientException($statusCode, $code): $message';
}

/// Server-issued registration challenge and options from
/// `webAuthnRegisterOptions`.
@immutable
class WebAuthnRegistrationChallenge {
  final String challengeId;
  final String rpId;
  final String prfSalt;
  final Map<String, dynamic> options;

  const WebAuthnRegistrationChallenge({
    required this.challengeId,
    required this.rpId,
    required this.prfSalt,
    required this.options,
  });
}

/// Server verification response from `webAuthnRegisterVerify`.
@immutable
class WebAuthnRegistrationVerification {
  final String credentialId;
  final String prfSalt;
  final String rpId;
  final bool prfEnabled;

  const WebAuthnRegistrationVerification({
    required this.credentialId,
    required this.prfSalt,
    required this.rpId,
    required this.prfEnabled,
  });
}

/// Server-issued authentication challenge and options from
/// `webAuthnAuthOptions`.
@immutable
class WebAuthnAuthenticationChallenge {
  final String challengeId;
  final String rpId;
  final String prfSalt;
  final Map<String, String> prfSaltsByCredentialId;
  final Map<String, dynamic> options;

  const WebAuthnAuthenticationChallenge({
    required this.challengeId,
    required this.rpId,
    required this.prfSalt,
    required this.prfSaltsByCredentialId,
    required this.options,
  });
}

/// Server verification response from `webAuthnAuthVerify`.
@immutable
class WebAuthnAuthenticationVerification {
  final String credentialId;
  final String prfSalt;
  final String rpId;

  const WebAuthnAuthenticationVerification({
    required this.credentialId,
    required this.prfSalt,
    required this.rpId,
  });
}

/// Abstract client communicating with PetalCount's WebAuthn Relying Party
/// Cloud Functions.
abstract class WebAuthnRpClient {
  Future<WebAuthnRegistrationChallenge> getRegistrationOptions({
    required String idToken,
    required String rpId,
    String? displayName,
    String? replaceCredentialId,
    bool allowReplace = false,
  });

  Future<WebAuthnRegistrationVerification> verifyRegistration({
    required String idToken,
    required String challengeId,
    required Map<String, dynamic> credentialJson,
    required bool prfEnabled,
  });

  Future<WebAuthnAuthenticationChallenge> getAuthenticationOptions({
    required String idToken,
    required String rpId,
    String? credentialId,
  });

  Future<WebAuthnAuthenticationVerification> verifyAuthentication({
    required String idToken,
    required String challengeId,
    required Map<String, dynamic> credentialJson,
  });

  void dispose();
}

/// HTTPS implementation of [WebAuthnRpClient] targeting PetalCount's
/// `webAuthn*` Cloud Functions.
class HttpWebAuthnRpClient implements WebAuthnRpClient {
  static const Duration _defaultTimeout = Duration(seconds: 15);

  final http.Client _httpClient;
  final bool _ownsHttpClient;
  final String Function() _baseUrlProvider;
  final Duration _timeout;

  HttpWebAuthnRpClient({
    http.Client? httpClient,
    String Function()? baseUrlProvider,
    this._timeout = _defaultTimeout,
  }) : _httpClient = httpClient ?? http.Client(),
       _ownsHttpClient = httpClient == null,
       _baseUrlProvider =
           baseUrlProvider ?? (() => AppConfig.cloudFunctionsBaseUrl);

  @override
  Future<WebAuthnRegistrationChallenge> getRegistrationOptions({
    required String idToken,
    required String rpId,
    String? displayName,
    String? replaceCredentialId,
    bool allowReplace = false,
  }) async {
    final json = await _postJson(
      endpoint: 'webAuthnRegisterOptions',
      idToken: idToken,
      body: {
        'rpId': rpId,
        if (displayName != null && displayName.trim().isNotEmpty)
          'displayName': displayName.trim(),
        if (replaceCredentialId != null &&
            replaceCredentialId.trim().isNotEmpty)
          'replaceCredentialId': replaceCredentialId.trim(),
        if (allowReplace) 'allowReplace': true,
      },
    );
    final options = _requireMap(json['options'], 'options');
    return WebAuthnRegistrationChallenge(
      challengeId: _requireString(json['challengeId'], 'challengeId'),
      rpId: _requireString(json['rpId'], 'rpId'),
      prfSalt: _requireString(json['prfSalt'], 'prfSalt'),
      options: options,
    );
  }

  @override
  Future<WebAuthnRegistrationVerification> verifyRegistration({
    required String idToken,
    required String challengeId,
    required Map<String, dynamic> credentialJson,
    required bool prfEnabled,
  }) async {
    final sanitized = _stripPrfSecrets(credentialJson);
    final json = await _postJson(
      endpoint: 'webAuthnRegisterVerify',
      idToken: idToken,
      body: {
        'challengeId': challengeId,
        'credential': sanitized,
        'prfEnabled': prfEnabled,
      },
    );
    return WebAuthnRegistrationVerification(
      credentialId: _requireString(json['credentialId'], 'credentialId'),
      prfSalt: _requireString(json['prfSalt'], 'prfSalt'),
      rpId: _requireString(json['rpId'], 'rpId'),
      prfEnabled: json['prfEnabled'] == true,
    );
  }

  @override
  Future<WebAuthnAuthenticationChallenge> getAuthenticationOptions({
    required String idToken,
    required String rpId,
    String? credentialId,
  }) async {
    final json = await _postJson(
      endpoint: 'webAuthnAuthOptions',
      idToken: idToken,
      body: {
        'rpId': rpId,
        if (credentialId != null && credentialId.trim().isNotEmpty)
          'credentialId': credentialId.trim(),
      },
    );
    final options = _requireMap(json['options'], 'options');
    final rawSalts = json['prfSaltsByCredentialId'];
    final saltsMap = <String, String>{};
    if (rawSalts is Map) {
      for (final entry in rawSalts.entries) {
        if (entry.key is String && entry.value is String) {
          saltsMap[entry.key as String] = entry.value as String;
        }
      }
    }
    return WebAuthnAuthenticationChallenge(
      challengeId: _requireString(json['challengeId'], 'challengeId'),
      rpId: _requireString(json['rpId'], 'rpId'),
      prfSalt: _requireString(json['prfSalt'], 'prfSalt'),
      prfSaltsByCredentialId: Map.unmodifiable(saltsMap),
      options: options,
    );
  }

  @override
  Future<WebAuthnAuthenticationVerification> verifyAuthentication({
    required String idToken,
    required String challengeId,
    required Map<String, dynamic> credentialJson,
  }) async {
    final sanitized = _stripPrfSecrets(credentialJson);
    final json = await _postJson(
      endpoint: 'webAuthnAuthVerify',
      idToken: idToken,
      body: {'challengeId': challengeId, 'credential': sanitized},
    );
    return WebAuthnAuthenticationVerification(
      credentialId: _requireString(json['credentialId'], 'credentialId'),
      prfSalt: _requireString(json['prfSalt'], 'prfSalt'),
      rpId: _requireString(json['rpId'], 'rpId'),
    );
  }

  Future<Map<String, dynamic>> _postJson({
    required String endpoint,
    required String idToken,
    required Map<String, dynamic> body,
  }) async {
    final baseUrl = _baseUrlProvider().replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.parse('$baseUrl/$endpoint');
    final response = await _httpClient
        .post(
          uri,
          headers: {
            'Authorization': 'Bearer $idToken',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        )
        .timeout(_timeout);

    Map<String, dynamic>? decoded;
    try {
      final raw = jsonDecode(response.body);
      if (raw is Map) {
        decoded = Map<String, dynamic>.from(raw);
      }
    } catch (_) {
      decoded = null;
    }

    if (response.statusCode != 200 || decoded == null) {
      throw WebAuthnRpClientException(
        statusCode: response.statusCode,
        code: (decoded?['code'] as String?) ?? 'http_${response.statusCode}',
        message:
            (decoded?['error'] as String?) ??
            'WebAuthn Relying Party request failed (${response.statusCode}).',
      );
    }
    if (decoded['success'] != true) {
      throw WebAuthnRpClientException(
        statusCode: response.statusCode,
        code: (decoded['code'] as String?) ?? 'rp_error',
        message:
            (decoded['error'] as String?) ?? 'WebAuthn Relying Party error.',
      );
    }
    return decoded;
  }

  /// Defensively strips any `clientExtensionResults.prf.results` secret bytes
  /// before transmitting a WebAuthn credential payload to the Relying Party.
  static Map<String, dynamic> _stripPrfSecrets(Map<String, dynamic> raw) {
    final copy = Map<String, dynamic>.from(raw);
    final ext = copy['clientExtensionResults'];
    if (ext is Map) {
      final cleanExt = Map<String, dynamic>.from(ext);
      final prf = cleanExt['prf'];
      if (prf is Map) {
        final cleanPrf = <String, dynamic>{};
        if (prf['enabled'] is bool) {
          cleanPrf['enabled'] = prf['enabled'];
        }
        cleanExt['prf'] = cleanPrf;
      }
      copy['clientExtensionResults'] = cleanExt;
    }
    return copy;
  }

  static String _requireString(Object? raw, String field) {
    if (raw is! String || raw.trim().isEmpty) {
      throw WebAuthnRpClientException(
        statusCode: 500,
        code: 'invalid_rp_response',
        message: 'RP response missing required "$field".',
      );
    }
    return raw.trim();
  }

  static Map<String, dynamic> _requireMap(Object? raw, String field) {
    if (raw is! Map) {
      throw WebAuthnRpClientException(
        statusCode: 500,
        code: 'invalid_rp_response',
        message: 'RP response missing required "$field".',
      );
    }
    return Map<String, dynamic>.from(raw);
  }

  @override
  void dispose() {
    if (_ownsHttpClient) {
      _httpClient.close();
    }
  }
}

/// Result of registering a new Passkey and deriving its PRF wrapping key.
@immutable
class PasskeyPrfRegistrationOutcome {
  final PasskeyPrfStatus status;
  final String? credentialId;
  final String? prfSalt;
  final String? rpId;
  final SecretKey? wrappingKey;
  final String? errorMessage;

  const PasskeyPrfRegistrationOutcome({
    required this.status,
    this.credentialId,
    this.prfSalt,
    this.rpId,
    this.wrappingKey,
    this.errorMessage,
  });

  bool get isSucceeded =>
      status == PasskeyPrfStatus.succeeded &&
      credentialId != null &&
      prfSalt != null &&
      rpId != null &&
      wrappingKey != null;

  /// Intentionally omits [wrappingKey] so secrets never appear in logs.
  @override
  String toString() =>
      'PasskeyPrfRegistrationOutcome(status: $status, credentialId: $credentialId, rpId: $rpId)';
}

/// Result of authenticating with an existing Passkey and deriving its PRF
/// wrapping key.
@immutable
class PasskeyPrfAuthOutcome {
  final PasskeyPrfStatus status;
  final String? credentialId;
  final SecretKey? wrappingKey;
  final String? errorMessage;

  const PasskeyPrfAuthOutcome({
    required this.status,
    this.credentialId,
    this.wrappingKey,
    this.errorMessage,
  });

  bool get isSucceeded =>
      status == PasskeyPrfStatus.succeeded &&
      credentialId != null &&
      wrappingKey != null;

  /// Intentionally omits [wrappingKey] so secrets never appear in logs.
  @override
  String toString() =>
      'PasskeyPrfAuthOutcome(status: $status, credentialId: $credentialId)';
}

/// Abstract service wrapping WebAuthn Passkey PRF registration and assertion.
abstract class PasskeyPrfService {
  /// Returns `true` if the current device/browser supports Passkeys.
  Future<bool> isPasskeySupported();

  /// Registers a new Passkey with the WebAuthn PRF extension enabled and
  /// derives a 256-bit wrapping key bound to [userId].
  ///
  /// Handles the standard two-step WebAuthn flow where `create()` reports
  /// `prf.enabled == true` without immediately returning `prf.results.first`,
  /// by automatically following up with `authenticate()` using the newly
  /// created credential and its `prfSalt`.
  Future<PasskeyPrfRegistrationOutcome> registerAndDeriveWrappingKey({
    required String userId,
    required String idToken,
    String? rpId,
    String? displayName,
    String? replaceCredentialId,
    bool allowReplace = false,
  });

  /// Authenticates with an existing Passkey, verifies the assertion with the
  /// Relying Party, and derives the 256-bit wrapping key from `prf.results.first`.
  Future<PasskeyPrfAuthOutcome> authenticateAndDeriveWrappingKey({
    required String userId,
    required String idToken,
    String? rpId,
    String? credentialId,
    String? expectedPrfSalt,
  });

  void dispose();
}

/// Production [PasskeyPrfService] backed by Corbado's `passkeys` plugin
/// (`PasskeyAuthenticator`) and [WebAuthnRpClient].
class PluginPasskeyPrfService implements PasskeyPrfService {
  final WebAuthnRpClient _rpClient;
  final bool _ownsRpClient;
  final PasskeyAuthenticator _authenticator;
  final Future<bool> Function()? _availabilityCheck;
  final AppLogger? logger;

  PluginPasskeyPrfService({
    WebAuthnRpClient? rpClient,
    PasskeyAuthenticator? authenticator,
    this._availabilityCheck,
    this.logger,
  }) : _rpClient = rpClient ?? HttpWebAuthnRpClient(),
       _ownsRpClient = rpClient == null,
       _authenticator = authenticator ?? PasskeyAuthenticator();

  @override
  Future<bool> isPasskeySupported() async {
    try {
      if (_availabilityCheck != null) {
        return await _availabilityCheck();
      }
      final availability = _authenticator.getAvailability();
      if (kIsWeb) {
        final web = await availability.web();
        return web.hasPasskeySupport;
      }
      switch (defaultTargetPlatform) {
        case TargetPlatform.android:
          final android = await availability.android();
          return android.hasPasskeySupport;
        case TargetPlatform.iOS:
        case TargetPlatform.macOS:
          final apple = await availability.iOS();
          return apple.hasPasskeySupport;
        case TargetPlatform.windows:
          final win = await availability.windows();
          return win.hasPasskeySupport;
        case TargetPlatform.linux:
        case TargetPlatform.fuchsia:
          return false;
      }
    } on MissingPluginException {
      return false;
    } on UnsupportedError {
      return false;
    } catch (e, st) {
      logger?.warning(
        'Unable to determine Passkey availability',
        category: 'security',
        error: e,
        stackTrace: st,
      );
      return false;
    }
  }

  @override
  Future<PasskeyPrfRegistrationOutcome> registerAndDeriveWrappingKey({
    required String userId,
    required String idToken,
    String? rpId,
    String? displayName,
    String? replaceCredentialId,
    bool allowReplace = false,
  }) async {
    final effectiveRpId = rpId ?? AppConfig.webAuthnRpId;
    try {
      final challenge = await _rpClient.getRegistrationOptions(
        idToken: idToken,
        rpId: effectiveRpId,
        displayName: displayName,
        replaceCredentialId: replaceCredentialId,
        allowReplace: allowReplace,
      );
      final request = RegisterRequestType.fromJson(challenge.options);
      final regResponse = await _authenticator.register(request);

      final prfInfo = extractPrfResult(regResponse.clientExtensionResults);
      final prfEnabled = prfInfo.enabled || prfInfo.firstSecretB64 != null;

      final verification = await _rpClient.verifyRegistration(
        idToken: idToken,
        challengeId: challenge.challengeId,
        credentialJson: regResponse.toJson(),
        prfEnabled: prfEnabled,
      );

      // Case 1: Authenticator returned PRF output directly on create().
      if (prfInfo.firstSecretB64 != null) {
        final wrappingKey = await _deriveWrappingKeyZeroingSecret(
          prfSecretB64: prfInfo.firstSecretB64!,
          userId: userId,
        );
        if (wrappingKey != null) {
          return PasskeyPrfRegistrationOutcome(
            status: PasskeyPrfStatus.succeeded,
            credentialId: verification.credentialId,
            prfSalt: verification.prfSalt,
            rpId: verification.rpId,
            wrappingKey: wrappingKey,
          );
        }
      }

      // Case 2: Standard WebAuthn two-step flow — create() reports prf.enabled
      // without evaluating eval.first yet, so follow up with authenticate().
      if (prfEnabled) {
        final authOutcome = await authenticateAndDeriveWrappingKey(
          userId: userId,
          idToken: idToken,
          rpId: verification.rpId,
          credentialId: verification.credentialId,
          expectedPrfSalt: verification.prfSalt,
        );
        if (authOutcome.isSucceeded) {
          return PasskeyPrfRegistrationOutcome(
            status: PasskeyPrfStatus.succeeded,
            credentialId: verification.credentialId,
            prfSalt: verification.prfSalt,
            rpId: verification.rpId,
            wrappingKey: authOutcome.wrappingKey,
          );
        }
        return PasskeyPrfRegistrationOutcome(
          status: authOutcome.status,
          credentialId: verification.credentialId,
          prfSalt: verification.prfSalt,
          rpId: verification.rpId,
          errorMessage: authOutcome.errorMessage,
        );
      }

      // Case 3: Authenticator created a passkey without PRF support.
      return PasskeyPrfRegistrationOutcome(
        status: PasskeyPrfStatus.prfUnsupported,
        credentialId: verification.credentialId,
        prfSalt: verification.prfSalt,
        rpId: verification.rpId,
        errorMessage:
            'This device passkey provider does not support WebAuthn PRF '
            'encryption yet.',
      );
    } on PasskeyAuthCancelledException {
      return const PasskeyPrfRegistrationOutcome(
        status: PasskeyPrfStatus.cancelled,
        errorMessage: 'Passkey setup was cancelled.',
      );
    } on ExcludeCredentialsCanNotBeRegisteredException {
      return const PasskeyPrfRegistrationOutcome(
        status: PasskeyPrfStatus.failed,
        errorMessage:
            'A Passkey is already registered on this device. Retry Passkey '
            'setup or continue with your Recovery Key.',
      );
    } on DeviceNotSupportedException {
      return const PasskeyPrfRegistrationOutcome(
        status: PasskeyPrfStatus.passkeysUnavailable,
        errorMessage: 'Passkeys are not supported on this device.',
      );
    } on PasskeyUnsupportedException {
      return const PasskeyPrfRegistrationOutcome(
        status: PasskeyPrfStatus.passkeysUnavailable,
        errorMessage: 'Passkeys are not supported on this device.',
      );
    } on MissingPluginException {
      return const PasskeyPrfRegistrationOutcome(
        status: PasskeyPrfStatus.passkeysUnavailable,
        errorMessage: 'Passkeys are not available in this environment.',
      );
    } on UnsupportedError {
      return const PasskeyPrfRegistrationOutcome(
        status: PasskeyPrfStatus.passkeysUnavailable,
        errorMessage: 'Passkeys are not supported on this platform.',
      );
    } on WebAuthnRpClientException catch (e, st) {
      logger?.warning(
        'WebAuthn RP error during passkey registration (${e.code})',
        category: 'security',
        error: e,
        stackTrace: st,
      );
      return PasskeyPrfRegistrationOutcome(
        status: PasskeyPrfStatus.failed,
        errorMessage: e.message,
      );
    } catch (e, st) {
      logger?.error(
        'Unexpected error during Passkey PRF registration',
        category: 'security',
        error: e,
        stackTrace: st,
      );
      return const PasskeyPrfRegistrationOutcome(
        status: PasskeyPrfStatus.failed,
        errorMessage:
            'Could not register a Passkey right now. You can continue with '
            'your Recovery Key.',
      );
    }
  }

  @override
  Future<PasskeyPrfAuthOutcome> authenticateAndDeriveWrappingKey({
    required String userId,
    required String idToken,
    String? rpId,
    String? credentialId,
    String? expectedPrfSalt,
  }) async {
    final effectiveRpId = rpId ?? AppConfig.webAuthnRpId;
    try {
      final challenge = await _rpClient.getAuthenticationOptions(
        idToken: idToken,
        rpId: effectiveRpId,
        credentialId: credentialId,
      );
      final effectiveSalt = expectedPrfSalt ?? challenge.prfSalt;
      final baseRequest = AuthenticateRequestType.fromJson(
        challenge.options,
        preferImmediatelyAvailableCredentials: false,
      );
      final request = AuthenticateRequestType(
        relyingPartyId: baseRequest.relyingPartyId,
        challenge: baseRequest.challenge,
        mediation: baseRequest.mediation,
        preferImmediatelyAvailableCredentials: false,
        timeout: baseRequest.timeout,
        userVerification: baseRequest.userVerification ?? 'required',
        allowCredentials: baseRequest.allowCredentials,
        prf: effectiveSalt,
      );

      final authResponse = await _authenticator.authenticate(request);
      final prfInfo = extractPrfResult(authResponse.clientExtensionResults);

      final verification = await _rpClient.verifyAuthentication(
        idToken: idToken,
        challengeId: challenge.challengeId,
        credentialJson: authResponse.toJson(),
      );

      if (prfInfo.firstSecretB64 == null) {
        return PasskeyPrfAuthOutcome(
          status: PasskeyPrfStatus.prfUnsupported,
          credentialId: verification.credentialId,
          errorMessage:
              'This device did not return a Passkey PRF key. Please unlock '
              'with your Recovery Key instead.',
        );
      }

      final wrappingKey = await _deriveWrappingKeyZeroingSecret(
        prfSecretB64: prfInfo.firstSecretB64!,
        userId: userId,
      );
      if (wrappingKey == null) {
        return PasskeyPrfAuthOutcome(
          status: PasskeyPrfStatus.prfUnsupported,
          credentialId: verification.credentialId,
          errorMessage:
              'Passkey PRF output was invalid. Please unlock with your '
              'Recovery Key instead.',
        );
      }

      return PasskeyPrfAuthOutcome(
        status: PasskeyPrfStatus.succeeded,
        credentialId: verification.credentialId,
        wrappingKey: wrappingKey,
      );
    } on PasskeyAuthCancelledException {
      return const PasskeyPrfAuthOutcome(
        status: PasskeyPrfStatus.cancelled,
        errorMessage: 'Passkey unlock was cancelled.',
      );
    } on NoCredentialsAvailableException {
      return const PasskeyPrfAuthOutcome(
        status: PasskeyPrfStatus.failed,
        errorMessage:
            'No matching Passkey was found on this device. Use your Recovery '
            'Key instead.',
      );
    } on DeviceNotSupportedException {
      return const PasskeyPrfAuthOutcome(
        status: PasskeyPrfStatus.passkeysUnavailable,
        errorMessage: 'Passkeys are not supported on this device.',
      );
    } on PasskeyUnsupportedException {
      return const PasskeyPrfAuthOutcome(
        status: PasskeyPrfStatus.passkeysUnavailable,
        errorMessage: 'Passkeys are not supported on this device.',
      );
    } on MissingPluginException {
      return const PasskeyPrfAuthOutcome(
        status: PasskeyPrfStatus.passkeysUnavailable,
        errorMessage: 'Passkeys are not available in this environment.',
      );
    } on UnsupportedError {
      return const PasskeyPrfAuthOutcome(
        status: PasskeyPrfStatus.passkeysUnavailable,
        errorMessage: 'Passkeys are not supported on this platform.',
      );
    } on WebAuthnRpClientException catch (e, st) {
      logger?.warning(
        'WebAuthn RP error during passkey authentication (${e.code})',
        category: 'security',
        error: e,
        stackTrace: st,
      );
      return PasskeyPrfAuthOutcome(
        status: PasskeyPrfStatus.failed,
        errorMessage: e.message,
      );
    } catch (e, st) {
      logger?.error(
        'Unexpected error during Passkey PRF authentication',
        category: 'security',
        error: e,
        stackTrace: st,
      );
      return const PasskeyPrfAuthOutcome(
        status: PasskeyPrfStatus.failed,
        errorMessage:
            'Passkey unlock failed. Try again or use your Recovery Key.',
      );
    }
  }

  /// Extracts WebAuthn PRF `enabled` flag and Base64URL `results.first` output
  /// across Android, iOS/macOS, Windows, and Web response map shapes.
  @visibleForTesting
  static ({bool enabled, String? firstSecretB64}) extractPrfResult(
    Map<String?, Object?>? clientExtensionResults,
  ) {
    if (clientExtensionResults == null) {
      return (enabled: false, firstSecretB64: null);
    }
    final rawPrf = clientExtensionResults['prf'];
    if (rawPrf is! Map) {
      return (enabled: false, firstSecretB64: null);
    }
    final enabled = rawPrf['enabled'] == true;
    String? firstSecretB64;
    final rawResults = rawPrf['results'];
    if (rawResults is Map) {
      final first = rawResults['first'];
      if (first is String && first.trim().isNotEmpty) {
        firstSecretB64 = first.trim();
      } else if (first is List<int> && first.isNotEmpty) {
        firstSecretB64 = PetalCrypto.encodeBase64Url(first);
      }
    }
    return (enabled: enabled, firstSecretB64: firstSecretB64);
  }

  Future<SecretKey?> _deriveWrappingKeyZeroingSecret({
    required String prfSecretB64,
    required String userId,
  }) async {
    Uint8List? prfBytes;
    try {
      prfBytes = PetalCrypto.decodeBase64Url(prfSecretB64);
      if (prfBytes.length < 16) {
        return null;
      }
      return await PetalCrypto.deriveWrappingKeyFromPrf(
        prfSecret: prfBytes,
        userId: userId,
      );
    } catch (_) {
      return null;
    } finally {
      if (prfBytes != null) {
        prfBytes.fillRange(0, prfBytes.length, 0);
      }
    }
  }

  @override
  void dispose() {
    if (_ownsRpClient) {
      _rpClient.dispose();
    }
  }
}

/// Fallback [PasskeyPrfService] used in unit/widget tests or unsupported
/// platforms.
class UnsupportedPasskeyPrfService implements PasskeyPrfService {
  const UnsupportedPasskeyPrfService();

  @override
  Future<bool> isPasskeySupported() async => false;

  @override
  Future<PasskeyPrfRegistrationOutcome> registerAndDeriveWrappingKey({
    required String userId,
    required String idToken,
    String? rpId,
    String? displayName,
    String? replaceCredentialId,
    bool allowReplace = false,
  }) async {
    return const PasskeyPrfRegistrationOutcome(
      status: PasskeyPrfStatus.passkeysUnavailable,
      errorMessage: 'Passkeys are not supported on this device.',
    );
  }

  @override
  Future<PasskeyPrfAuthOutcome> authenticateAndDeriveWrappingKey({
    required String userId,
    required String idToken,
    String? rpId,
    String? credentialId,
    String? expectedPrfSalt,
  }) async {
    return const PasskeyPrfAuthOutcome(
      status: PasskeyPrfStatus.passkeysUnavailable,
      errorMessage: 'Passkeys are not supported on this device.',
    );
  }

  @override
  void dispose() {}
}
