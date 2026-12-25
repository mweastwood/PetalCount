import 'dart:convert';
import 'dart:typed_data';

import 'package:core/core.dart';
import 'package:cryptography/cryptography.dart';
import 'package:functions/src/handlers.dart';
import 'package:functions/src/interop/firebase_admin.dart';
import 'package:functions/src/interop/firebase_functions.dart';
import 'package:functions/src/webauthn/cbor_and_cose.dart';
import 'package:functions/src/webauthn/webauthn_rp.dart';
import 'package:test/test.dart';

import 'test_helpers.dart';

/// Minimal CBOR encoder for constructing deterministic WebAuthn test vectors.
Uint8List _encodeCbor(Object? value) {
  final out = BytesBuilder(copy: false);

  void writeTypeAndLength(int majorType, int length) {
    final prefix = majorType << 5;
    if (length < 24) {
      out.addByte(prefix | length);
    } else if (length < 256) {
      out.addByte(prefix | 24);
      out.addByte(length);
    } else if (length < 65536) {
      out.addByte(prefix | 25);
      out.addByte((length >> 8) & 0xFF);
      out.addByte(length & 0xFF);
    } else {
      out.addByte(prefix | 26);
      final bd = ByteData(4)..setUint32(0, length, Endian.big);
      out.add(bd.buffer.asUint8List());
    }
  }

  void writeValue(Object? v) {
    if (v == null) {
      out.addByte(0xF6);
    } else if (v is bool) {
      out.addByte(v ? 0xF5 : 0xF4);
    } else if (v is int) {
      if (v >= 0) {
        writeTypeAndLength(0, v);
      } else {
        writeTypeAndLength(1, -1 - v);
      }
    } else if (v is Uint8List) {
      writeTypeAndLength(2, v.length);
      out.add(v);
    } else if (v is String) {
      final bytes = utf8.encode(v);
      writeTypeAndLength(3, bytes.length);
      out.add(bytes);
    } else if (v is List) {
      writeTypeAndLength(4, v.length);
      for (final item in v) {
        writeValue(item);
      }
    } else if (v is Map) {
      writeTypeAndLength(5, v.length);
      for (final entry in v.entries) {
        writeValue(entry.key);
        writeValue(entry.value);
      }
    } else {
      throw ArgumentError('Unsupported CBOR test value: $v');
    }
  }

  writeValue(value);
  return out.toBytes();
}

Future<Uint8List> _buildAuthData({
  required String rpId,
  required int flags,
  int signCount = 0,
  Uint8List? credentialId,
  Map<int, Object>? coseKey,
}) async {
  final rpIdHash = (await Sha256().hash(utf8.encode(rpId))).bytes;
  final out = BytesBuilder(copy: false)
    ..add(rpIdHash)
    ..addByte(flags);
  final scBytes = ByteData(4)..setUint32(0, signCount, Endian.big);
  out.add(scBytes.buffer.asUint8List());

  if (credentialId != null && coseKey != null) {
    out.add(Uint8List(16)); // AAGUID
    final lenBytes = ByteData(2)..setUint16(0, credentialId.length, Endian.big);
    out.add(lenBytes.buffer.asUint8List());
    out.add(credentialId);
    out.add(_encodeCbor(coseKey));
  }
  return out.toBytes();
}

Future<Uint8List> _buildAttestationObject({
  required String rpId,
  required Uint8List credentialId,
  required Map<int, Object> coseKey,
  int flags = 0x45, // UP | UV | AT
  int signCount = 0,
}) async {
  final authData = await _buildAuthData(
    rpId: rpId,
    flags: flags,
    signCount: signCount,
    credentialId: credentialId,
    coseKey: coseKey,
  );
  return _encodeCbor({
    'fmt': 'none',
    'attStmt': <String, Object>{},
    'authData': authData,
  });
}

Map<String, dynamic> _buildClientData({
  required String type,
  required String challenge,
  required String origin,
  bool? crossOrigin,
}) {
  return {
    'type': type,
    'challenge': challenge,
    'origin': origin,
    if (crossOrigin != null) 'crossOrigin': crossOrigin,
  };
}

