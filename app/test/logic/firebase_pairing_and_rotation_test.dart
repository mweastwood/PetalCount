import 'dart:typed_data';

import 'package:core/core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:petal_count/logic/services/database/firebase_database_service.dart';
import 'package:petal_count/logic/services/security/key_manager_service.dart';
import 'package:petal_count/logic/services/security/key_store_service.dart';
import 'package:petal_count/logic/services/security/passkey_prf_service.dart';

import '../helpers/fake_firebase.dart';

class _FakeGoogleSignIn extends Fake implements GoogleSignIn {
  @override
  Future<void> signOut() async {}
}

class _TestUserContext {
  final FakeUser user;
  final FakeFirebaseAuth auth;
  final InMemoryKeyStoreService keyStore;
  final KeyManagerService keyManager;
  final FirebaseDatabaseService dbService;

  _TestUserContext({
    required this.user,
    required this.auth,
    required this.keyStore,
    required this.keyManager,
    required this.dbService,
  });

  void dispose() {
    dbService.dispose();
    keyManager.dispose();
    keyStore.dispose();
  }
}

Future<_TestUserContext> _createUserContext({
  required FakeFirebaseFirestore fakeDb,
  required String uid,
  required String email,
}) async {
  final user = FakeUser(uid: uid, email: email);
  final auth = FakeFirebaseAuth(currentUser: user);
  final keyStore = InMemoryKeyStoreService();
  final keyManager = KeyManagerService(
    keyStore: keyStore,
    passkeyPrf: const UnsupportedPasskeyPrfService(),
    remoteStore: InMemoryUserKeyRemoteStore(),
  );
  final draft = await keyManager.createSetupDraft(uid);
  await keyManager.completeSetup(draft: draft);
  final dbService = FirebaseDatabaseService(
    auth: auth,
    db: fakeDb,
    googleSignIn: _FakeGoogleSignIn(),
    keyManager: keyManager,
    keyStore: keyStore,
  );
  return _TestUserContext(
    user: user,
    auth: auth,
    keyStore: keyStore,
    keyManager: keyManager,
    dbService: dbService,
  );
}

