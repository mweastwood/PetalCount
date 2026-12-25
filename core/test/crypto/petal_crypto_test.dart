import 'dart:convert';
import 'dart:typed_data';

import 'package:core/core.dart';
import 'package:test/test.dart';

void main() {
  group('EncryptedEnvelope', () {
    test('identifies encrypted vs legacy plaintext documents', () {
      expect(EncryptedEnvelope.isEncryptedDocument(null), isFalse);
      expect(EncryptedEnvelope.isEncryptedDocument(const {}), isFalse);
      expect(
        EncryptedEnvelope.isEncryptedDocument({
          'id': '2026-06-01',
          'startDate': '2026-06-01',
          'dailyEntries': <String, dynamic>{},
        }),
        isFalse,
      );
      expect(
        EncryptedEnvelope.tryFromMap({
          'id': '2026-06-01',
          'startDate': '2026-06-01',
        }),
        isNull,
      );

      final envelopeMap = {
        'encryptionVersion': 1,
        'keyId': 'key-1',
        'nonce': 'abc',
        'ciphertext': 'def',
      };
      expect(EncryptedEnvelope.isEncryptedDocument(envelopeMap), isTrue);

      final parsed = EncryptedEnvelope.fromMap(envelopeMap);
      expect(parsed.encryptionVersion, 1);
      expect(parsed.keyId, 'key-1');
      expect(parsed.toMap(), equals(envelopeMap));
      expect(parsed.toString(), isNot(contains('abc')));
      expect(parsed.toString(), isNot(contains('def')));
      expect(EncryptedEnvelope.tryFromMap(envelopeMap), equals(parsed));
    });

    test(
      'flags corrupted encrypted documents instead of treating them as legacy plaintext',
      () {
        final corruptedDoc = {'encryptionVersion': 1, 'keyId': 'key-1'};
        expect(EncryptedEnvelope.isEncryptedDocument(corruptedDoc), isTrue);
        expect(
          () => EncryptedEnvelope.tryFromMap(corruptedDoc),
          throwsFormatException,
        );
      },
    );

    test('throws FormatException for malformed envelope maps', () {
      expect(
        () => EncryptedEnvelope.fromMap({'encryptionVersion': 0}),
        throwsFormatException,
      );
      expect(
        () => EncryptedEnvelope.fromMap({
          'encryptionVersion': 1,
          'keyId': '',
          'nonce': 'a',
          'ciphertext': 'b',
        }),
        throwsFormatException,
      );
      expect(
        () => EncryptedEnvelope.fromMap({
          'encryptionVersion': 1,
          'keyId': 'k1',
          'nonce': '',
          'ciphertext': 'b',
        }),
        throwsFormatException,
      );
      expect(
        () => EncryptedEnvelope.fromMap({
          'encryptionVersion': 1,
          'keyId': 'k1',
          'nonce': 'a',
          'ciphertext': '',
        }),
        throwsFormatException,
      );
    });
  });

  group('PetalCrypto', () {
    test('generates valid v4 UUIDs and 32-byte random keys', () async {
      final keyA = await PetalCrypto.generateRandomKey();
      final keyB = await PetalCrypto.generateRandomKey();
      expect(await keyA.extractBytes(), hasLength(32));
      expect(
        await keyA.extractBytes(),
        isNot(equals(await keyB.extractBytes())),
      );

      final uuidRegex = RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
      );
      final id1 = PetalCrypto.generateOpaqueDocId();
      final id2 = PetalCrypto.generateOpaqueDocId();
      expect(uuidRegex.hasMatch(id1), isTrue);
      expect(uuidRegex.hasMatch(id2), isTrue);
      expect(id1, isNot(equals(id2)));

      expect(() => PetalCrypto.randomBytes(-1), throwsArgumentError);
      expect(PetalCrypto.randomBytes(0), isEmpty);
    });

    test('decodeBase64Url handles padded, unpadded, and whitespace inputs', () {
      final data = Uint8List.fromList([1, 2, 3, 4, 5]);
      final unpadded = PetalCrypto.encodeBase64Url(data);
      expect(unpadded, isNot(contains('=')));
      final padded = base64UrlEncode(data);
      expect(padded, contains('='));
      expect(PetalCrypto.decodeBase64Url(unpadded), equals(data));
      expect(PetalCrypto.decodeBase64Url('  $padded  '), equals(data));
    });

    test('buildDocumentAad rejects empty or delimiter-injecting segments', () {
      expect(
        () => PetalCrypto.buildDocumentAad(
          chartId: 'a/b',
          collection: 'c',
          docId: 'd',
        ),
        throwsArgumentError,
      );
      expect(
        () => PetalCrypto.buildDocumentAad(
          chartId: '',
          collection: 'cycles',
          docId: 'doc-1',
        ),
        throwsArgumentError,
      );
      expect(
        () => PetalCrypto.buildDocumentAad(
          chartId: 'chart-1',
          collection: 'cycles/extra',
          docId: 'doc-1',
        ),
        throwsArgumentError,
      );
      expect(
        () => PetalCrypto.buildDocumentAad(
          chartId: 'chart-1',
          collection: 'cycles',
          docId: 'doc\x001',
        ),
        throwsArgumentError,
      );
    });

    test(
      'encryptJsonMap and decryptJsonMap roundtrip, generate unique nonces, and bind keyId + AAD',
      () async {
        final key = await PetalCrypto.generateRandomKey();
        final wrongKey = await PetalCrypto.generateRandomKey();
        final aad = PetalCrypto.buildDocumentAad(
          chartId: 'chart-1',
          collection: 'cycles',
          docId: 'doc-uuid-1',
        );
        final wrongAad = PetalCrypto.buildDocumentAad(
          chartId: 'chart-1',
          collection: 'cycles',
          docId: 'doc-uuid-2',
        );

        final plaintext = <String, dynamic>{
          'id': 'doc-uuid-1',
          'startDate': '2026-06-01',
          'bipCodes': ['6C'],
          'comments': 'Sensitive observation note 🌸 café 日本語',
        };

        final envelope = await PetalCrypto.encryptJsonMap(
          plaintext: plaintext,
          key: key,
          keyId: 'ck-1',
          aad: aad,
        );
        final secondEnvelope = await PetalCrypto.encryptJsonMap(
          plaintext: plaintext,
          key: key,
          keyId: 'ck-1',
          aad: aad,
        );

        // Fresh random nonce on every encryption
        expect(envelope.nonce, isNot(equals(secondEnvelope.nonce)));
        expect(envelope.ciphertext, isNot(equals(secondEnvelope.ciphertext)));

        // Ciphertext does not leak plaintext strings
        expect(envelope.ciphertext, isNot(contains('Sensitive')));
        expect(envelope.ciphertext, isNot(contains('2026-06-01')));

        // Valid decryption succeeds (including Unicode & empty map)
        final decrypted = await PetalCrypto.decryptJsonMap(
          envelope: envelope,
          key: key,
          aad: aad,
        );
        expect(decrypted, equals(plaintext));

        final emptyEnv = await PetalCrypto.encryptJsonMap(
          plaintext: const {},
          key: key,
          keyId: 'ck-1',
          aad: aad,
        );
        expect(
          await PetalCrypto.decryptJsonMap(
            envelope: emptyEnv,
            key: key,
            aad: aad,
          ),
          isEmpty,
        );

        // Wrong key fails
        await expectLater(
          () => PetalCrypto.decryptJsonMap(
            envelope: envelope,
            key: wrongKey,
            aad: aad,
          ),
          throwsA(isA<PetalCryptoException>()),
        );

        // Wrong AAD (e.g. ciphertext swapped to another doc) fails
        await expectLater(
          () => PetalCrypto.decryptJsonMap(
            envelope: envelope,
            key: key,
            aad: wrongAad,
          ),
          throwsA(isA<PetalCryptoException>()),
        );

        // Tampered keyId fails GCM authentication
        final tamperedKeyId = EncryptedEnvelope(
          encryptionVersion: envelope.encryptionVersion,
          keyId: 'ck-tampered',
          nonce: envelope.nonce,
          ciphertext: envelope.ciphertext,
        );
        await expectLater(
          () => PetalCrypto.decryptJsonMap(
            envelope: tamperedKeyId,
            key: key,
            aad: aad,
          ),
          throwsA(isA<PetalCryptoException>()),
        );

        // Tampered ciphertext body fails
        final tamperedBytes = PetalCrypto.decodeBase64Url(envelope.ciphertext);
        tamperedBytes[0] ^= 0xFF;
        final tamperedBody = EncryptedEnvelope(
          encryptionVersion: envelope.encryptionVersion,
          keyId: envelope.keyId,
          nonce: envelope.nonce,
          ciphertext: PetalCrypto.encodeBase64Url(tamperedBytes),
        );
        await expectLater(
          () => PetalCrypto.decryptJsonMap(
            envelope: tamperedBody,
            key: key,
            aad: aad,
          ),
          throwsA(isA<PetalCryptoException>()),
        );

        // Tampered MAC tag (last 16 bytes) fails
        final tamperedMacBytes = PetalCrypto.decodeBase64Url(
          envelope.ciphertext,
        );
        tamperedMacBytes[tamperedMacBytes.length - 1] ^= 0x01;
        final tamperedMac = EncryptedEnvelope(
          encryptionVersion: envelope.encryptionVersion,
          keyId: envelope.keyId,
          nonce: envelope.nonce,
          ciphertext: PetalCrypto.encodeBase64Url(tamperedMacBytes),
        );
        await expectLater(
          () => PetalCrypto.decryptJsonMap(
            envelope: tamperedMac,
            key: key,
            aad: aad,
          ),
          throwsA(isA<PetalCryptoException>()),
        );

        // Tampered nonce fails
        final tamperedNonceBytes = PetalCrypto.decodeBase64Url(envelope.nonce);
        tamperedNonceBytes[0] ^= 0x01;
        final tamperedNonce = EncryptedEnvelope(
          encryptionVersion: envelope.encryptionVersion,
          keyId: envelope.keyId,
          nonce: PetalCrypto.encodeBase64Url(tamperedNonceBytes),
          ciphertext: envelope.ciphertext,
        );
        await expectLater(
          () => PetalCrypto.decryptJsonMap(
            envelope: tamperedNonce,
            key: key,
            aad: aad,
          ),
          throwsA(isA<PetalCryptoException>()),
        );
      },
    );

    test(
      'rejects invalid keys, malformed envelopes, unsupported versions, and non-JSON payloads',
      () async {
        final validKey = await PetalCrypto.generateRandomKey();
        final shortKey = SecretKey(PetalCrypto.randomBytes(16));
        final emptyKey = SecretKey(const []);
        final aad = PetalCrypto.buildDocumentAad(
          chartId: 'c1',
          collection: 'cycles',
          docId: 'd1',
        );

        // Invalid key lengths
        for (final badKey in [shortKey, emptyKey]) {
          await expectLater(
            () => PetalCrypto.encryptJsonMap(
              plaintext: const {'a': 1},
              key: badKey,
              keyId: 'k1',
              aad: aad,
            ),
            throwsA(isA<PetalCryptoException>()),
          );
          await expectLater(
            () => PetalCrypto.wrapKey(
              keyToWrap: validKey,
              wrappingKey: badKey,
              wrappingKeyId: 'k1',
              context: 'ctx',
            ),
            throwsA(isA<PetalCryptoException>()),
          );
          await expectLater(
            () => PetalCrypto.wrapKey(
              keyToWrap: badKey,
              wrappingKey: validKey,
              wrappingKeyId: 'k1',
              context: 'ctx',
            ),
            throwsA(isA<PetalCryptoException>()),
          );
          await expectLater(
            () => PetalCrypto.deriveOpaqueLogId(
              chartKey: badKey,
              dateKey: '2026-06-01',
            ),
            throwsA(isA<PetalCryptoException>()),
          );
        }

        // Empty keyId / context / dateKey
        await expectLater(
          () => PetalCrypto.encryptJsonMap(
            plaintext: const {'a': 1},
            key: validKey,
            keyId: '   ',
            aad: aad,
          ),
          throwsArgumentError,
        );
        await expectLater(
          () => PetalCrypto.wrapKey(
            keyToWrap: validKey,
            wrappingKey: validKey,
            wrappingKeyId: 'k1',
            context: '',
          ),
          throwsArgumentError,
        );
        await expectLater(
          () =>
              PetalCrypto.deriveOpaqueLogId(chartKey: validKey, dateKey: '   '),
          throwsArgumentError,
        );

        final validEnv = await PetalCrypto.encryptJsonMap(
          plaintext: const {'ok': true},
          key: validKey,
          keyId: 'k1',
          aad: aad,
        );

        // Wrong key length on decrypt
        await expectLater(
          () => PetalCrypto.decryptJsonMap(
            envelope: validEnv,
            key: shortKey,
            aad: aad,
          ),
          throwsA(isA<PetalCryptoException>()),
        );

        // Unsupported encryptionVersion
        await expectLater(
          () => PetalCrypto.decryptJsonMap(
            envelope: EncryptedEnvelope(
              encryptionVersion: 2,
              keyId: validEnv.keyId,
              nonce: validEnv.nonce,
              ciphertext: validEnv.ciphertext,
            ),
            key: validKey,
            aad: aad,
          ),
          throwsA(isA<PetalCryptoException>()),
        );

        // Invalid Base64URL
        await expectLater(
          () => PetalCrypto.decryptJsonMap(
            envelope: const EncryptedEnvelope(
              keyId: 'k1',
              nonce: '%%%not-base64%%%',
              ciphertext: 'abc',
            ),
            key: validKey,
            aad: aad,
          ),
          throwsA(isA<PetalCryptoException>()),
        );

        // Wrong nonce length (8 bytes instead of 12)
        await expectLater(
          () => PetalCrypto.decryptJsonMap(
            envelope: EncryptedEnvelope(
              keyId: 'k1',
              nonce: PetalCrypto.encodeBase64Url(Uint8List(8)),
              ciphertext: validEnv.ciphertext,
            ),
            key: validKey,
            aad: aad,
          ),
          throwsA(isA<PetalCryptoException>()),
        );

        // Truncated ciphertext (< 16-byte MAC)
        await expectLater(
          () => PetalCrypto.decryptJsonMap(
            envelope: EncryptedEnvelope(
              keyId: 'k1',
              nonce: validEnv.nonce,
              ciphertext: PetalCrypto.encodeBase64Url(Uint8List(10)),
            ),
            key: validKey,
            aad: aad,
          ),
          throwsA(isA<PetalCryptoException>()),
        );

        // Non-UTF-8 / non-object decrypted payload (wrap raw key bytes, then attempt decryptJsonMap with matching AAD)
        final rawKeyWrap = await PetalCrypto.wrapKey(
          keyToWrap: SecretKey(Uint8List.fromList(List.filled(32, 0xFF))),
          wrappingKey: validKey,
          wrappingKeyId: 'k1',
          context: 'raw-bytes',
        );
        await expectLater(
          () => PetalCrypto.decryptJsonMap(
            envelope: rawKeyWrap,
            key: validKey,
            aad: utf8.encode('petalcount:v1:keywrap:raw-bytes'),
          ),
          throwsA(isA<PetalCryptoException>()),
        );

        // Decrypted payload is valid JSON but not a JSON object (e.g. JSON array `[1, 2]`, padded to 32 bytes)
        final jsonArrayKey = SecretKey(
          utf8.encode('[1, 2]                          '),
        );
        final arrayWrap = await PetalCrypto.wrapKey(
          keyToWrap: jsonArrayKey,
          wrappingKey: validKey,
          wrappingKeyId: 'k1',
          context: 'json-array',
        );
        await expectLater(
          () => PetalCrypto.decryptJsonMap(
            envelope: arrayWrap,
            key: validKey,
            aad: utf8.encode('petalcount:v1:keywrap:json-array'),
          ),
          throwsA(isA<PetalCryptoException>()),
        );

        // Unwrapped key with wrong length (encrypt `{}` JSON map = 2 bytes under keywrap AAD)
        final shortPayload = await PetalCrypto.encryptJsonMap(
          plaintext: const {},
          key: validKey,
          keyId: 'k1',
          aad: utf8.encode('petalcount:v1:keywrap:short-key'),
        );
        await expectLater(
          () => PetalCrypto.unwrapKey(
            wrapped: shortPayload,
            wrappingKey: validKey,
            context: 'short-key',
          ),
          throwsA(isA<PetalCryptoException>()),
        );
      },
    );

    test(
      'wrapKey and unwrapKey roundtrip and enforce context binding',
      () async {
        final umk = await PetalCrypto.generateRandomKey();
        final chartKey = await PetalCrypto.generateRandomKey();

        final wrapped = await PetalCrypto.wrapKey(
          keyToWrap: chartKey,
          wrappingKey: umk,
          wrappingKeyId: 'umk-1',
          context: 'ck:chart-1:uid-1',
        );

        final unwrapped = await PetalCrypto.unwrapKey(
          wrapped: wrapped,
          wrappingKey: umk,
          context: 'ck:chart-1:uid-1',
        );
        expect(
          await unwrapped.extractBytes(),
          equals(await chartKey.extractBytes()),
        );

        // Wrong context fails
        await expectLater(
          () => PetalCrypto.unwrapKey(
            wrapped: wrapped,
            wrappingKey: umk,
            context: 'ck:chart-2:uid-1',
          ),
          throwsA(isA<PetalCryptoException>()),
        );

        // Empty context on unwrap fails
        await expectLater(
          () => PetalCrypto.unwrapKey(
            wrapped: wrapped,
            wrappingKey: umk,
            context: '',
          ),
          throwsArgumentError,
        );
      },
    );

    test(
      'deriveOpaqueLogId is deterministic per key+date, opaque, and changes on key rotation',
      () async {
        final key1 = await PetalCrypto.generateRandomKey();
        final key2 = await PetalCrypto.generateRandomKey();

        final id1a = await PetalCrypto.deriveOpaqueLogId(
          chartKey: key1,
          dateKey: '2026-06-15',
        );
        final id1b = await PetalCrypto.deriveOpaqueLogId(
          chartKey: key1,
          dateKey: '2026-06-15',
        );
        final idOtherDate = await PetalCrypto.deriveOpaqueLogId(
          chartKey: key1,
          dateKey: '2026-06-16',
        );
        final idRotatedKey = await PetalCrypto.deriveOpaqueLogId(
          chartKey: key2,
          dateKey: '2026-06-15',
        );

        expect(id1a, equals(id1b));
        expect(id1a, isNot(contains('2026')));
        expect(id1a, hasLength(22));
        expect(id1a, isNot(equals(idOtherDate)));
        expect(id1a, isNot(equals(idRotatedKey)));
      },
    );

    test(
      'deriveWrappingKeyFromPrf produces deterministic user-bound 32-byte keys and validates inputs',
      () async {
        final prfSecret = PetalCrypto.randomBytes(32);
        final k1a = await PetalCrypto.deriveWrappingKeyFromPrf(
          prfSecret: prfSecret,
          userId: 'uid-a',
        );
        final k1b = await PetalCrypto.deriveWrappingKeyFromPrf(
          prfSecret: prfSecret,
          userId: 'uid-a',
        );
        final kOtherUser = await PetalCrypto.deriveWrappingKeyFromPrf(
          prfSecret: prfSecret,
          userId: 'uid-b',
        );

        expect(await k1a.extractBytes(), hasLength(32));
        expect(await k1a.extractBytes(), equals(await k1b.extractBytes()));
        expect(
          await k1a.extractBytes(),
          isNot(equals(await kOtherUser.extractBytes())),
        );

        await expectLater(
          () => PetalCrypto.deriveWrappingKeyFromPrf(
            prfSecret: PetalCrypto.randomBytes(15),
            userId: 'uid-a',
          ),
          throwsA(isA<PetalCryptoException>()),
        );
        await expectLater(
          () => PetalCrypto.deriveWrappingKeyFromPrf(
            prfSecret: prfSecret,
            userId: '   ',
          ),
          throwsArgumentError,
        );
      },
    );
  });

  group('RecoveryKeyCodec', () {
    test(
      'encodes grouped Base32 string, roundtrips case/whitespace/smart-dash-insensitively, and rejects typos',
      () async {
        final key = await PetalCrypto.generateRandomKey();
        final encoded = await RecoveryKeyCodec.encode(key);

        // 14 groups of 4 chars separated by 13 hyphens = 69 chars
        expect(encoded.split('-'), hasLength(14));
        for (final group in encoded.split('-')) {
          expect(group, hasLength(4));
        }
        expect(await RecoveryKeyCodec.isValid(encoded), isTrue);

        // Lowercase with spaces, NBSP, en-dash, em-dash, and newlines decodes identically
        final messy =
            '  ${encoded.toLowerCase().replaceFirst('-', '\u2013').replaceFirst('-', '\u2014').replaceAll('-', '\u00A0')}\n';
        final decoded = await RecoveryKeyCodec.decode(messy);
        expect(await decoded.extractBytes(), equals(await key.extractBytes()));

        // Single-character typo in checksum portion fails checksum
        final lastChar = encoded[encoded.length - 1];
        final replacement = lastChar == 'A' ? 'B' : 'A';
        final checksumTypo =
            encoded.substring(0, encoded.length - 1) + replacement;
        expect(await RecoveryKeyCodec.isValid(checksumTypo), isFalse);
        await expectLater(
          () => RecoveryKeyCodec.decode(checksumTypo),
          throwsFormatException,
        );

        // Single-character typo in key portion (index 0) fails checksum
        final firstChar = encoded[0];
        final firstReplacement = firstChar == 'A' ? 'B' : 'A';
        final keyTypo = firstReplacement + encoded.substring(1);
        expect(await RecoveryKeyCodec.isValid(keyTypo), isFalse);
        await expectLater(
          () => RecoveryKeyCodec.decode(keyTypo),
          throwsFormatException,
        );

        // All 4 excluded characters ('0', '1', 'I', 'O'), 'ß', and emoji rejected
        for (final bad in ['0', '1', 'I', 'O', 'ß', '🌸']) {
          final illegal = '$bad${encoded.substring(1)}';
          await expectLater(
            () => RecoveryKeyCodec.decode(illegal),
            throwsFormatException,
          );
        }

        // Empty, short, and long inputs rejected
        await expectLater(
          () => RecoveryKeyCodec.decode(''),
          throwsFormatException,
        );
        await expectLater(
          () => RecoveryKeyCodec.decode('AAAA-BBBB'),
          throwsFormatException,
        );
        await expectLater(
          () => RecoveryKeyCodec.decode('$encoded-AAAA'),
          throwsFormatException,
        );

        // Wrong key length in encode throws ArgumentError
        await expectLater(
          () => RecoveryKeyCodec.encode(SecretKey(Uint8List(16))),
          throwsArgumentError,
        );
      },
    );

    test(
      'deterministically bit-packs fixed edge-case key vectors (0x00, 0xFF, 0..31)',
      () async {
        final vectors = [
          Uint8List(32),
          Uint8List.fromList(List.filled(32, 0xFF)),
          Uint8List.fromList(List.generate(32, (i) => i)),
        ];
        for (final vector in vectors) {
          final encoded = await RecoveryKeyCodec.encode(SecretKey(vector));
          final decoded = await RecoveryKeyCodec.decode(encoded);
          expect(await decoded.extractBytes(), equals(vector));
        }
      },
    );
  });

  group('PairingPayloadCodec', () {
    test(
      'encodes/decodes raw tokens, bare fragments, multi-param fragments, and #pair= URLs while enforcing immutability',
      () async {
        final key = await PetalCrypto.generateRandomKey();
        final keyBytes = await key.extractBytes();
        final payload = PairingPayload(
          chartId: 'chart_abc',
          keyId: 'key_xyz',
          chartKeyBytes: keyBytes,
        );
        expect(
          payload.toString(),
          isNot(contains(PetalCrypto.encodeBase64Url(keyBytes))),
        );

        // Defensive copy immutability: mutating returned list does not mutate payload
        final leakedCopy = payload.chartKeyBytes;
        leakedCopy[0] ^= 0xFF;
        expect(payload.chartKeyBytes, equals(keyBytes));
        expect(await payload.toSecretKey().extractBytes(), equals(keyBytes));

        // Value equality & hashCode
        final identicalPayload = PairingPayload(
          chartId: 'chart_abc',
          keyId: 'key_xyz',
          chartKeyBytes: keyBytes,
        );
        expect(payload, equals(identicalPayload));
        expect(payload.hashCode, equals(identicalPayload.hashCode));

        final token = PairingPayloadCodec.encode(payload);
        expect(token, startsWith('petalpair1:'));

        final decodedFromToken = PairingPayloadCodec.decode(token);
        expect(decodedFromToken, equals(payload));

        // Bare fragment (`pair=...` and `#pair=...`) and multi-param fragments
        expect(PairingPayloadCodec.decode('pair=$token'), equals(payload));
        expect(PairingPayloadCodec.decode('#pair=$token'), equals(payload));
        expect(
          PairingPayloadCodec.decode(
            'https://petal-count-dev.web.app/#a=1&pair=${Uri.encodeComponent(token)}&b=2',
          ),
          equals(payload),
        );

        final url = PairingPayloadCodec.toFragmentUrl(
          baseUri: Uri.parse('https://petal-count-dev.web.app/'),
          payload: payload,
        );
        expect(url.query, isEmpty);
        expect(url.fragment, startsWith('pair='));

        final decodedFromUrlString = PairingPayloadCodec.decode(url.toString());
        expect(decodedFromUrlString, equals(payload));

        final decodedFromUri = PairingPayloadCodec.tryDecodeFromUri(url);
        expect(decodedFromUri, equals(payload));

        expect(
          PairingPayloadCodec.tryDecodeFromUri(
            Uri.parse('https://petal-count-dev.web.app/chart'),
          ),
          isNull,
        );
      },
    );

    test(
      'rejects query-parameter URLs, malformed percent-encoding, and invalid payloads',
      () async {
        final key = await PetalCrypto.generateRandomKey();
        final payload = PairingPayload(
          chartId: 'chart_abc',
          keyId: 'key_xyz',
          chartKeyBytes: await key.extractBytes(),
        );
        final token = PairingPayloadCodec.encode(payload);

        // Query-parameter URLs MUST be rejected (secret-leak prevention)
        expect(
          () => PairingPayloadCodec.decode(
            'https://petal-count-dev.web.app/?pair=${Uri.encodeComponent(token)}',
          ),
          throwsFormatException,
        );
        expect(
          () => PairingPayloadCodec.decode(
            'https://petal-count-dev.web.app/?foo=1&pair=${Uri.encodeComponent(token)}',
          ),
          throwsFormatException,
        );
        expect(
          () => PairingPayloadCodec.decode('?pair=$token'),
          throwsFormatException,
        );

        // Malformed percent-encoding throws FormatException (never ArgumentError)
        expect(
          () => PairingPayloadCodec.decode(
            'https://petal-count-dev.web.app/#pair=%ZZ',
          ),
          throwsFormatException,
        );
        expect(
          () => PairingPayloadCodec.decode('#pair=%E0%A4%A'),
          throwsFormatException,
        );
        expect(
          () => PairingPayloadCodec.tryDecodeFromUri(
            Uri.parse('https://petal-count-dev.web.app/#pair=%ZZ'),
          ),
          throwsFormatException,
        );
        expect(
          () => PairingPayloadCodec.tryDecodeFromUri(
            Uri.parse('https://petal-count-dev.web.app/#pair=not-a-token'),
          ),
          throwsFormatException,
        );

        // Constructor validation
        expect(
          () => PairingPayload(
            version: 2,
            chartId: 'c1',
            keyId: 'k1',
            chartKeyBytes: Uint8List(32),
          ),
          throwsArgumentError,
        );
        expect(
          () => PairingPayload(
            chartId: ' ',
            keyId: 'k1',
            chartKeyBytes: Uint8List(32),
          ),
          throwsArgumentError,
        );
        expect(
          () => PairingPayload(
            chartId: 'c1',
            keyId: '',
            chartKeyBytes: Uint8List(32),
          ),
          throwsArgumentError,
        );
        expect(
          () => PairingPayload(
            chartId: 'c1',
            keyId: 'k1',
            chartKeyBytes: Uint8List(16),
          ),
          throwsArgumentError,
        );

        // Invalid decoded JSON payloads (wrong version, missing fields, bad key length)
        String makeRawToken(Map<String, dynamic> map) {
          return 'petalpair1:${PetalCrypto.encodeBase64Url(utf8.encode(jsonEncode(map)))}';
        }

        expect(
          () => PairingPayloadCodec.decode(
            makeRawToken({
              'v': 2,
              'c': 'c1',
              'id': 'k1',
              'k': PetalCrypto.encodeBase64Url(Uint8List(32)),
            }),
          ),
          throwsFormatException,
        );
        expect(
          () => PairingPayloadCodec.decode(
            makeRawToken({
              'v': 1,
              'c': '',
              'id': 'k1',
              'k': PetalCrypto.encodeBase64Url(Uint8List(32)),
            }),
          ),
          throwsFormatException,
        );
        for (final badSegment in [
          'chart/evil',
          'chart:evil',
          '..',
          '.',
          'chart evil',
        ]) {
          expect(
            () => PairingPayloadCodec.decode(
              makeRawToken({
                'v': 1,
                'c': badSegment,
                'id': 'k1',
                'k': PetalCrypto.encodeBase64Url(Uint8List(32)),
              }),
            ),
            throwsFormatException,
          );
          expect(
            () => PairingPayloadCodec.decode(
              makeRawToken({
                'v': 1,
                'c': 'c1',
                'id': badSegment,
                'k': PetalCrypto.encodeBase64Url(Uint8List(32)),
              }),
            ),
            throwsFormatException,
          );
          expect(
            () => PairingPayload(
              chartId: badSegment,
              keyId: 'k1',
              chartKeyBytes: Uint8List(32),
            ),
            throwsArgumentError,
          );
        }
        expect(
          () => PairingPayloadCodec.decode(
            makeRawToken({
              'v': 1,
              'c': 'c1',
              'id': 'k1',
              'k': PetalCrypto.encodeBase64Url(Uint8List(16)),
            }),
          ),
          throwsFormatException,
        );
        expect(
          () => PairingPayloadCodec.decode('not-a-valid-token'),
          throwsFormatException,
        );
      },
    );
  });

  group('BackupArchiveCodec', () {
    const fastTestParams = BackupKdfParams(
      memoryKiB: 1024,
      iterations: 1,
      parallelism: 1,
    );

    test(
      'encrypts and restores full chart data (including DailyEntries & Observations) and rejects wrong passphrase or tampering',
      () async {
        final observation = Observation(
          id: 'obs-1',
          timestamp: DateTime.utc(2026, 6, 14, 18, 30),
          sensation: Sensation.wet,
          stretch: Stretch.stretchy,
          colors: const [MucusColor.clear],
          consistencies: const [Consistency.lubricative],
          bleeding: Bleeding.none,
          frequency: Frequency.thrice,
          comment: 'Peak day note',
          userId: 'user-1',
        );
        final dailyEntry = CreightonLogic.resolveDailyEntry(
          date: DateTime(2026, 6, 14),
          observations: [observation],
        );
        final cycle = Cycle(
          id: 'cycle-uuid-1',
          startDate: DateTime(2026, 6, 1),
          endDate: DateTime(2026, 6, 28),
          manualPeakDate: DateTime(2026, 6, 14),
          bipCodes: const ['6C'],
          dailyEntries: {'2026-06-14': dailyEntry},
        );
        const supplement = SupplementItem(
          id: 'supp-uuid-1',
          name: 'Prenatal',
          quantity: '1 cap',
          morningDose: 1,
        );
        final log = DailySupplementLog(
          date: DateTime(2026, 6, 1),
          takenDoses: const {
            'supp-uuid-1': [SupplementTimeOfDay.morning],
          },
        );

        final archive = BackupArchiveData(
          exportedAt: DateTime.utc(2026, 6, 15, 12, 0),
          cycles: [cycle],
          supplements: const [supplement],
          supplementLogs: {'2026-06-01': log},
          notificationPreferences: const NotificationPreferences(
            fertilePatternAlerts: true,
            dailyLoggingReminder: false,
          ),
        );

        final bytes = await BackupArchiveCodec.encode(
          data: archive,
          passphrase: 'correct horse battery staple',
          kdfParams: fastTestParams,
        );

        // Plaintext data is not visible in archive bytes
        final rawText = utf8.decode(bytes);
        expect(rawText, contains('PETALCOUNT_BACKUP'));
        expect(rawText, isNot(contains('Prenatal')));
        expect(rawText, isNot(contains('Peak day note')));
        expect(rawText, isNot(contains('2026-06-14')));

        // Correct passphrase restores full archive including observations & endDate
        final restored = await BackupArchiveCodec.decode(
          bytes: bytes,
          passphrase: 'correct horse battery staple',
        );
        expect(restored.cycles, hasLength(1));
        final restoredCycle = restored.cycles.first;
        expect(restoredCycle.id, 'cycle-uuid-1');
        expect(restoredCycle.endDate, DateTime(2026, 6, 28));
        expect(restoredCycle.manualPeakDate, DateTime(2026, 6, 14));
        expect(restoredCycle.dailyEntries, contains('2026-06-14'));
        final restoredObs =
            restoredCycle.dailyEntries['2026-06-14']!.observations.single;
        expect(restoredObs.sensation, Sensation.wet);
        expect(restoredObs.stretch, Stretch.stretchy);
        expect(restoredObs.consistencies, [Consistency.lubricative]);
        expect(restoredObs.comment, 'Peak day note');
        expect(restored.supplements.single.name, 'Prenatal');
        expect(
          restored.supplementLogs['2026-06-01']?.isTaken(
            'supp-uuid-1',
            SupplementTimeOfDay.morning,
          ),
          isTrue,
        );
        expect(restored.notificationPreferences?.dailyLoggingReminder, isFalse);

        // Empty backup archive with notificationPreferences: null roundtrips
        final emptyBytes = await BackupArchiveCodec.encode(
          data: BackupArchiveData(
            exportedAt: DateTime.utc(2026, 6, 15),
            cycles: const [],
            supplements: const [],
            supplementLogs: const {},
          ),
          passphrase: 'passphrase-123',
          kdfParams: fastTestParams,
        );
        final restoredEmpty = await BackupArchiveCodec.decode(
          bytes: emptyBytes,
          passphrase: 'passphrase-123',
        );
        expect(restoredEmpty.cycles, isEmpty);
        expect(restoredEmpty.notificationPreferences, isNull);

        // Wrong or empty passphrase throws BackupDecryptionException
        await expectLater(
          () => BackupArchiveCodec.decode(
            bytes: bytes,
            passphrase: 'wrong passphrase',
          ),
          throwsA(isA<BackupDecryptionException>()),
        );
        await expectLater(
          () => BackupArchiveCodec.decode(bytes: bytes, passphrase: ''),
          throwsA(isA<BackupDecryptionException>()),
        );

        // Tampering with KDF header, salt, nonce, or ciphertext fails decryption
        for (final mutation in [
          (Map<String, dynamic> m) => m['iterations'] = 2,
          (Map<String, dynamic> m) {
            final s = PetalCrypto.decodeBase64Url(m['salt'] as String);
            s[0] ^= 0xFF;
            m['salt'] = PetalCrypto.encodeBase64Url(s);
          },
          (Map<String, dynamic> m) {
            final n = PetalCrypto.decodeBase64Url(m['nonce'] as String);
            n[0] ^= 0xFF;
            m['nonce'] = PetalCrypto.encodeBase64Url(n);
          },
          (Map<String, dynamic> m) {
            final c = PetalCrypto.decodeBase64Url(m['ciphertext'] as String);
            c[0] ^= 0xFF;
            m['ciphertext'] = PetalCrypto.encodeBase64Url(c);
          },
        ]) {
          final map = jsonDecode(rawText) as Map<String, dynamic>;
          mutation(map);
          await expectLater(
            () => BackupArchiveCodec.decode(
              bytes: Uint8List.fromList(utf8.encode(jsonEncode(map))),
              passphrase: 'correct horse battery staple',
            ),
            throwsA(isA<BackupDecryptionException>()),
          );
        }
      },
    );

    test(
      'enforces Argon2id RFC 9106 invariants, DoS caps, schemaVersion, and custom timestamp serialization',
      () async {
        final emptyArchive = BackupArchiveData(
          exportedAt: DateTime.utc(2026, 6, 15),
          cycles: const [],
          supplements: const [],
          supplementLogs: const {},
        );

        // Reject empty/whitespace passphrase in encode
        await expectLater(
          () => BackupArchiveCodec.encode(
            data: emptyArchive,
            passphrase: '   ',
            kdfParams: fastTestParams,
          ),
          throwsArgumentError,
        );

        // Reject invalid/unsafe KDF params in encode
        for (final badParams in const [
          BackupKdfParams(memoryKiB: 4, iterations: 1, parallelism: 1),
          BackupKdfParams(memoryKiB: 8, iterations: 1, parallelism: 2),
          BackupKdfParams(memoryKiB: 64, iterations: 1, parallelism: 1),
          BackupKdfParams(memoryKiB: 64 * 1024, iterations: 5, parallelism: 1),
          BackupKdfParams(memoryKiB: 256 * 1024, iterations: 1, parallelism: 1),
          BackupKdfParams(memoryKiB: 1024, iterations: 21, parallelism: 1),
          BackupKdfParams(memoryKiB: 1024, iterations: 1, parallelism: 9),
        ]) {
          await expectLater(
            () => BackupArchiveCodec.encode(
              data: emptyArchive,
              passphrase: 'valid-passphrase',
              kdfParams: badParams,
            ),
            throwsArgumentError,
          );
        }

        // Valid baseline envelope for header mutation tests
        final baseBytes = await BackupArchiveCodec.encode(
          data: emptyArchive,
          passphrase: 'valid-passphrase',
          kdfParams: fastTestParams,
        );
        final baseText = utf8.decode(baseBytes);

        // RFC 9106 memory < 8 * parallelism & DoS bounds throw FormatException (never AssertionError/ArgumentError)
        for (final badHeader in [
          {'memoryKiB': 4, 'parallelism': 1, 'iterations': 1},
          {'memoryKiB': 8, 'parallelism': 2, 'iterations': 1},
          {'memoryKiB': 129 * 1024, 'parallelism': 1, 'iterations': 1},
          {'memoryKiB': 64 * 1024, 'parallelism': 1, 'iterations': 5},
          {'memoryKiB': 1024, 'parallelism': 1, 'iterations': 21},
          {'memoryKiB': 1024, 'parallelism': 9, 'iterations': 1},
          {'formatVersion': 2},
          {'kdf': 'scrypt'},
          {'ciphertext': PetalCrypto.encodeBase64Url(Uint8List(8))},
        ]) {
          final mutated = Map<String, dynamic>.from(
            jsonDecode(baseText) as Map<String, dynamic>,
          )..addAll(badHeader);
          await expectLater(
            () => BackupArchiveCodec.decode(
              bytes: Uint8List.fromList(utf8.encode(jsonEncode(mutated))),
              passphrase: 'valid-passphrase',
            ),
            throwsFormatException,
          );
        }

        // Non-backup JSON throws FormatException
        await expectLater(
          () => BackupArchiveCodec.decode(
            bytes: Uint8List.fromList(utf8.encode('{"hello":"world"}')),
            passphrase: 'any',
          ),
          throwsFormatException,
        );

        // BackupArchiveData.fromMap rejects unsupported schemaVersion and missing exportedAt
        expect(
          () => BackupArchiveData.fromMap({
            'schemaVersion': 2,
            'exportedAt': '2026-06-15T00:00:00Z',
          }),
          throwsFormatException,
        );
        expect(
          () => BackupArchiveData.fromMap({
            'schemaVersion': '1',
            'exportedAt': '2026-06-15T00:00:00Z',
          }),
          throwsFormatException,
        );
        expect(
          () => BackupArchiveData.fromMap({'schemaVersion': 1}),
          throwsFormatException,
        );

        // Safe serialization even if Observation.timestampSerializer returns a Timestamp-like object
        final previousSerializer = Observation.timestampSerializer;
        try {
          Observation.timestampSerializer = (dt) => _FakeTimestamp(dt);
          final obsCycle = Cycle(
            id: 'c-ts',
            startDate: DateTime(2026, 6, 1),
            dailyEntries: {
              '2026-06-02': CreightonLogic.resolveDailyEntry(
                date: DateTime(2026, 6, 2),
                observations: [
                  Observation(
                    id: 'o1',
                    timestamp: DateTime.utc(2026, 6, 2, 9, 0),
                    sensation: Sensation.dry,
                    stretch: Stretch.none,
                    colors: const [],
                    consistencies: const [],
                    bleeding: Bleeding.none,
                    userId: 'u1',
                  ),
                ],
              ),
            },
          );
          final encoded = await BackupArchiveCodec.encode(
            data: BackupArchiveData(
              exportedAt: DateTime.utc(2026, 6, 15),
              cycles: [obsCycle],
              supplements: const [],
              supplementLogs: const {},
            ),
            passphrase: 'ts-passphrase',
            kdfParams: fastTestParams,
          );
          final decoded = await BackupArchiveCodec.decode(
            bytes: encoded,
            passphrase: 'ts-passphrase',
          );
          expect(
            decoded
                .cycles
                .single
                .dailyEntries['2026-06-02']!
                .observations
                .single
                .timestamp
                .toUtc(),
            DateTime.utc(2026, 6, 2, 9, 0),
          );
        } finally {
          Observation.timestampSerializer = previousSerializer;
        }
      },
    );
  });
}

class _FakeTimestamp {
  final DateTime _dateTime;

  _FakeTimestamp(this._dateTime);

  DateTime toDate() => _dateTime;
}
