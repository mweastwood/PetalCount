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
    });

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
    });

    test(
      'encryptJsonMap and decryptJsonMap roundtrip and enforce AAD + key binding',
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
          'comments': 'Sensitive observation note',
        };

        final envelope = await PetalCrypto.encryptJsonMap(
          plaintext: plaintext,
          key: key,
          keyId: 'ck-1',
          aad: aad,
        );

        // Ciphertext does not leak plaintext strings
        expect(envelope.ciphertext, isNot(contains('Sensitive')));
        expect(envelope.ciphertext, isNot(contains('2026-06-01')));

        // Valid decryption succeeds
        final decrypted = await PetalCrypto.decryptJsonMap(
          envelope: envelope,
          key: key,
          aad: aad,
        );
        expect(decrypted, equals(plaintext));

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

        // Tampered ciphertext fails
        final tamperedBytes = PetalCrypto.decodeBase64Url(envelope.ciphertext);
        tamperedBytes[0] ^= 0xFF;
        final tampered = EncryptedEnvelope(
          encryptionVersion: envelope.encryptionVersion,
          keyId: envelope.keyId,
          nonce: envelope.nonce,
          ciphertext: PetalCrypto.encodeBase64Url(tamperedBytes),
        );
        await expectLater(
          () => PetalCrypto.decryptJsonMap(
            envelope: tampered,
            key: key,
            aad: aad,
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
      'deriveWrappingKeyFromPrf produces deterministic user-bound 32-byte keys',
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
      },
    );
  });

  group('RecoveryKeyCodec', () {
    test(
      'encodes grouped Base32 string, roundtrips case/whitespace-insensitively, and rejects typos',
      () async {
        final key = await PetalCrypto.generateRandomKey();
        final encoded = await RecoveryKeyCodec.encode(key);

        // 14 groups of 4 chars separated by 13 hyphens = 69 chars
        expect(encoded.split('-'), hasLength(14));
        for (final group in encoded.split('-')) {
          expect(group, hasLength(4));
        }
        expect(await RecoveryKeyCodec.isValid(encoded), isTrue);

        // Lowercase with spaces and newlines decodes identically
        final messy = '  ${encoded.toLowerCase().replaceAll('-', ' ')}\n';
        final decoded = await RecoveryKeyCodec.decode(messy);
        expect(await decoded.extractBytes(), equals(await key.extractBytes()));

        // Single-character typo fails checksum
        final lastChar = encoded[encoded.length - 1];
        final replacement = lastChar == 'A' ? 'B' : 'A';
        final typo = encoded.substring(0, encoded.length - 1) + replacement;
        expect(await RecoveryKeyCodec.isValid(typo), isFalse);
        await expectLater(
          () => RecoveryKeyCodec.decode(typo),
          throwsFormatException,
        );

        // Ambiguous/illegal character ('0', '1', 'I', 'O') rejected
        final illegal = '0${encoded.substring(1)}';
        await expectLater(
          () => RecoveryKeyCodec.decode(illegal),
          throwsFormatException,
        );
      },
    );
  });

  group('PairingPayloadCodec', () {
    test(
      'encodes/decodes raw tokens and #pair= fragment URLs without leaking secrets in toString',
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

        final token = PairingPayloadCodec.encode(payload);
        expect(token, startsWith('petalpair1:'));

        final decodedFromToken = PairingPayloadCodec.decode(token);
        expect(decodedFromToken.chartId, 'chart_abc');
        expect(decodedFromToken.keyId, 'key_xyz');
        expect(decodedFromToken.chartKeyBytes, equals(keyBytes));

        final url = PairingPayloadCodec.toFragmentUrl(
          baseUri: Uri.parse('https://petal-count-dev.web.app/'),
          payload: payload,
        );
        expect(url.query, isEmpty);
        expect(url.fragment, startsWith('pair='));

        final decodedFromUrlString = PairingPayloadCodec.decode(url.toString());
        expect(decodedFromUrlString.chartKeyBytes, equals(keyBytes));

        final decodedFromUri = PairingPayloadCodec.tryDecodeFromUri(url);
        expect(decodedFromUri, isNotNull);
        expect(decodedFromUri!.chartId, 'chart_abc');

        expect(
          PairingPayloadCodec.tryDecodeFromUri(
            Uri.parse('https://petal-count-dev.web.app/chart'),
          ),
          isNull,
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
      'encrypts and restores full chart data with Argon2id + AES-256-GCM and rejects wrong passphrase or tampering',
      () async {
        final cycle = Cycle(
          id: 'cycle-uuid-1',
          startDate: DateTime(2026, 6, 1),
          manualPeakDate: DateTime(2026, 6, 14),
          bipCodes: const ['6C'],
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
        expect(rawText, isNot(contains('2026-06-14')));

        // Correct passphrase restores full archive
        final restored = await BackupArchiveCodec.decode(
          bytes: bytes,
          passphrase: 'correct horse battery staple',
        );
        expect(restored.cycles, hasLength(1));
        expect(restored.cycles.first.id, 'cycle-uuid-1');
        expect(restored.cycles.first.manualPeakDate, DateTime(2026, 6, 14));
        expect(restored.supplements.single.name, 'Prenatal');
        expect(
          restored.supplementLogs['2026-06-01']?.isTaken(
            'supp-uuid-1',
            SupplementTimeOfDay.morning,
          ),
          isTrue,
        );
        expect(restored.notificationPreferences?.dailyLoggingReminder, isFalse);

        // Wrong passphrase throws BackupDecryptionException
        await expectLater(
          () => BackupArchiveCodec.decode(
            bytes: bytes,
            passphrase: 'wrong passphrase',
          ),
          throwsA(isA<BackupDecryptionException>()),
        );

        // Tampering with KDF header fails AAD check
        final map = jsonDecode(rawText) as Map<String, dynamic>;
        map['iterations'] = 2;
        await expectLater(
          () => BackupArchiveCodec.decode(
            bytes: Uint8List.fromList(utf8.encode(jsonEncode(map))),
            passphrase: 'correct horse battery staple',
          ),
          throwsA(isA<BackupDecryptionException>()),
        );

        // Non-backup file throws FormatException
        await expectLater(
          () => BackupArchiveCodec.decode(
            bytes: Uint8List.fromList(utf8.encode('{"hello":"world"}')),
            passphrase: 'any',
          ),
          throwsFormatException,
        );
      },
    );
  });
}
