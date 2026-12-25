import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:passkeys/authenticator.dart';
import 'package:passkeys/types.dart';
import 'package:petal_count/logic/logic.dart';

class _FakePasskeyAuthenticator extends PasskeyAuthenticator {
  Future<RegisterResponseType> Function(RegisterRequestType request)?
  onRegister;
  Future<AuthenticateResponseType> Function(AuthenticateRequestType request)?
  onAuthenticate;

  int registerCalls = 0;
  int authenticateCalls = 0;
  AuthenticateRequestType? lastAuthRequest;

  @override
  Future<RegisterResponseType> register(RegisterRequestType request) async {
    registerCalls++;
    return onRegister!(request);
  }

  @override
  Future<AuthenticateResponseType> authenticate(
    AuthenticateRequestType request,
  ) async {
    authenticateCalls++;
    lastAuthRequest = request;
    return onAuthenticate!(request);
  }
}

class _FakeWebAuthnRpClient implements WebAuthnRpClient {
  String prfSalt = PetalCrypto.encodeBase64Url(List.generate(32, (i) => i + 1));
  String credentialId = 'cred_test_123';
  Map<String, dynamic>? lastRegisterVerifyCred;
  Map<String, dynamic>? lastAuthVerifyCred;

  @override
  Future<WebAuthnRegistrationChallenge> getRegistrationOptions({
    required String idToken,
    required String rpId,
    String? displayName,
    String? replaceCredentialId,
    bool allowReplace = false,
  }) async {
    return WebAuthnRegistrationChallenge(
      challengeId: 'reg_challenge_1',
      rpId: rpId,
      prfSalt: prfSalt,
      options: {
        'challenge': PetalCrypto.encodeBase64Url(List.filled(32, 7)),
        'rp': {'id': rpId, 'name': 'PetalCount'},
        'user': {
          'id': PetalCrypto.encodeBase64Url(utf8.encode('uid_1')),
          'name': 'alice@example.com',
          'displayName': 'Alice',
        },
        'pubKeyCredParams': [
          {'type': 'public-key', 'alg': -7},
        ],
        'excludeCredentials': const <Map<String, dynamic>>[],
        'extensions': {
          'prf': {
            'eval': {'first': prfSalt},
          },
        },
      },
    );
  }

  @override
  Future<WebAuthnRegistrationVerification> verifyRegistration({
    required String idToken,
    required String challengeId,
    required Map<String, dynamic> credentialJson,
    required bool prfEnabled,
  }) async {
    lastRegisterVerifyCred = credentialJson;
    return WebAuthnRegistrationVerification(
      credentialId: credentialId,
      prfSalt: prfSalt,
      rpId: 'petal-count-dev.web.app',
      prfEnabled: prfEnabled,
    );
  }

  @override
  Future<WebAuthnAuthenticationChallenge> getAuthenticationOptions({
    required String idToken,
    required String rpId,
    String? credentialId,
  }) async {
    return WebAuthnAuthenticationChallenge(
      challengeId: 'auth_challenge_1',
      rpId: rpId,
      prfSalt: prfSalt,
      prfSaltsByCredentialId: {this.credentialId: prfSalt},
      options: {
        'challenge': PetalCrypto.encodeBase64Url(List.filled(32, 9)),
        'rpId': rpId,
        'userVerification': 'required',
        'allowCredentials': [
          {'type': 'public-key', 'id': credentialId ?? this.credentialId},
        ],
        'extensions': {
          'prf': {
            'eval': {'first': prfSalt},
          },
        },
      },
    );
  }

  @override
  Future<WebAuthnAuthenticationVerification> verifyAuthentication({
    required String idToken,
    required String challengeId,
    required Map<String, dynamic> credentialJson,
  }) async {
    lastAuthVerifyCred = credentialJson;
    return WebAuthnAuthenticationVerification(
      credentialId: credentialId,
      prfSalt: prfSalt,
      rpId: 'petal-count-dev.web.app',
    );
  }

  @override
  void dispose() {}
}