void main() {
  late FakeFirebaseFirestore fakeDb;
  late _TestUserContext alice;
  late _TestUserContext bob;

  setUp(() async {
    fakeDb = FakeFirebaseFirestore();
    alice = await _createUserContext(
      fakeDb: fakeDb,
      uid: 'user_alice',
      email: 'alice@example.com',
    );
    bob = await _createUserContext(
      fakeDb: fakeDb,
      uid: 'user_bob',
      email: 'bob@example.com',
    );
  });

  tearDown(() {
    alice.dispose();
    bob.dispose();
  });

  group('Out-of-Band Spouse Pairing & Recovery', () {
    test(
      'full end-to-end pairing via QR/code/#pair= transfers ChartKey, updates metadata, and enables bidirectional E2EE sync',
      () async {
        // 1. Alice creates an E2EE chart and logs cycle, supplement, and supplement log.
        await alice.dbService.createChart();
        final chartId = alice.dbService.currentChartId!;

        await alice.dbService.saveObservation(
          date: DateTime(2026, 9, 1, 9, 0),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: const [],
          consistencies: const [],
          bleeding: Bleeding.heavy,
          bleedingColor: Bleeding.red.code,
          painLevel: 1,
          painTypes: const ['cramps'],
          comment: 'Alice private note',
        );
        const suppId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
        await alice.dbService.saveSupplement(
          const SupplementItem(
            id: suppId,
            name: 'Prenatal',
            quantity: '1 cap',
            morningDose: 1,
          ),
        );
        await alice.dbService.logSupplementDose(
          date: DateTime(2026, 9, 1),
          supplementId: suppId,
          timeOfDay: SupplementTimeOfDay.morning,
          taken: true,
        );

        // 2. Alice invites Bob; Bob accepts invitation (needsPairing == true).
        await alice.dbService.invitePartner('bob@example.com');
        await bob.dbService.acceptInvitation('bob@example.com');

        var bobCharts = await bob.dbService.streamAvailableCharts().first;
        expect(bobCharts.single['needsPairing'], isTrue);
        expect(fakeDb.store['charts/$chartId']!.containsKey('emails'), isFalse);

        // 3. Alice generates PairingPayload, encodes as #pair= URL fragment, Bob decodes and pairs.
        final payload = await alice.dbService.createChartPairingPayload(
          chartId,
        );
        final link = PairingPayloadCodec.toFragmentUrl(
          baseUri: Uri.https('petal-count-dev.web.app', '/'),
          payload: payload,
        );
        final decodedPayload = PairingPayloadCodec.tryDecodeFromUri(link)!;

        await bob.dbService.acceptChartPairingPayload(decodedPayload);

        // 4. Bob sees decrypted chart metadata with Alice's label and reads all E2EE collections.
        bobCharts = await bob.dbService.streamAvailableCharts().first;
        expect(bobCharts.single['needsPairing'], isFalse);
        expect(
          bobCharts.single['collaboratorLabels'],
          equals({
            'user_alice': 'alice@example.com',
            'user_bob': 'bob@example.com',
          }),
        );

        final bobCycles = await bob.dbService.streamCycles().first;
        expect(bobCycles.length, equals(1));
        expect(
          bobCycles
              .first
              .dailyEntries['2026-09-01']!
              .observations
              .first
              .comment,
          equals('Alice private note'),
        );

        final bobSupps = await bob.dbService.streamSupplements().first;
        expect(bobSupps.length, equals(1));
        expect(bobSupps.first.name, equals('Prenatal'));

        final bobLogs = await bob.dbService.streamDailySupplementLogs().first;
        expect(
          bobLogs['2026-09-01']!.isTaken(suppId, SupplementTimeOfDay.morning),
          isTrue,
        );

        // 5. Bob logs an observation; Alice decrypts it seamlessly.
        await bob.dbService.saveObservation(
          date: DateTime(2026, 9, 2, 18, 30),
          sensation: Sensation.damp,
          stretch: Stretch.none,
          colors: const [],
          consistencies: const [],
          bleeding: Bleeding.none,
          bleedingColor: '',
          painLevel: 0,
          painTypes: const [],
          comment: 'Bob logged note',
        );

        final aliceCycles = await alice.dbService.streamCycles().first;
        expect(
          aliceCycles
              .first
              .dailyEntries['2026-09-02']!
              .observations
              .first
              .comment,
          equals('Bob logged note'),
        );
      },
    );

    test(
      'acceptChartPairingPayload fails closed for non-member, wrong key, stale keyId, or locked UMK',
      () async {
        await alice.dbService.createChart();
        final chartId = alice.dbService.currentChartId!;
        final validPayload = await alice.dbService.createChartPairingPayload(
          chartId,
        );

        // 1. Non-member Bob rejected before accepting invitation.
        await expectLater(
          () => bob.dbService.acceptChartPairingPayload(validPayload),
          throwsA(isA<ChartEncryptionException>()),
        );

        // Bob joins userIds via invite.
        await alice.dbService.invitePartner('bob@example.com');
        await bob.dbService.acceptInvitation('bob@example.com');

        // 2. Wrong key bytes fail cryptographic verification against metadataCiphertext.
        final wrongKeyPayload = PairingPayload(
          chartId: chartId,
          keyId: validPayload.keyId,
          chartKeyBytes: Uint8List.fromList(List.filled(32, 0x42)),
        );
        await expectLater(
          () => bob.dbService.acceptChartPairingPayload(wrongKeyPayload),
          throwsA(isA<ChartEncryptionException>()),
        );

        // 3. Stale keyId rejected.
        final stalePayload = PairingPayload(
          chartId: chartId,
          keyId: PetalCrypto.generateOpaqueDocId(),
          chartKeyBytes: validPayload.chartKeyBytes,
        );
        await expectLater(
          () => bob.dbService.acceptChartPairingPayload(stalePayload),
          throwsA(isA<ChartEncryptionException>()),
        );

        // 4. Locked UMK rejected.
        bob.keyManager.lock();
        await expectLater(
          () => bob.dbService.acceptChartPairingPayload(validPayload),
          throwsA(isA<ChartEncryptionException>()),
        );
      },
    );

    test(
      'createChartPairingPayload rejects unencrypted legacy charts',
      () async {
        const legacyId = 'legacy_plain_chart';
        fakeDb.store['charts/$legacyId'] = {
          'id': legacyId,
          'userIds': ['user_alice'],
          'emails': ['alice@example.com'],
        };

        await expectLater(
          () => alice.dbService.createChartPairingPayload(legacyId),
          throwsA(isA<ChartEncryptionException>()),
        );
      },
    );

    test(
      'locked-out spouse recovery: partner with fresh UMK re-pairs via Alice\'s pairing code and recovers access',
      () async {
        await alice.dbService.createChart();
        final chartId = alice.dbService.currentChartId!;
        await alice.dbService.startNewCycle(DateTime(2026, 9, 1), ['6C']);

        await alice.dbService.invitePartner('bob@example.com');
        await bob.dbService.acceptInvitation('bob@example.com');
        final payload = await alice.dbService.createChartPairingPayload(
          chartId,
        );
        await bob.dbService.acceptChartPairingPayload(payload);

        // Simulate Bob losing both Passkey & Recovery Key and resetting with a brand new UMK.
        final bobReset = await _createUserContext(
          fakeDb: fakeDb,
          uid: 'user_bob',
          email: 'bob@example.com',
        );
        addTearDown(bobReset.dispose);

        // Bob's old wrappedKeys['user_bob'] fails to unwrap under his fresh UMK -> decryptionError: true.
        var resetCharts = await bobReset.dbService
            .streamAvailableCharts()
            .first;
        expect(resetCharts.single['decryptionError'], isTrue);

        // Alice shares pairing payload again -> Bob re-wraps under his new UMK and recovers full access!
        final recoveryPayload = await alice.dbService.createChartPairingPayload(
          chartId,
        );
        await bobReset.dbService.acceptChartPairingPayload(recoveryPayload);

        resetCharts = await bobReset.dbService.streamAvailableCharts().first;
        expect(resetCharts.single['decryptionError'], isFalse);
        expect(resetCharts.single['needsPairing'], isFalse);

        final recoveredCycles = await bobReset.dbService.streamCycles().first;
        expect(recoveredCycles.length, equals(1));
        expect(recoveredCycles.first.startDate, equals(DateTime(2026, 9, 1)));
      },
    );
  });

  group('leaveChart & Full Chart Key Rotation', () {
    test(
      'leaveChart flags keyRotationPending and rotateChartKey re-encrypts all collections under fresh keyId + new HMAC log IDs',
      () async {
        await alice.dbService.createChart();
        final chartId = alice.dbService.currentChartId!;

        await alice.dbService.saveObservation(
          date: DateTime(2026, 9, 1, 9, 0),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: const [],
          consistencies: const [],
          bleeding: Bleeding.heavy,
          bleedingColor: Bleeding.red.code,
          painLevel: 1,
          painTypes: const [],
          comment: 'Cycle data to preserve across rotation',
        );
        const suppId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
        await alice.dbService.saveSupplement(
          const SupplementItem(id: suppId, name: 'Vitamin D', morningDose: 1),
        );
        await alice.dbService.logSupplementDose(
          date: DateTime(2026, 9, 1),
          supplementId: suppId,
          timeOfDay: SupplementTimeOfDay.morning,
          taken: true,
        );

        // Pair Bob.
        await alice.dbService.invitePartner('bob@example.com');
        await bob.dbService.acceptInvitation('bob@example.com');
        final oldPayload = await alice.dbService.createChartPairingPayload(
          chartId,
        );
        await bob.dbService.acceptChartPairingPayload(oldPayload);

        final oldKeyId = fakeDb.store['charts/$chartId']!['keyId'] as String;
        final oldLogDocId = fakeDb.store.keys
            .singleWhere((k) => k.startsWith('charts/$chartId/supplementLogs/'))
            .split('/')
            .last;

        // Alice leaves the chart.
        await alice.dbService.leaveChart(chartId);

        final afterLeave = fakeDb.store['charts/$chartId']!;
        expect(afterLeave['userIds'], equals(['user_bob']));
        expect(afterLeave['keyRotationPending'], isTrue);
        expect(
          (afterLeave['wrappedKeys'] as Map).containsKey('user_alice'),
          isFalse,
        );
        expect(alice.dbService.hasCachedChartKey(chartId), isFalse);

        // Bob rotates the chart key.
        await bob.dbService.rotateChartKey(chartId);

        final afterRotate = fakeDb.store['charts/$chartId']!;
        final newKeyId = afterRotate['keyId'] as String;
        expect(newKeyId, isNot(equals(oldKeyId)));
        expect(afterRotate['keyRotationPending'], isFalse);
        expect(afterRotate['rotationPreviousKeys'], isNull);
        expect(
          (afterRotate['wrappedKeys'] as Map).keys.toList(),
          equals(['user_bob']),
        );

        // All cycles & supplements are re-encrypted under newKeyId.
        final cycleKey = fakeDb.store.keys.singleWhere(
          (k) => k.startsWith('charts/$chartId/cycles/'),
        );
        expect(fakeDb.store[cycleKey]!['keyId'], equals(newKeyId));
        expect(
          fakeDb.store['charts/$chartId/supplements/$suppId']!['keyId'],
          equals(newKeyId),
        );

        // Supplement log was moved to a brand-new HMAC doc ID and old doc deleted!
        final logKeys = fakeDb.store.keys
            .where((k) => k.startsWith('charts/$chartId/supplementLogs/'))
            .toList();
        expect(logKeys.length, equals(1));
        final newLogDocId = logKeys.single.split('/').last;
        expect(newLogDocId, isNot(equals(oldLogDocId)));
        expect(fakeDb.store[logKeys.single]!['keyId'], equals(newKeyId));
        expect(
          fakeDb.store['charts/$chartId/supplementLogs/$oldLogDocId'],
          isNull,
        );

        // Bob decrypts everything cleanly after rotation (even with cold cache).
        bob.dbService.clearEncryptionCaches();
        final bobCycles = await bob.dbService.streamCycles().first;
        expect(
          bobCycles
              .single
              .dailyEntries['2026-09-01']!
              .observations
              .single
              .comment,
          equals('Cycle data to preserve across rotation'),
        );
        final bobSupps = await bob.dbService.streamSupplements().first;
        expect(bobSupps.single.name, equals('Vitamin D'));
        final bobLogs = await bob.dbService.streamDailySupplementLogs().first;
        expect(
          bobLogs['2026-09-01']!.isTaken(suppId, SupplementTimeOfDay.morning),
          isTrue,
        );

        // Old chart key cannot decrypt the rotated cycle doc.
        final rotatedCycleEnv = EncryptedEnvelope.fromMap(
          fakeDb.store[cycleKey]!,
        );
        await expectLater(
          () => PetalCrypto.decryptJsonMap(
            envelope: rotatedCycleEnv,
            key: oldPayload.toSecretKey(),
            aad: PetalCrypto.buildDocumentAad(
              chartId: chartId,
              collection: 'cycles',
              docId: cycleKey.split('/').last,
            ),
          ),
          throwsA(isA<PetalCryptoException>()),
        );
      },
    );

    test(
      'rotateChartKey resumes cleanly after a simulated interrupted multi-batch rotation',
      () async {
        await alice.dbService.createChart();
        final chartId = alice.dbService.currentChartId!;
        await alice.dbService.startNewCycle(DateTime(2026, 8, 1), ['6C']);
        await alice.dbService.startNewCycle(DateTime(2026, 9, 1), ['8Y']);

        final initialCycles = await alice.dbService.streamCycles().first;
        expect(initialCycles.length, equals(2));
        final oldKey = (await alice.keyStore.readChartKey(chartId))!;
        final oldWrapped =
            (fakeDb.store['charts/$chartId']!['wrappedKeys']
                as Map)['user_alice'];

        // Simulate crash mid-rotation: chart moved to midKeyId with rotationPreviousKeys,
        // cycle 0 already re-encrypted under midKey, cycle 1 still under oldKey.
        final midKey = await PetalCrypto.generateRandomKey();
        final midKeyId = PetalCrypto.generateOpaqueDocId();
        final midWrapped = await PetalCrypto.wrapKey(
          keyToWrap: midKey,
          wrappingKey: alice.keyManager.cachedUserMasterKey!,
          wrappingKeyId: 'umk:v1',
          context: 'ck:$chartId:user_alice:$midKeyId',
        );
        final midMetaEnv = await PetalCrypto.encryptJsonMap(
          plaintext: const ChartMetadata(
            collaboratorLabels: {'user_alice': 'alice@example.com'},
          ).toMap(),
          key: midKey,
          keyId: midKeyId,
          aad: PetalCrypto.buildDocumentAad(
            chartId: chartId,
            collection: 'charts',
            docId: chartId,
          ),
        );
        final c0 = initialCycles[0];
        final midCycle0Env = await PetalCrypto.encryptJsonMap(
          plaintext: c0.toMap(),
          key: midKey,
          keyId: midKeyId,
          aad: PetalCrypto.buildDocumentAad(
            chartId: chartId,
            collection: 'cycles',
            docId: c0.id,
          ),
        );
        fakeDb.store['charts/$chartId'] = {
          ...fakeDb.store['charts/$chartId']!,
          'keyId': midKeyId,
          'wrappedKeys': {'user_alice': midWrapped.toMap()},
          'metadataCiphertext': midMetaEnv.toMap(),
          'rotationPreviousKeys': {
            oldKey.keyId: {'wrappedKey': oldWrapped, 'ownerUid': 'user_alice'},
          },
        };
        fakeDb.store['charts/$chartId/cycles/${c0.id}'] = midCycle0Env.toMap();

        // Reading mid-crash recovers BOTH cycles using active + rotationPreviousKeys fallback!
        alice.dbService.clearEncryptionCaches();
        final midCrashCycles = await alice.dbService.streamCycles().first;
        expect(midCrashCycles.length, equals(2));

        // Running rotateChartKey resumes and finalizes all docs under a single fresh key.
        await alice.dbService.rotateChartKey(chartId);

        final finalChart = fakeDb.store['charts/$chartId']!;
        final finalKeyId = finalChart['keyId'] as String;
        expect(finalKeyId, isNot(equals(midKeyId)));
        expect(finalKeyId, isNot(equals(oldKey.keyId)));
        expect(finalChart['rotationPreviousKeys'], isNull);

        for (final cycle in initialCycles) {
          expect(
            fakeDb.store['charts/$chartId/cycles/${cycle.id}']!['keyId'],
            equals(finalKeyId),
          );
        }
        alice.dbService.clearEncryptionCaches();
        final recovered = await alice.dbService.streamCycles().first;
        expect(recovered.length, equals(2));
      },
    );

    test(
      'rotateChartKey fails closed without mutating Firestore if any document is corrupted',
      () async {
        await alice.dbService.createChart();
        final chartId = alice.dbService.currentChartId!;
        await alice.dbService.startNewCycle(DateTime(2026, 9, 1), ['6C']);
        final oldKeyId = fakeDb.store['charts/$chartId']!['keyId'] as String;

        // Corrupt a cycle document's ciphertext.
        fakeDb.store['charts/$chartId/cycles/corrupt-doc'] = {
          'encryptionVersion': 1,
          'keyId': oldKeyId,
          'nonce': 'AAAAAAAAAAAA',
          'ciphertext': 'AAAAAAAAAAAAAAAAAAAAAA',
        };

        await expectLater(
          () => alice.dbService.rotateChartKey(chartId),
          throwsA(isA<PetalCryptoException>()),
        );

        // Chart keyId must remain untouched!
        expect(fakeDb.store['charts/$chartId']!['keyId'], equals(oldKeyId));
      },
    );

    test(
      'acceptChartPairingPayload rejects charts with encryptionState == migrating',
      () async {
        await alice.dbService.createChart();
        final chartId = alice.dbService.currentChartId!;
        await alice.dbService.invitePartner('bob@example.com');
        await bob.dbService.acceptInvitation('bob@example.com');
        final payload = await alice.dbService.createChartPairingPayload(
          chartId,
        );

        fakeDb.store['charts/$chartId'] = {
          ...fakeDb.store['charts/$chartId']!,
          'encryptionState': 'migrating',
        };

        await expectLater(
          () => bob.dbService.acceptChartPairingPayload(payload),
          throwsA(
            isA<ChartEncryptionException>().having(
              (e) => e.message,
              'message',
              contains('upgrading'),
            ),
          ),
        );
      },
    );

    test(
      'leaveChart removes departing collaborator label from encrypted metadataCiphertext and skips gracefully when unpaired',
      () async {
        await alice.dbService.createChart();
        final chartId = alice.dbService.currentChartId!;
        await alice.dbService.invitePartner('bob@example.com');
        await bob.dbService.acceptInvitation('bob@example.com');

        // Case 1: Unpaired Bob leaves — skips metadata cleanup gracefully without throwing.
        await bob.dbService.leaveChart(chartId);
        expect(
          fakeDb.store['charts/$chartId']!['userIds'],
          equals(['user_alice']),
        );
        expect(fakeDb.store['charts/$chartId']!['keyRotationPending'], isTrue);

        // Re-invite & pair Bob so his label is inside encrypted metadataCiphertext.
        await alice.dbService.invitePartner('bob@example.com');
        await bob.dbService.acceptInvitation('bob@example.com');
        final payload = await alice.dbService.createChartPairingPayload(
          chartId,
        );
        await bob.dbService.acceptChartPairingPayload(payload);

        var aliceCharts = await alice.dbService.streamAvailableCharts().first;
        expect(
          (aliceCharts.single['collaboratorLabels'] as Map).keys,
          containsAll(['user_alice', 'user_bob']),
        );

        // Case 2: Paired Bob leaves — his label is removed from encrypted metadataCiphertext.
        await bob.dbService.leaveChart(chartId);
        aliceCharts = await alice.dbService.streamAvailableCharts().first;
        expect(
          (aliceCharts.single['collaboratorLabels'] as Map).keys.toList(),
          equals(['user_alice']),
        );
      },
    );

    test(
      'rotateChartKey revokes remaining collaborator wrappedKeys until re-paired',
      () async {
        await alice.dbService.createChart();
        final chartId = alice.dbService.currentChartId!;
        await alice.dbService.startNewCycle(DateTime(2026, 9, 1), ['6C']);
        await alice.dbService.invitePartner('bob@example.com');
        await bob.dbService.acceptInvitation('bob@example.com');
        final payload = await alice.dbService.createChartPairingPayload(
          chartId,
        );
        await bob.dbService.acceptChartPairingPayload(payload);

        // Alice rotates the chart key while Bob is still in userIds.
        await alice.dbService.rotateChartKey(chartId);

        bob.dbService.clearEncryptionCaches();
        final bobCharts = await bob.dbService.streamAvailableCharts().first;
        expect(bobCharts.single['needsPairing'], isTrue);
        expect(
          (fakeDb.store['charts/$chartId']!['wrappedKeys'] as Map).keys
              .toList(),
          equals(['user_alice']),
        );

        // Bob's cycle stream emits empty (never leaks decrypted cycles), and
        // write/share operations fail closed with needsPairing == true.
        final revokedCycles = await bob.dbService.streamCycles().first;
        expect(revokedCycles, isEmpty);
        await expectLater(
          () => bob.dbService.startNewCycle(DateTime(2026, 10, 1), ['6C']),
          throwsA(
            isA<ChartEncryptionException>().having(
              (e) => e.needsPairing,
              'needsPairing',
              isTrue,
            ),
          ),
        );

        // Once Alice shares a fresh pairing payload, Bob regains full access.
        final newPayload = await alice.dbService.createChartPairingPayload(
          chartId,
        );
        await bob.dbService.acceptChartPairingPayload(newPayload);
        final restoredCycles = await bob.dbService.streamCycles().first;
        expect(restoredCycles.length, equals(1));
        expect(restoredCycles.single.startDate, equals(DateTime(2026, 9, 1)));
      },
    );

    test(
      'writes during staged rotationPreviousKeys encrypt under ACTIVE keyId (never revoked fallback) and createChartPairingPayload fails closed',
      () async {
        await alice.dbService.createChart();
        final chartId = alice.dbService.currentChartId!;
        await alice.dbService.startNewCycle(DateTime(2026, 9, 1), ['6C']);
        final cycle = (await alice.dbService.streamCycles().first).single;
        final oldKey = (await alice.keyStore.readChartKey(chartId))!;
        final oldWrapped =
            (fakeDb.store['charts/$chartId']!['wrappedKeys']
                as Map)['user_alice'];

        // Stage a mid-rotation state: active key is midKeyId, cycle is still under oldKeyId.
        final midKey = await PetalCrypto.generateRandomKey();
        final midKeyId = PetalCrypto.generateOpaqueDocId();
        final midWrapped = await PetalCrypto.wrapKey(
          keyToWrap: midKey,
          wrappingKey: alice.keyManager.cachedUserMasterKey!,
          wrappingKeyId: 'umk:v1',
          context: 'ck:$chartId:user_alice:$midKeyId',
        );
        final midMetaEnv = await PetalCrypto.encryptJsonMap(
          plaintext: const ChartMetadata(
            collaboratorLabels: {'user_alice': 'alice@example.com'},
          ).toMap(),
          key: midKey,
          keyId: midKeyId,
          aad: PetalCrypto.buildDocumentAad(
            chartId: chartId,
            collection: 'charts',
            docId: chartId,
          ),
        );
        fakeDb.store['charts/$chartId'] = {
          ...fakeDb.store['charts/$chartId']!,
          'keyId': midKeyId,
          'wrappedKeys': {'user_alice': midWrapped.toMap()},
          'metadataCiphertext': midMetaEnv.toMap(),
          'keyRotationPending': true,
          'rotationPreviousKeys': {
            oldKey.keyId: {
              'wrappedKey': oldWrapped,
              'ownerUid': 'user_alice',
              'stagedSeq': 1,
            },
          },
        };

        // Sharing a pairing code while rotationPreviousKeys is non-empty MUST fail closed!
        await expectLater(
          () => alice.dbService.createChartPairingPayload(chartId),
          throwsA(
            isA<ChartEncryptionException>().having(
              (e) => e.message,
              'message',
              contains('rotation is still in progress'),
            ),
          ),
        );

        // Updating BIP codes on the old-key cycle MUST re-encrypt under ACTIVE midKeyId!
        alice.dbService.clearEncryptionCaches();
        await alice.dbService.updateBipCodes(cycle.id, ['6C', '8B']);
        expect(
          fakeDb.store['charts/$chartId/cycles/${cycle.id}']!['keyId'],
          equals(midKeyId),
        );

        // Saving a new observation MUST also encrypt under ACTIVE midKeyId!
        await alice.dbService.saveObservation(
          date: DateTime(2026, 9, 2, 10, 0),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: const [],
          consistencies: const [],
          bleeding: Bleeding.none,
          bleedingColor: '',
          painLevel: 0,
          painTypes: const [],
          comment: 'Mid-rotation write',
        );
        expect(
          fakeDb.store['charts/$chartId/cycles/${cycle.id}']!['keyId'],
          equals(midKeyId),
        );
      },
    );

    test(
      'streamDailySupplementLogs prioritizes active keyId > newer stagedSeq > older stagedSeq > legacy plaintext regardless of doc order',
      () async {
        await alice.dbService.createChart();
        final chartId = alice.dbService.currentChartId!;
        final activeKey = (await alice.keyStore.readChartKey(chartId))!;

        final prev1Key = await PetalCrypto.generateRandomKey();
        const prev1KeyId = 'prev-key-1';
        final prev1Wrapped = await PetalCrypto.wrapKey(
          keyToWrap: prev1Key,
          wrappingKey: alice.keyManager.cachedUserMasterKey!,
          wrappingKeyId: 'umk:v1',
          context: 'ck:$chartId:user_alice:$prev1KeyId',
        );

        final prev2Key = await PetalCrypto.generateRandomKey();
        const prev2KeyId = 'prev-key-2';
        final prev2Wrapped = await PetalCrypto.wrapKey(
          keyToWrap: prev2Key,
          wrappingKey: alice.keyManager.cachedUserMasterKey!,
          wrappingKeyId: 'umk:v1',
          context: 'ck:$chartId:user_alice:$prev2KeyId',
        );

        fakeDb.store['charts/$chartId'] = {
          ...fakeDb.store['charts/$chartId']!,
          'rotationPreviousKeys': {
            prev1KeyId: {
              'wrappedKey': prev1Wrapped.toMap(),
              'ownerUid': 'user_alice',
              'stagedSeq': 1,
            },
            prev2KeyId: {
              'wrappedKey': prev2Wrapped.toMap(),
              'ownerUid': 'user_alice',
              'stagedSeq': 2,
            },
          },
        };

        final date = DateTime(2026, 9, 5);
        const dateKey = '2026-09-05';
        const suppId = 'supp_priority';

        // Insert active-key doc FIRST (taken=true), then prev2 (taken=false), then prev1 (taken=false),
        // so naive last-write-wins would have returned false!
        final activeLogId = await PetalCrypto.deriveOpaqueLogId(
          chartKey: activeKey.key,
          dateKey: dateKey,
        );
        final prev2LogId = await PetalCrypto.deriveOpaqueLogId(
          chartKey: prev2Key,
          dateKey: dateKey,
        );
        final prev1LogId = await PetalCrypto.deriveOpaqueLogId(
          chartKey: prev1Key,
          dateKey: dateKey,
        );

        final activeEnv = await PetalCrypto.encryptJsonMap(
          plaintext: DailySupplementLog(
            date: date,
            takenDoses: {
              suppId: [SupplementTimeOfDay.morning],
            },
          ).toMap(),
          key: activeKey.key,
          keyId: activeKey.keyId,
          aad: PetalCrypto.buildDocumentAad(
            chartId: chartId,
            collection: 'supplementLogs',
            docId: activeLogId,
          ),
        );
        final prev2Env = await PetalCrypto.encryptJsonMap(
          plaintext: DailySupplementLog(date: date, takenDoses: {}).toMap(),
          key: prev2Key,
          keyId: prev2KeyId,
          aad: PetalCrypto.buildDocumentAad(
            chartId: chartId,
            collection: 'supplementLogs',
            docId: prev2LogId,
          ),
        );
        final prev1Env = await PetalCrypto.encryptJsonMap(
          plaintext: DailySupplementLog(date: date, takenDoses: {}).toMap(),
          key: prev1Key,
          keyId: prev1KeyId,
          aad: PetalCrypto.buildDocumentAad(
            chartId: chartId,
            collection: 'supplementLogs',
            docId: prev1LogId,
          ),
        );

        fakeDb.store['charts/$chartId/supplementLogs/$activeLogId'] = activeEnv
            .toMap();
        fakeDb.store['charts/$chartId/supplementLogs/$prev2LogId'] = prev2Env
            .toMap();
        fakeDb.store['charts/$chartId/supplementLogs/$prev1LogId'] = prev1Env
            .toMap();

        // Active key wins over prev2 & prev1 even when inserted first!
        var logs = await alice.dbService.streamDailySupplementLogs().first;
        expect(
          logs[dateKey]!.isTaken(suppId, SupplementTimeOfDay.morning),
          isTrue,
        );

        // Now remove active doc and set prev2=true, prev1=false -> stagedSeq 2 beats stagedSeq 1!
        fakeDb.store.remove('charts/$chartId/supplementLogs/$activeLogId');
        final prev2TrueEnv = await PetalCrypto.encryptJsonMap(
          plaintext: DailySupplementLog(
            date: date,
            takenDoses: {
              suppId: [SupplementTimeOfDay.evening],
            },
          ).toMap(),
          key: prev2Key,
          keyId: prev2KeyId,
          aad: PetalCrypto.buildDocumentAad(
            chartId: chartId,
            collection: 'supplementLogs',
            docId: prev2LogId,
          ),
        );
        fakeDb.store['charts/$chartId/supplementLogs/$prev2LogId'] =
            prev2TrueEnv.toMap();

        logs = await alice.dbService.streamDailySupplementLogs().first;
        expect(
          logs[dateKey]!.isTaken(suppId, SupplementTimeOfDay.evening),
          isTrue,
        );
      },
    );

    test(
      'rotateChartKey executes actual >450-op multi-batch path cleanly and re-keys all logs',
      () async {
        await alice.dbService.createChart();
        final chartId = alice.dbService.currentChartId!;
        final oldKey = (await alice.keyStore.readChartKey(chartId))!;
        const suppId = 'supp_bulk';

        // Populate 230 encrypted supplement logs -> 230 sets + 230 deletes = 460 ops (> 450 threshold!).
        final baseDate = DateTime(2025, 1, 1);
        final oldDocIds = <String>{};
        for (int i = 0; i < 230; i++) {
          final date = baseDate.add(Duration(days: i));
          final dateKey = date.dateKey;
          final docId = await PetalCrypto.deriveOpaqueLogId(
            chartKey: oldKey.key,
            dateKey: dateKey,
          );
          oldDocIds.add(docId);
          final env = await PetalCrypto.encryptJsonMap(
            plaintext: DailySupplementLog(
              date: date,
              takenDoses: {
                suppId: [SupplementTimeOfDay.morning],
              },
            ).toMap(),
            key: oldKey.key,
            keyId: oldKey.keyId,
            aad: PetalCrypto.buildDocumentAad(
              chartId: chartId,
              collection: 'supplementLogs',
              docId: docId,
            ),
          );
          fakeDb.store['charts/$chartId/supplementLogs/$docId'] = env.toMap();
        }

        await alice.dbService.rotateChartKey(chartId);

        final finalChart = fakeDb.store['charts/$chartId']!;
        final newKeyId = finalChart['keyId'] as String;
        expect(newKeyId, isNot(equals(oldKey.keyId)));
        expect(finalChart['keyRotationPending'], isFalse);
        expect(finalChart['rotationPreviousKeys'], isNull);

        final remainingLogPaths = fakeDb.store.keys
            .where((k) => k.startsWith('charts/$chartId/supplementLogs/'))
            .toList();
        expect(remainingLogPaths.length, equals(230));
        for (final path in remainingLogPaths) {
          final docId = path.split('/').last;
          expect(oldDocIds.contains(docId), isFalse);
          expect(fakeDb.store[path]!['keyId'], equals(newKeyId));
        }

        // Verify cold-cache decryption reads all 230 logs cleanly.
        alice.dbService.clearEncryptionCaches();
        final decryptedLogs = await alice.dbService
            .streamDailySupplementLogs()
            .first;
        expect(decryptedLogs.length, equals(230));
      },
    );
  });
}