void main() {
  group('CBOR & COSE parsing', () {
    test('parses EC2 P-256 COSE key into JWK', () {
      final x = Uint8List.fromList(List.generate(32, (i) => i + 1));
      final y = Uint8List.fromList(List.generate(32, (i) => i + 33));
      final cose = parseCosePublicKey({
        1: 2,
        3: -7,
        -1: 1,
        -2: x,
        -3: y,
      });
      expect(cose.coseAlg, -7);
      expect(cose.jwk['kty'], 'EC');
      expect(cose.jwk['crv'], 'P-256');
      expect(PetalCrypto.decodeBase64Url(cose.jwk['x'] as String), x);
      expect(PetalCrypto.decodeBase64Url(cose.jwk['y'] as String), y);
    });

    test('parses Ed25519 OKP COSE key into JWK', () {
      final pub = Uint8List.fromList(List.generate(32, (i) => 255 - i));
      final cose = parseCosePublicKey({1: 1, 3: -8, -1: 6, -2: pub});
      expect(cose.coseAlg, -8);
      expect(cose.jwk['kty'], 'OKP');
      expect(cose.jwk['crv'], 'Ed25519');
      expect(PetalCrypto.decodeBase64Url(cose.jwk['x'] as String), pub);
    });

    test('rejects duplicate CBOR map keys and excessive nesting depth', () {
      // Map with 2 entries both having key 1: {1: 2, 1: 3}
      final dupMap = Uint8List.fromList([0xA2, 0x01, 0x02, 0x01, 0x03]);
      expect(
        () => decodeCbor(dupMap),
        throwsA(isA<WebAuthnFormatException>()),
      );

      // 20 nested single-element arrays exceeds max depth of 16
      final deepArray = Uint8List.fromList([...List.filled(20, 0x81), 0x00]);
      expect(
        () => decodeCbor(deepArray),
        throwsA(isA<WebAuthnFormatException>()),
      );
    });
  });

  group('WebAuthnRpService end-to-end (real Ed25519 signatures)', () {
    late MockFirestoreDatabase db;
    late DateTime currentTime;
    late WebAuthnRpService rp;
    const testUser = DecodedIdToken(
      uid: 'uid_alice',
      email: 'alice@example.com',
    );
    const rpId = 'petal-count-dev.web.app';

    setUp(() {
      db = MockFirestoreDatabase();
      currentTime = DateTime.utc(2026, 12, 25, 12, 0, 0);
      rp = WebAuthnRpService(
        db: db,
        config: const WebAuthnRpConfig(
          allowedRpIds: {'petal-count-dev.web.app', 'localhost'},
          allowedAndroidApkKeyHashes: {'validAndroidHash123'},
        ),
        now: () => currentTime,
      );
    });

    test('registers and authenticates a real Ed25519 passkey with PRF salt',
        () async {
      final keyPair = await Ed25519().newKeyPair();
      final pubKey = await keyPair.extractPublicKey();
      final credIdBytes = Uint8List.fromList(List.generate(32, (i) => i + 10));
      final credId = PetalCrypto.encodeBase64Url(credIdBytes);

      // 1. Registration options
      final regOpts = await rp.createRegistrationOptions(
        user: testUser,
        rpId: rpId,
      );
      final challengeId = regOpts['challengeId'] as String;
      final prfSalt = regOpts['prfSalt'] as String;
      final options = regOpts['options'] as Map<String, dynamic>;
      final challenge = options['challenge'] as String;
      expect(PetalCrypto.decodeBase64Url(prfSalt).length, 32);

      // 2. Build attestation & verify registration
      final clientDataJson = utf8.encode(
        jsonEncode(
          _buildClientData(
            type: 'webauthn.create',
            challenge: challenge,
            origin: 'https://$rpId',
          ),
        ),
      );
      final attestationObject = await _buildAttestationObject(
        rpId: rpId,
        credentialId: credIdBytes,
        coseKey: {
          1: 1,
          3: -8,
          -1: 6,
          -2: Uint8List.fromList(pubKey.bytes),
        },
      );

      final regVerify = await rp.verifyRegistration(
        user: testUser,
        challengeId: challengeId,
        prfEnabled: true,
        credential: {
          'id': credId,
          'rawId': credId,
          'response': {
            'clientDataJSON': PetalCrypto.encodeBase64Url(clientDataJson),
            'attestationObject': PetalCrypto.encodeBase64Url(attestationObject),
            'transports': ['internal'],
          },
        },
      );
      expect(regVerify['verified'], isTrue);
      expect(regVerify['credentialId'], credId);
      expect(regVerify['prfSalt'], prfSalt);

      // Replaying the same registration challenge must fail (single-use)
      await expectLater(
        () => rp.verifyRegistration(
          user: testUser,
          challengeId: challengeId,
          credential: {
            'id': credId,
            'rawId': credId,
            'response': {
              'clientDataJSON': PetalCrypto.encodeBase64Url(clientDataJson),
              'attestationObject':
                  PetalCrypto.encodeBase64Url(attestationObject),
            },
          },
        ),
        throwsA(
          isA<WebAuthnRpException>()
              .having((e) => e.code, 'code', 'challenge_not_found'),
        ),
      );

      // Subsequent registration options exclude the newly registered credential
      final nextRegOpts = await rp.createRegistrationOptions(
        user: testUser,
        rpId: rpId,
      );
      final excluded =
          (nextRegOpts['options'] as Map)['excludeCredentials'] as List;
      expect(excluded.length, 1);
      expect((excluded.first as Map)['id'], credId);

      // 3. Authentication options
      final authOpts = await rp.createAuthenticationOptions(
        user: testUser,
        rpId: rpId,
      );
      final authChallengeId = authOpts['challengeId'] as String;
      final authChallenge = (authOpts['options'] as Map)['challenge'] as String;
      expect(authOpts['prfSalt'], prfSalt);

      // 4. Sign assertion with Ed25519 private key & verify
      final authClientData = utf8.encode(
        jsonEncode(
          _buildClientData(
            type: 'webauthn.get',
            challenge: authChallenge,
            origin: 'https://$rpId',
          ),
        ),
      );
      final authData = await _buildAuthData(
        rpId: rpId,
        flags: 0x05, // UP | UV
        signCount: 1,
      );
      final clientDataHash = (await Sha256().hash(authClientData)).bytes;
      final signedBytes = Uint8List.fromList([...authData, ...clientDataHash]);
      final sig = await Ed25519().sign(signedBytes, keyPair: keyPair);

      final authVerify = await rp.verifyAuthentication(
        user: testUser,
        challengeId: authChallengeId,
        credential: {
          'id': credId,
          'rawId': credId,
          'response': {
            'clientDataJSON': PetalCrypto.encodeBase64Url(authClientData),
            'authenticatorData': PetalCrypto.encodeBase64Url(authData),
            'signature': PetalCrypto.encodeBase64Url(sig.bytes),
          },
        },
      );
      expect(authVerify['verified'], isTrue);
      expect(authVerify['credentialId'], credId);
      expect(authVerify['prfSalt'], prfSalt);

      // 5. Tampered signature must be rejected with 401 invalid_signature
      final authOpts2 = await rp.createAuthenticationOptions(
        user: testUser,
        rpId: rpId,
      );
      final authChallenge2 =
          (authOpts2['options'] as Map)['challenge'] as String;
      final authClientData2 = utf8.encode(
        jsonEncode(
          _buildClientData(
            type: 'webauthn.get',
            challenge: authChallenge2,
            origin: 'https://$rpId',
          ),
        ),
      );
      final authData2 = await _buildAuthData(
        rpId: rpId,
        flags: 0x05,
        signCount: 2,
      );
      final badSig = Uint8List.fromList(sig.bytes)..[0] ^= 0xFF;

      await expectLater(
        () => rp.verifyAuthentication(
          user: testUser,
          challengeId: authOpts2['challengeId'] as String,
          credential: {
            'id': credId,
            'rawId': credId,
            'response': {
              'clientDataJSON': PetalCrypto.encodeBase64Url(authClientData2),
              'authenticatorData': PetalCrypto.encodeBase64Url(authData2),
              'signature': PetalCrypto.encodeBase64Url(badSig),
            },
          },
        ),
        throwsA(
          isA<WebAuthnRpException>()
              .having((e) => e.statusCode, 'statusCode', 401)
              .having((e) => e.code, 'code', 'invalid_signature'),
        ),
      );
    });

    test(
        'rejects disallowed RP ID, wrong origin, expired challenge, missing UV',
        () async {
      // Disallowed RP ID
      await expectLater(
        () => rp.createRegistrationOptions(
          user: testUser,
          rpId: 'evil.example.com',
        ),
        throwsA(
          isA<WebAuthnRpException>()
              .having((e) => e.code, 'code', 'invalid_rp_id'),
        ),
      );

      // Expired challenge
      final regOpts = await rp.createRegistrationOptions(
        user: testUser,
        rpId: rpId,
      );
      currentTime = currentTime.add(const Duration(minutes: 6));
      await expectLater(
        () => rp.verifyRegistration(
          user: testUser,
          challengeId: regOpts['challengeId'] as String,
          credential: const {
            'id': 'abc',
            'response': {
              'clientDataJSON': 'e30',
              'attestationObject': 'oA',
            },
          },
        ),
        throwsA(
          isA<WebAuthnRpException>()
              .having((e) => e.code, 'code', 'challenge_expired'),
        ),
      );

      // Unlisted Android APK key hash rejected
      currentTime = DateTime.utc(2026, 12, 25, 12, 0, 0);
      final regOpts2 = await rp.createRegistrationOptions(
        user: testUser,
        rpId: rpId,
      );
      final badOriginClientData = utf8.encode(
        jsonEncode(
          _buildClientData(
            type: 'webauthn.create',
            challenge: (regOpts2['options'] as Map)['challenge'] as String,
            origin: 'android:apk-key-hash:untrustedHash',
          ),
        ),
      );
      await expectLater(
        () => rp.verifyRegistration(
          user: testUser,
          challengeId: regOpts2['challengeId'] as String,
          credential: {
            'id': 'cred_1',
            'response': {
              'clientDataJSON':
                  PetalCrypto.encodeBase64Url(badOriginClientData),
              'attestationObject': 'oA',
            },
          },
        ),
        throwsA(
          isA<WebAuthnRpException>()
              .having((e) => e.code, 'code', 'invalid_origin'),
        ),
      );

      // Missing UV flag rejected
      final regOpts3 = await rp.createRegistrationOptions(
        user: testUser,
        rpId: rpId,
      );
      final keyPair = await Ed25519().newKeyPair();
      final pubKey = await keyPair.extractPublicKey();
      final credIdBytes = Uint8List.fromList(List.generate(16, (i) => i));
      final credId = PetalCrypto.encodeBase64Url(credIdBytes);
      final validClientData = utf8.encode(
        jsonEncode(
          _buildClientData(
            type: 'webauthn.create',
            challenge: (regOpts3['options'] as Map)['challenge'] as String,
            origin: 'android:apk-key-hash:validAndroidHash123',
          ),
        ),
      );
      final noUvAttestation = await _buildAttestationObject(
        rpId: rpId,
        credentialId: credIdBytes,
        flags: 0x41, // UP | AT (UV missing!)
        coseKey: {1: 1, 3: -8, -1: 6, -2: Uint8List.fromList(pubKey.bytes)},
      );
      await expectLater(
        () => rp.verifyRegistration(
          user: testUser,
          challengeId: regOpts3['challengeId'] as String,
          credential: {
            'id': credId,
            'response': {
              'clientDataJSON': PetalCrypto.encodeBase64Url(validClientData),
              'attestationObject': PetalCrypto.encodeBase64Url(noUvAttestation),
            },
          },
        ),
        throwsA(
          isA<WebAuthnRpException>()
              .having((e) => e.code, 'code', 'user_not_verified'),
        ),
      );
    });
  });

  group('WebAuthn HTTP handlers', () {
    test('enforces POST method and Firebase Bearer ID Token', () async {
      final db = MockFirestoreDatabase();
      final auth = MockAuthService()
        ..onVerifyIdToken = (token) async {
          if (token == 'good_token') {
            return const DecodedIdToken(
              uid: 'uid_1',
              email: 'user@example.com',
            );
          }
          throw const FirebaseAuthException(
            code: 'auth/invalid-id-token',
            message: 'Bad token',
          );
        };

      // Non-POST -> 405
      final resMethod = TestHttpResponse();
      await handleWebAuthnRegisterOptions(
        TestHttpRequest(method: 'GET'),
        resMethod,
        db: db,
        auth: auth,
      );
      expect(resMethod.statusCode, 405);

      // Missing Authorization -> 401
      final resNoAuth = TestHttpResponse();
      await handleWebAuthnRegisterOptions(
        TestHttpRequest(
          method: 'POST',
          body: {'rpId': 'petal-count-dev.web.app'},
        ),
        resNoAuth,
        db: db,
        auth: auth,
      );
      expect(resNoAuth.statusCode, 401);

      // Invalid token -> 401
      final resBadAuth = TestHttpResponse();
      await handleWebAuthnRegisterOptions(
        TestHttpRequest(
          method: 'POST',
          headers: {'authorization': 'Bearer expired_token'},
          body: {'rpId': 'petal-count-dev.web.app'},
        ),
        resBadAuth,
        db: db,
        auth: auth,
      );
      expect(resBadAuth.statusCode, 401);

      // Valid token -> 200
      final resOk = TestHttpResponse();
      await handleWebAuthnRegisterOptions(
        TestHttpRequest(
          method: 'POST',
          headers: {'authorization': 'Bearer good_token'},
          body: {'rpId': 'petal-count-dev.web.app'},
        ),
        resOk,
        db: db,
        auth: auth,
      );
      expect(resOk.statusCode, 200);
      expect((resOk.responseData as Map)['success'], isTrue);
      expect((resOk.responseData as Map)['challengeId'], isA<String>());

      // Non-string displayName -> 400 (not 500)
      final resBadDisplayName = TestHttpResponse();
      await handleWebAuthnRegisterOptions(
        TestHttpRequest(
          method: 'POST',
          headers: {'authorization': 'Bearer good_token'},
          body: {'rpId': 'petal-count-dev.web.app', 'displayName': 12345},
        ),
        resBadDisplayName,
        db: db,
        auth: auth,
      );
      expect(resBadDisplayName.statusCode, 400);
    });

    test('rejects weak RSA COSE keys and AT flag on assertion authData',
        () async {
      // Leading-zero padded RSA modulus (< 2048 true bits)
      final paddedModulus = Uint8List(256)..[128] = 0x80;
      expect(
        () => parseCosePublicKey({
          1: 3,
          3: -257,
          -1: paddedModulus,
          -2: Uint8List.fromList([0x01, 0x00, 0x01]),
        }),
        throwsA(isA<WebAuthnFormatException>()),
      );

      // High bit < 0x80 on 256-byte modulus (2047-bit modulus)
      final shortBitModulus = Uint8List(256)..[0] = 0x7F;
      expect(
        () => parseCosePublicKey({
          1: 3,
          3: -257,
          -1: shortBitModulus,
          -2: Uint8List.fromList([0x01, 0x00, 0x01]),
        }),
        throwsA(isA<WebAuthnFormatException>()),
      );

      // Degenerate/even RSA exponents (e=1, e=2, leading zero)
      final validModulus = Uint8List(256)..[0] = 0x80;
      for (final badExp in [
        Uint8List.fromList([0x01]),
        Uint8List.fromList([0x02]),
        Uint8List.fromList([0x00, 0x03]),
      ]) {
        expect(
          () => parseCosePublicKey({
            1: 3,
            3: -257,
            -1: validModulus,
            -2: badExp,
          }),
          throwsA(isA<WebAuthnFormatException>()),
        );
      }

      // Assertion authData must reject AT flag (0x40)
      final keyPair = await Ed25519().newKeyPair();
      final pubKey = await keyPair.extractPublicKey();
      final authDataWithAt = await _buildAuthData(
        rpId: 'petal-count-dev.web.app',
        flags: 0x45,
        credentialId: Uint8List.fromList([1, 2, 3, 4]),
        coseKey: {1: 1, 3: -8, -1: 6, -2: Uint8List.fromList(pubKey.bytes)},
      );
      expect(
        () => parseAuthenticatorData(
          authDataWithAt,
          requireAttestedCredentialData: false,
        ),
        throwsA(isA<WebAuthnFormatException>()),
      );
    });

    test(
        'enforces signCount regression (including 0), crossOrigin, duplicate cred, replaceCredentialId, and evalByCredential',
        () async {
      final db = MockFirestoreDatabase();
      const user = DecodedIdToken(uid: 'uid_sec', email: 'sec@example.com');
      const rpId = 'petal-count-dev.web.app';
      final rp = WebAuthnRpService(
        db: db,
        config: const WebAuthnRpConfig(allowedRpIds: {rpId}),
      );

      final kp1 = await Ed25519().newKeyPair();
      final pub1 = await kp1.extractPublicKey();
      final cred1Bytes = Uint8List.fromList(List.generate(16, (i) => i + 1));
      final cred1 = PetalCrypto.encodeBase64Url(cred1Bytes);

      // Register cred1 with signCount = 5
      final reg1 = await rp.createRegistrationOptions(user: user, rpId: rpId);
      final reg1Cd = utf8.encode(
        jsonEncode(
          _buildClientData(
            type: 'webauthn.create',
            challenge: (reg1['options'] as Map)['challenge'] as String,
            origin: 'https://$rpId',
          ),
        ),
      );
      final reg1Att = await _buildAttestationObject(
        rpId: rpId,
        credentialId: cred1Bytes,
        signCount: 5,
        coseKey: {1: 1, 3: -8, -1: 6, -2: Uint8List.fromList(pub1.bytes)},
      );
      await rp.verifyRegistration(
        user: user,
        challengeId: reg1['challengeId'] as String,
        prfEnabled: true,
        credential: {
          'id': cred1,
          'rawId': cred1,
          'response': {
            'clientDataJSON': PetalCrypto.encodeBase64Url(reg1Cd),
            'attestationObject': PetalCrypto.encodeBase64Url(reg1Att),
          },
        },
      );

      // Duplicate credential registration without allowReplace -> 409
      final regDup = await rp.createRegistrationOptions(user: user, rpId: rpId);
      final regDupCd = utf8.encode(
        jsonEncode(
          _buildClientData(
            type: 'webauthn.create',
            challenge: (regDup['options'] as Map)['challenge'] as String,
            origin: 'https://$rpId',
          ),
        ),
      );
      await expectLater(
        () => rp.verifyRegistration(
          user: user,
          challengeId: regDup['challengeId'] as String,
          credential: {
            'id': cred1,
            'rawId': cred1,
            'response': {
              'clientDataJSON': PetalCrypto.encodeBase64Url(regDupCd),
              'attestationObject': PetalCrypto.encodeBase64Url(reg1Att),
            },
          },
        ),
        throwsA(
          isA<WebAuthnRpException>()
              .having((e) => e.statusCode, 'statusCode', 409)
              .having((e) => e.code, 'code', 'credential_already_registered'),
        ),
      );

      // crossOrigin: true rejected
      final regCross =
          await rp.createRegistrationOptions(user: user, rpId: rpId);
      final regCrossCd = utf8.encode(
        jsonEncode(
          _buildClientData(
            type: 'webauthn.create',
            challenge: (regCross['options'] as Map)['challenge'] as String,
            origin: 'https://$rpId',
            crossOrigin: true,
          ),
        ),
      );
      await expectLater(
        () => rp.verifyRegistration(
          user: user,
          challengeId: regCross['challengeId'] as String,
          credential: {
            'id': cred1,
            'rawId': cred1,
            'response': {
              'clientDataJSON': PetalCrypto.encodeBase64Url(regCrossCd),
              'attestationObject': PetalCrypto.encodeBase64Url(reg1Att),
            },
          },
        ),
        throwsA(
          isA<WebAuthnRpException>()
              .having((e) => e.code, 'code', 'cross_origin_disallowed'),
        ),
      );

      // signCount regression (0 <= 5 AND 5 <= 5) both rejected!
      for (final badSignCount in [0, 5]) {
        final authOpts =
            await rp.createAuthenticationOptions(user: user, rpId: rpId);
        final cd = utf8.encode(
          jsonEncode(
            _buildClientData(
              type: 'webauthn.get',
              challenge: (authOpts['options'] as Map)['challenge'] as String,
              origin: 'https://$rpId',
            ),
          ),
        );
        final ad = await _buildAuthData(
          rpId: rpId,
          flags: 0x05,
          signCount: badSignCount,
        );
        final hash = (await Sha256().hash(cd)).bytes;
        final sig = await Ed25519()
            .sign(Uint8List.fromList([...ad, ...hash]), keyPair: kp1);
        await expectLater(
          () => rp.verifyAuthentication(
            user: user,
            challengeId: authOpts['challengeId'] as String,
            credential: {
              'id': cred1,
              'rawId': cred1,
              'response': {
                'clientDataJSON': PetalCrypto.encodeBase64Url(cd),
                'authenticatorData': PetalCrypto.encodeBase64Url(ad),
                'signature': PetalCrypto.encodeBase64Url(sig.bytes),
              },
            },
          ),
          throwsA(
            isA<WebAuthnRpException>()
                .having((e) => e.code, 'code', 'sign_count_regression'),
          ),
        );
      }

      // Register second credential -> authOptions emits evalByCredential map
      final kp2 = await Ed25519().newKeyPair();
      final pub2 = await kp2.extractPublicKey();
      final cred2Bytes = Uint8List.fromList(List.generate(16, (i) => i + 50));
      final cred2 = PetalCrypto.encodeBase64Url(cred2Bytes);
      final reg2 = await rp.createRegistrationOptions(user: user, rpId: rpId);
      final reg2Cd = utf8.encode(
        jsonEncode(
          _buildClientData(
            type: 'webauthn.create',
            challenge: (reg2['options'] as Map)['challenge'] as String,
            origin: 'https://$rpId',
          ),
        ),
      );
      final reg2Att = await _buildAttestationObject(
        rpId: rpId,
        credentialId: cred2Bytes,
        coseKey: {1: 1, 3: -8, -1: 6, -2: Uint8List.fromList(pub2.bytes)},
      );
      await rp.verifyRegistration(
        user: user,
        challengeId: reg2['challengeId'] as String,
        prfEnabled: true,
        credential: {
          'id': cred2,
          'rawId': cred2,
          'response': {
            'clientDataJSON': PetalCrypto.encodeBase64Url(reg2Cd),
            'attestationObject': PetalCrypto.encodeBase64Url(reg2Att),
          },
        },
      );

      final multiAuthOpts =
          await rp.createAuthenticationOptions(user: user, rpId: rpId);
      final prfExt = ((multiAuthOpts['options'] as Map)['extensions']
          as Map)['prf'] as Map;
      expect(prfExt.containsKey('evalByCredential'), isTrue);
      final evalByCred = prfExt['evalByCredential'] as Map;
      expect(evalByCred.keys, containsAll([cred1, cred2]));

      // replaceCredentialId excludes cred2 but omits cred1 and cleans up cred1
      final kp3 = await Ed25519().newKeyPair();
      final pub3 = await kp3.extractPublicKey();
      final cred3Bytes = Uint8List.fromList(List.generate(16, (i) => i + 90));
      final cred3 = PetalCrypto.encodeBase64Url(cred3Bytes);
      final regReplace = await rp.createRegistrationOptions(
        user: user,
        rpId: rpId,
        replaceCredentialId: cred1,
      );
      final excludedIds =
          ((regReplace['options'] as Map)['excludeCredentials'] as List)
              .map((e) => (e as Map)['id'])
              .toList();
      expect(excludedIds, isNot(contains(cred1)));
      expect(excludedIds, contains(cred2));

      final reg3Cd = utf8.encode(
        jsonEncode(
          _buildClientData(
            type: 'webauthn.create',
            challenge: (regReplace['options'] as Map)['challenge'] as String,
            origin: 'https://$rpId',
          ),
        ),
      );
      final reg3Att = await _buildAttestationObject(
        rpId: rpId,
        credentialId: cred3Bytes,
        coseKey: {1: 1, 3: -8, -1: 6, -2: Uint8List.fromList(pub3.bytes)},
      );
      await rp.verifyRegistration(
        user: user,
        challengeId: regReplace['challengeId'] as String,
        prfEnabled: true,
        credential: {
          'id': cred3,
          'rawId': cred3,
          'response': {
            'clientDataJSON': PetalCrypto.encodeBase64Url(reg3Cd),
            'attestationObject': PetalCrypto.encodeBase64Url(reg3Att),
          },
        },
      );
      final oldSnap = await db
          .collection('users')
          .doc(user.uid)
          .collection('passkeys')
          .doc(cred1)
          .get();
      expect(oldSnap.exists, isFalse);
    });
  });
}