void main() {
  group('HttpWebAuthnRpClient', () {
    test(
      'sends Bearer token and strips PRF output secrets from verify payloads',
      () async {
        String? capturedAuthHeader;
        Map<String, dynamic>? capturedBody;

        final mockHttp = MockClient((request) async {
          capturedAuthHeader = request.headers['Authorization'];
          capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'success': true,
              'credentialId': 'cred_abc',
              'prfSalt': 'salt_xyz',
              'rpId': 'petal-count-dev.web.app',
              'prfEnabled': true,
            }),
            200,
          );
        });

        final client = HttpWebAuthnRpClient(
          httpClient: mockHttp,
          baseUrlProvider: () =>
              'https://us-central1-petal-count-dev.cloudfunctions.net/',
        );

        final res = await client.verifyRegistration(
          idToken: 'firebase_token_123',
          challengeId: 'ch_1',
          prfEnabled: true,
          credentialJson: {
            'id': 'cred_abc',
            'response': {'clientDataJSON': 'a', 'attestationObject': 'b'},
            'clientExtensionResults': {
              'prf': {
                'enabled': true,
                'results': {'first': 'SUPER_SECRET_PRF_OUTPUT_NEVER_SEND'},
              },
            },
          },
        );

        expect(res.credentialId, 'cred_abc');
        expect(capturedAuthHeader, 'Bearer firebase_token_123');
        final sentCred = capturedBody!['credential'] as Map<String, dynamic>;
        final sentExt =
            sentCred['clientExtensionResults'] as Map<String, dynamic>;
        final sentPrf = sentExt['prf'] as Map<String, dynamic>;
        expect(sentPrf['enabled'], isTrue);
        expect(sentPrf.containsKey('results'), isFalse);
      },
    );

    test(
      'throws WebAuthnRpClientException on non-200 error response',
      () async {
        final mockHttp = MockClient((request) async {
          return http.Response(
            jsonEncode({
              'success': false,
              'code': 'invalid_signature',
              'error': 'Bad signature',
            }),
            401,
          );
        });

        final client = HttpWebAuthnRpClient(
          httpClient: mockHttp,
          baseUrlProvider: () =>
              'https://us-central1-petal-count-dev.cloudfunctions.net',
        );

        await expectLater(
          () => client.verifyAuthentication(
            idToken: 'tok',
            challengeId: 'ch_1',
            credentialJson: const {},
          ),
          throwsA(
            isA<WebAuthnRpClientException>()
                .having((e) => e.statusCode, 'statusCode', 401)
                .having((e) => e.code, 'code', 'invalid_signature'),
          ),
        );
      },
    );
  });

  group('PluginPasskeyPrfService', () {
    final prfSecretB64 = PetalCrypto.encodeBase64Url(
      List.generate(32, (i) => 200 - i),
    );

    test(
      'single-step register returns wrapping key directly when create() yields prf.results.first',
      () async {
        final rp = _FakeWebAuthnRpClient();
        final auth = _FakePasskeyAuthenticator()
          ..onRegister = (_) async => RegisterResponseType(
            id: rp.credentialId,
            rawId: rp.credentialId,
            clientDataJSON: 'cd',
            attestationObject: 'ao',
            transports: const ['internal'],
            clientExtensionResults: {
              'prf': {
                'enabled': true,
                'results': {'first': prfSecretB64},
              },
            },
          );

        final service = PluginPasskeyPrfService(
          rpClient: rp,
          authenticator: auth,
          availabilityCheck: () async => true,
        );

        final outcome = await service.registerAndDeriveWrappingKey(
          userId: 'uid_1',
          idToken: 'id_tok',
        );

        expect(outcome.isSucceeded, isTrue);
        expect(outcome.credentialId, rp.credentialId);
        expect(auth.registerCalls, 1);
        expect(auth.authenticateCalls, 0);
        expect(outcome.toString(), isNot(contains(prfSecretB64)));
        final expectedKey = await PetalCrypto.deriveWrappingKeyFromPrf(
          prfSecret: PetalCrypto.decodeBase64Url(prfSecretB64),
          userId: 'uid_1',
        );
        expect(
          await outcome.wrappingKey!.extractBytes(),
          await expectedKey.extractBytes(),
        );
      },
    );

    test(
      'two-step register runs authenticate() automatically when create() returns prf.enabled without results',
      () async {
        final rp = _FakeWebAuthnRpClient();
        final auth = _FakePasskeyAuthenticator();
        auth.onRegister = (_) async => RegisterResponseType(
          id: rp.credentialId,
          rawId: rp.credentialId,
          clientDataJSON: 'cd',
          attestationObject: 'ao',
          transports: const ['internal'],
          clientExtensionResults: const {
            'prf': {'enabled': true},
          },
        );
        auth.onAuthenticate = (_) async => AuthenticateResponseType(
          id: rp.credentialId,
          rawId: rp.credentialId,
          clientDataJSON: 'cd2',
          authenticatorData: 'ad2',
          signature: 'sig2',
          userHandle: 'uh',
          clientExtensionResults: {
            'prf': {
              'results': {'first': prfSecretB64},
            },
          },
        );

        final service = PluginPasskeyPrfService(
          rpClient: rp,
          authenticator: auth,
          availabilityCheck: () async => true,
        );

        final outcome = await service.registerAndDeriveWrappingKey(
          userId: 'uid_1',
          idToken: 'id_tok',
        );

        expect(outcome.isSucceeded, isTrue);
        expect(auth.registerCalls, 1);
        expect(auth.authenticateCalls, 1);
        expect(auth.lastAuthRequest?.prf, rp.prfSalt);
      },
    );

    test(
      'returns prfUnsupported gracefully when authenticator does not support PRF',
      () async {
        final rp = _FakeWebAuthnRpClient();
        final auth = _FakePasskeyAuthenticator();
        auth.onRegister = (_) async => RegisterResponseType(
          id: rp.credentialId,
          rawId: rp.credentialId,
          clientDataJSON: 'cd',
          attestationObject: 'ao',
          transports: const ['internal'],
          clientExtensionResults: const {
            'prf': {'enabled': false},
          },
        );

        final service = PluginPasskeyPrfService(
          rpClient: rp,
          authenticator: auth,
        );

        final outcome = await service.registerAndDeriveWrappingKey(
          userId: 'uid_1',
          idToken: 'id_tok',
        );

        expect(outcome.status, PasskeyPrfStatus.prfUnsupported);
        expect(outcome.wrappingKey, isNull);
        expect(auth.authenticateCalls, 0);
      },
    );

    test(
      'maps cancellation and unsupported device exceptions cleanly',
      () async {
        final rp = _FakeWebAuthnRpClient();
        final auth = _FakePasskeyAuthenticator();
        auth.onRegister = (_) async =>
            throw PasskeyAuthCancelledException('user');
        auth.onAuthenticate = (_) async => throw DeviceNotSupportedException();

        final service = PluginPasskeyPrfService(
          rpClient: rp,
          authenticator: auth,
        );

        final regOutcome = await service.registerAndDeriveWrappingKey(
          userId: 'uid_1',
          idToken: 'id_tok',
        );
        expect(regOutcome.status, PasskeyPrfStatus.cancelled);

        final authOutcome = await service.authenticateAndDeriveWrappingKey(
          userId: 'uid_1',
          idToken: 'id_tok',
        );
        expect(authOutcome.status, PasskeyPrfStatus.passkeysUnavailable);
      },
    );
  });
}
