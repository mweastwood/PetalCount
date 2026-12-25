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

final RegExp _uuidV4Pattern = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);

Future<KeyManagerService> _createUnlockedKeyManager({
  required String userId,
  required InMemoryKeyStoreService keyStore,
}) async {
  final remoteStore = InMemoryUserKeyRemoteStore();
  final keyManager = KeyManagerService(
    keyStore: keyStore,
    passkeyPrf: const UnsupportedPasskeyPrfService(),
    remoteStore: remoteStore,
  );
  final draft = await keyManager.createSetupDraft(userId);
  await keyManager.completeSetup(draft: draft);
  return keyManager;
}

void main() {
  late FakeFirebaseFirestore fakeDb;
  late FakeFirebaseAuth fakeAuth;
  late FakeUser currentUser;
  late InMemoryKeyStoreService keyStore;
  late KeyManagerService keyManager;
  late FirebaseDatabaseService service;

  setUp(() async {
    fakeDb = FakeFirebaseFirestore();
    currentUser = FakeUser(uid: 'user_alice', email: 'alice@example.com');
    fakeAuth = FakeFirebaseAuth(currentUser: currentUser);
    keyStore = InMemoryKeyStoreService();
    keyManager = await _createUnlockedKeyManager(
      userId: currentUser.uid,
      keyStore: keyStore,
    );
    service = FirebaseDatabaseService(
      auth: fakeAuth,
      db: fakeDb,
      googleSignIn: _FakeGoogleSignIn(),
      keyManager: keyManager,
      keyStore: keyStore,
    );
  });

  tearDown(() {
    keyManager.dispose();
    keyStore.dispose();
  });

  group('E2EE Chart Creation & Dual-Read Metadata', () {
    test(
      'createChart writes encryptionVersion 1, wrappedKeys, metadataCiphertext, and omits plaintext emails',
      () async {
        fakeDb.store['users/user_alice'] = {
          'uid': 'user_alice',
          'email': 'alice@example.com',
          'timezone': 'America/New_York',
        };

        await service.createChart();

        final chartId = service.currentChartId;
        expect(chartId, isNotNull);
        final rawChart = fakeDb.store['charts/$chartId']!;

        expect(rawChart['encryptionVersion'], equals(1));
        expect(rawChart['encryptionState'], equals('active'));
        expect(rawChart['keyId'], matches(_uuidV4Pattern));
        expect(rawChart.containsKey('emails'), isFalse);
        expect(rawChart['wrappedKeys'], isA<Map>());
        expect((rawChart['wrappedKeys'] as Map)['user_alice'], isA<Map>());
        expect(
          EncryptedEnvelope.isEncryptedDocument(
            Map<String, dynamic>.from(rawChart['metadataCiphertext'] as Map),
          ),
          isTrue,
        );

        // Chart key is cached in memory and persisted in KeyStoreService.
        expect(service.hasCachedChartKey(chartId!), isTrue);
        final storedKey = await keyStore.readChartKey(chartId);
        expect(storedKey, isNotNull);
        expect(storedKey!.keyId, equals(rawChart['keyId']));

        // streamAvailableCharts decrypts collaboratorLabels cleanly.
        final charts = await service.streamAvailableCharts().first;
        expect(charts.length, equals(1));
        expect(charts.first['id'], equals(chartId));
        expect(charts.first['isEncrypted'], isTrue);
        expect(charts.first['needsPairing'], isFalse);
        expect(
          charts.first['collaboratorLabels'],
          equals({'user_alice': 'alice@example.com'}),
        );
      },
    );

    test(
      'createChart fails closed with ChartEncryptionException when UMK is locked',
      () async {
        keyManager.lock();
        expect(
          () => service.createChart(),
          throwsA(isA<ChartEncryptionException>()),
        );
        expect(service.currentChartId, isNull);
        expect(
          fakeDb.store.keys.where((k) => k.startsWith('charts/')),
          isEmpty,
        );
      },
    );

    test(
      'streamAvailableCharts dual-reads legacy plaintext and encrypted charts together',
      () async {
        // Seed a legacy plaintext chart.
        fakeDb.store['charts/legacy_chart'] = {
          'id': 'legacy_chart',
          'userIds': ['user_alice', 'user_bob'],
          'emails': ['alice@example.com', 'bob@example.com'],
        };

        // Create an encrypted chart via service.
        await service.createChart();
        final encryptedId = service.currentChartId!;

        final charts = await service.streamAvailableCharts().first;
        expect(charts.length, equals(2));

        final legacy = charts.firstWhere((c) => c['id'] == 'legacy_chart');
        expect(legacy['encryptionVersion'], isNull);
        expect(
          legacy['emails'],
          equals(['alice@example.com', 'bob@example.com']),
        );

        final encrypted = charts.firstWhere((c) => c['id'] == encryptedId);
        expect(encrypted['isEncrypted'], isTrue);
        expect(encrypted['needsPairing'], isFalse);
        expect(
          encrypted['collaboratorLabels'],
          equals({'user_alice': 'alice@example.com'}),
        );
      },
    );

    test(
      'invitePartner + acceptInvitation on encrypted chart omits plaintext emails and flags needsPairing',
      () async {
        await service.createChart();
        final chartId = service.currentChartId!;

        await service.invitePartner('bob@example.com');
        final inviteDoc = fakeDb.store['invitations/bob@example.com']!;
        expect(inviteDoc['chartEncryptionVersion'], equals(1));

        // Partner Bob accepts the invitation with his own unlocked UMK.
        final bobStore = InMemoryKeyStoreService();
        final bobKeyManager = await _createUnlockedKeyManager(
          userId: 'user_bob',
          keyStore: bobStore,
        );
        addTearDown(() {
          bobKeyManager.dispose();
          bobStore.dispose();
        });
        final bobAuth = FakeFirebaseAuth(
          currentUser: FakeUser(uid: 'user_bob', email: 'bob@example.com'),
        );
        final bobService = FirebaseDatabaseService(
          auth: bobAuth,
          db: fakeDb,
          keyManager: bobKeyManager,
          keyStore: bobStore,
        );

        await bobService.acceptInvitation('bob@example.com');

        final rawChart = fakeDb.store['charts/$chartId']!;
        expect(rawChart['userIds'], containsAll(['user_alice', 'user_bob']));
        expect(rawChart.containsKey('emails'), isFalse);

        final bobCharts = await bobService.streamAvailableCharts().first;
        expect(bobCharts.length, equals(1));
        expect(bobCharts.first['isEncrypted'], isTrue);
        expect(bobCharts.first['needsPairing'], isTrue);
        expect(
          bobCharts.first['displayTitle'],
          equals('Encrypted Chart (Pairing Needed)'),
        );
      },
    );

    test(
      'leaveChart on encrypted chart removes uid from userIds and wrappedKeys without writing emails',
      () async {
        await service.createChart();
        final chartId = service.currentChartId!;

        // Simulate partner already present in userIds and wrappedKeys.
        final rawChart = fakeDb.store['charts/$chartId']!;
        rawChart['userIds'] = ['user_alice', 'user_bob'];
        (rawChart['wrappedKeys'] as Map)['user_bob'] = {
          'encryptionVersion': 1,
          'keyId': 'umk:v1',
          'nonce': 'bm9uY2V0ZXN0MTIz',
          'ciphertext': 'Y2lwaGVydGV4dA',
        };

        await service.leaveChart(chartId);

        final updated = fakeDb.store['charts/$chartId']!;
        expect(updated['userIds'], equals(['user_bob']));
        expect(updated.containsKey('emails'), isFalse);
        expect(
          (updated['wrappedKeys'] as Map).containsKey('user_alice'),
          isFalse,
        );
        expect((updated['wrappedKeys'] as Map).containsKey('user_bob'), isTrue);
        expect(service.hasCachedChartKey(chartId), isFalse);
        expect(await keyStore.readChartKey(chartId), isNull);
      },
    );
  });

  group('E2EE Cycles (UUID Doc IDs & In-Memory Resolution)', () {
    late String chartId;

    setUp(() async {
      await service.createChart();
      chartId = service.currentChartId!;
    });

    test(
      'startNewCycle writes AES-256-GCM envelope under UUIDv4 doc ID and streamCycles decrypts it',
      () async {
        await service.startNewCycle(DateTime(2026, 9, 1), ['6C', '8Y']);

        final cycleKeys = fakeDb.store.keys
            .where((k) => k.startsWith('charts/$chartId/cycles/'))
            .toList();
        expect(cycleKeys.length, equals(1));

        final docId = cycleKeys.first.split('/').last;
        expect(docId, matches(_uuidV4Pattern));
        expect(docId, isNot(equals('2026-09-01')));

        final rawDoc = fakeDb.store[cycleKeys.first]!;
        expect(EncryptedEnvelope.isEncryptedDocument(rawDoc), isTrue);
        expect(
          rawDoc.keys,
          containsAll(['encryptionVersion', 'keyId', 'nonce', 'ciphertext']),
        );
        expect(rawDoc.containsKey('startDate'), isFalse);
        expect(rawDoc.containsKey('bipCodes'), isFalse);
        expect(rawDoc.containsKey('dailyEntries'), isFalse);

        // Fresh service instance (cold in-memory cache) unwraps ChartKey & decrypts.
        final freshService = FirebaseDatabaseService(
          auth: fakeAuth,
          db: fakeDb,
          keyManager: keyManager,
          keyStore: keyStore,
        )..cachedChartId = chartId;

        final cycles = await freshService.streamCycles().first;
        expect(cycles.length, equals(1));
        expect(cycles.first.id, equals(docId));
        expect(cycles.first.startDate, equals(DateTime(2026, 9, 1)));
        expect(cycles.first.bipCodes, equals(['6C', '8Y']));
      },
    );

    test(
      'saveObservation, updateBipCodes, updateManualPeakDate, updateCycleStartDate, and deleteObservation round-trip encrypted',
      () async {
        // Save first observation on empty encrypted chart -> auto-creates UUID cycle.
        await service.saveObservation(
          date: DateTime(2026, 9, 1, 9, 30),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: const [],
          consistencies: const [],
          bleeding: Bleeding.heavy,
          bleedingColor: Bleeding.red.code,
          painLevel: 2,
          painTypes: const ['cramps'],
          comment: 'Super secret sensitive note',
        );

        var cycles = await service.streamCycles().first;
        expect(cycles.length, equals(1));
        final cycleId = cycles.first.id;
        expect(cycleId, matches(_uuidV4Pattern));

        // Verify zero plaintext leakage in raw Firestore document.
        final rawDoc = fakeDb.store['charts/$chartId/cycles/$cycleId']!;
        expect(
          rawDoc.toString(),
          isNot(contains('Super secret sensitive note')),
        );
        expect(rawDoc.toString(), isNot(contains('2026-09-01')));
        expect(rawDoc.containsKey('dailyEntries'), isFalse);

        // Decrypted observation is intact.
        final entry = cycles.first.dailyEntries['2026-09-01']!;
        expect(entry.observations.length, equals(1));
        expect(
          entry.observations.first.comment,
          equals('Super secret sensitive note'),
        );

        // Update BIP codes.
        await service.updateBipCodes(cycleId, ['6C', '8']);
        cycles = await service.streamCycles().first;
        expect(cycles.first.bipCodes, equals(['6C', '8']));

        // Update manual Peak Day.
        await service.updateManualPeakDate(cycleId, DateTime(2026, 9, 14));
        cycles = await service.streamCycles().first;
        expect(cycles.first.manualPeakDate, equals(DateTime(2026, 9, 14)));

        // Update cycle start date -> MUST preserve UUID doc ID!
        await service.updateCycleStartDate(cycleId, DateTime(2026, 8, 30));
        cycles = await service.streamCycles().first;
        expect(cycles.length, equals(1));
        expect(cycles.first.id, equals(cycleId));
        expect(cycles.first.startDate, equals(DateTime(2026, 8, 30)));
        expect(
          fakeDb.store.containsKey('charts/$chartId/cycles/$cycleId'),
          isTrue,
        );
        expect(
          fakeDb.store.containsKey('charts/$chartId/cycles/2026-08-30'),
          isFalse,
        );

        // Delete observation.
        final obsId =
            cycles.first.dailyEntries['2026-09-01']!.observations.first.id;
        await service.deleteObservation(
          cycleId: cycleId,
          date: DateTime(2026, 9, 1),
          observationId: obsId,
        );
        cycles = await service.streamCycles().first;
        expect(cycles.first.dailyEntries['2026-09-01'], isNull);
      },
    );

    test(
      'saveObservation resolves auto-cycle start and earlier-date observations using UUID cycles in memory',
      () async {
        // Subscribe to streamCycles to exercise live in-memory cache resolution.
        final latestEvents = <List<Cycle>>[];
        final sub = service.streamCycles().listen(latestEvents.add);
        addTearDown(sub.cancel);

        await service.startNewCycle(DateTime(2026, 9, 10), ['6C', '8Y']);

        // 1. Observation BEFORE earliest cycle creates a new earlier UUID cycle inheriting BIP codes.
        await service.saveObservation(
          date: DateTime(2026, 9, 1, 8, 0),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: const [],
          consistencies: const [],
          bleeding: Bleeding.none,
          bleedingColor: '',
          painLevel: 0,
          painTypes: const [],
          comment: 'Early day',
        );

        var cycles = await service.streamCycles().first;
        expect(cycles.length, equals(2));
        final earlyCycle = cycles.firstWhere(
          (c) => c.startDate == DateTime(2026, 9, 1),
        );
        expect(earlyCycle.id, matches(_uuidV4Pattern));
        expect(earlyCycle.bipCodes, equals(['6C', '8Y']));
        expect(
          earlyCycle.dailyEntries['2026-09-01']?.observations.first.comment,
          equals('Early day'),
        );

        // 2. Heavy red bleeding >= 16 days after Sep 10 auto-starts a new UUID cycle on Sep 28.
        await service.saveObservation(
          date: DateTime(2026, 9, 28, 10, 0),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: const [],
          consistencies: const [],
          bleeding: Bleeding.heavy,
          bleedingColor: Bleeding.red.code,
          painLevel: 1,
          painTypes: const [],
          comment: 'New cycle flow',
        );

        cycles = await service.streamCycles().first;
        expect(cycles.length, equals(3));
        final autoStarted = cycles.firstWhere(
          (c) => c.startDate == DateTime(2026, 9, 28),
        );
        expect(autoStarted.id, matches(_uuidV4Pattern));
        expect(
          autoStarted.dailyEntries['2026-09-28']?.observations.first.comment,
          equals('New cycle flow'),
        );

        // 3. Merge auto-started cycle with previous & delete earliest cycle.
        await service.mergeCycleWithPrevious(autoStarted.id);
        cycles = await service.streamCycles().first;
        expect(cycles.length, equals(2));

        await service.deleteCycle(earlyCycle.id);
        cycles = await service.streamCycles().first;
        expect(cycles.length, equals(1));
      },
    );

    test(
      'detects keyId rotation on another device, refreshes chart key, and decrypts seamlessly',
      () async {
        await service.startNewCycle(DateTime(2026, 9, 1), ['6C']);
        final initialCycles = await service.streamCycles().first;
        final cycleId = initialCycles.first.id;

        // Simulate another device rotating the chart key & re-encrypting the cycle.
        final newKey = await PetalCrypto.generateRandomKey();
        final newKeyId = PetalCrypto.generateOpaqueDocId();
        final umk = keyManager.cachedUserMasterKey!;
        final newWrapped = await PetalCrypto.wrapKey(
          keyToWrap: newKey,
          wrappingKey: umk,
          wrappingKeyId: 'umk:v1',
          context: 'ck:$chartId:${currentUser.uid}:$newKeyId',
        );
        final reEncryptedCycle = await PetalCrypto.encryptJsonMap(
          plaintext: initialCycles.first.copyWith(bipCodes: ['8Y']).toMap(),
          key: newKey,
          keyId: newKeyId,
          aad: PetalCrypto.buildDocumentAad(
            chartId: chartId,
            collection: 'cycles',
            docId: cycleId,
          ),
        );

        fakeDb.store['charts/$chartId'] = {
          ...fakeDb.store['charts/$chartId']!,
          'keyId': newKeyId,
          'wrappedKeys': {currentUser.uid: newWrapped.toMap()},
        };
        fakeDb.store['charts/$chartId/cycles/$cycleId'] = reEncryptedCycle
            .toMap();

        final decrypted = await service.streamCycles().first;
        expect(decrypted.length, equals(1));
        expect(decrypted.first.bipCodes, equals(['8Y']));
      },
    );

    test(
      'rejects ciphertext transplanted to a different cycle doc ID (AAD binding)',
      () async {
        await service.startNewCycle(DateTime(2026, 9, 1), ['6C']);
        final cycles = await service.streamCycles().first;
        final originalDocId = cycles.first.id;
        final rawEnvelope = Map<String, dynamic>.from(
          fakeDb.store['charts/$chartId/cycles/$originalDocId']!,
        );

        // Move ciphertext to a different docId without re-encrypting.
        fakeDb.store.remove('charts/$chartId/cycles/$originalDocId');
        fakeDb.store['charts/$chartId/cycles/tampered-doc-id'] = rawEnvelope;

        // Stream catches decryption failure and emits empty list (never parses corrupted ciphertext).
        final emitted = await service.streamCycles().first;
        expect(emitted, isEmpty);
      },
    );

    test(
      'refuses to overwrite an encrypted cycle doc with plaintext if chart lacks encryptionVersion',
      () async {
        await service.startNewCycle(DateTime(2026, 9, 1), ['6C']);
        final cycleId = (await service.streamCycles().first).first.id;

        // Corrupt chart doc by stripping encryptionVersion and key metadata.
        fakeDb.store['charts/$chartId'] = {
          'id': chartId,
          'userIds': [currentUser.uid],
        };
        service.clearEncryptionCaches();

        expect(
          () => service.updateBipCodes(cycleId, ['8Y']),
          throwsA(isA<ChartEncryptionException>()),
        );
      },
    );
  });

  group('E2EE Supplements & Keyed HMAC Supplement Logs', () {
    late String chartId;

    setUp(() async {
      await service.createChart();
      chartId = service.currentChartId!;
    });

    test(
      'saveSupplement encrypts under UUIDv4 doc ID and streamSupplements decrypts it',
      () async {
        const item = SupplementItem(
          id: '',
          name: 'Vitamin D3',
          quantity: '2000 IU',
          morningDose: 1,
          instructions: 'Take with breakfast',
        );

        await service.saveSupplement(item);

        final suppKeys = fakeDb.store.keys
            .where((k) => k.startsWith('charts/$chartId/supplements/'))
            .toList();
        expect(suppKeys.length, equals(1));
        final docId = suppKeys.first.split('/').last;
        expect(docId, matches(_uuidV4Pattern));

        final rawDoc = fakeDb.store[suppKeys.first]!;
        expect(EncryptedEnvelope.isEncryptedDocument(rawDoc), isTrue);
        expect(rawDoc.toString(), isNot(contains('Vitamin D3')));
        expect(rawDoc.toString(), isNot(contains('Take with breakfast')));

        final streamed = await service.streamSupplements().first;
        expect(streamed.length, equals(1));
        expect(streamed.first.id, equals(docId));
        expect(streamed.first.name, equals('Vitamin D3'));
        expect(streamed.first.instructions, equals('Take with breakfast'));

        await service.deleteSupplement(docId);
        expect(await service.streamSupplements().first, isEmpty);
      },
    );

    test(
      'logSupplementDose uses HMAC-SHA256 opaque doc ID, preserves atomic toggling, and maps back to dateKey',
      () async {
        final date = DateTime(2026, 9, 14);
        final dateKey = date.dateKey;

        await service.logSupplementDose(
          date: date,
          supplementId: 'supp-uuid-1',
          timeOfDay: SupplementTimeOfDay.morning,
          taken: true,
        );
        await service.logSupplementDose(
          date: date,
          supplementId: 'supp-uuid-1',
          timeOfDay: SupplementTimeOfDay.evening,
          taken: true,
        );

        final logKeys = fakeDb.store.keys
            .where((k) => k.startsWith('charts/$chartId/supplementLogs/'))
            .toList();
        expect(logKeys.length, equals(1));

        final docId = logKeys.first.split('/').last;
        expect(docId, isNot(equals(dateKey)));
        expect(docId.contains('2026'), isFalse);

        final storedKey = await keyStore.readChartKey(chartId);
        final expectedOpaqueId = await PetalCrypto.deriveOpaqueLogId(
          chartKey: storedKey!.key,
          dateKey: dateKey,
        );
        expect(docId, equals(expectedOpaqueId));

        final rawDoc = fakeDb.store[logKeys.first]!;
        expect(EncryptedEnvelope.isEncryptedDocument(rawDoc), isTrue);
        expect(rawDoc.toString(), isNot(contains('2026-09-14')));
        expect(rawDoc.toString(), isNot(contains('supp-uuid-1')));

        final logs = await service.streamDailySupplementLogs().first;
        expect(logs.containsKey(dateKey), isTrue);
        expect(
          logs[dateKey]!.isTaken('supp-uuid-1', SupplementTimeOfDay.morning),
          isTrue,
        );
        expect(
          logs[dateKey]!.isTaken('supp-uuid-1', SupplementTimeOfDay.evening),
          isTrue,
        );

        // Untoggle morning dose in-place on the same HMAC doc.
        await service.logSupplementDose(
          date: date,
          supplementId: 'supp-uuid-1',
          timeOfDay: SupplementTimeOfDay.morning,
          taken: false,
        );
        final updatedLogs = await service.streamDailySupplementLogs().first;
        expect(
          updatedLogs[dateKey]!.isTaken(
            'supp-uuid-1',
            SupplementTimeOfDay.morning,
          ),
          isFalse,
        );
        expect(
          updatedLogs[dateKey]!.isTaken(
            'supp-uuid-1',
            SupplementTimeOfDay.evening,
          ),
          isTrue,
        );
      },
    );
  });

  group('Cache Clearing & Security Lifecycle', () {
    test(
      'signOut, handleChartAccessLost, and deleteChart clear in-memory keys and decrypted cycles',
      () async {
        await service.createChart();
        final chartId = service.currentChartId!;
        await service.startNewCycle(DateTime(2026, 9, 1), ['6C']);
        await service.streamCycles().first;

        expect(service.hasCachedChartKey(chartId), isTrue);
        expect(service.cachedCyclesByChart.containsKey(chartId), isTrue);

        await service.handleChartAccessLost(chartId);
        expect(service.hasCachedChartKey(chartId), isFalse);
        expect(service.cachedCyclesByChart.containsKey(chartId), isFalse);
        expect(await keyStore.readChartKey(chartId), isNull);

        // Re-select and repopulate cache, then sign out.
        service.cachedChartId = chartId;
        await service.streamCycles().first;
        expect(service.hasCachedChartKey(chartId), isTrue);
        expect(service.cachedCyclesByChart.containsKey(chartId), isTrue);

        await service.signOut();
        expect(service.hasCachedChartKey(chartId), isFalse);
        expect(service.cachedCyclesByChart, isEmpty);
      },
    );

    test(
      'deleteChart evicts chart key and cycles from memory and KeyStoreService',
      () async {
        await service.createChart();
        final chartId = service.currentChartId!;
        await service.startNewCycle(DateTime(2026, 9, 1), ['6C']);
        await service.streamCycles().first;

        expect(service.hasCachedChartKey(chartId), isTrue);
        expect(await keyStore.readChartKey(chartId), isNotNull);

        await service.deleteChart(chartId);
        expect(service.hasCachedChartKey(chartId), isFalse);
        expect(service.cachedCyclesByChart.containsKey(chartId), isFalse);
        expect(await keyStore.readChartKey(chartId), isNull);
      },
    );

    test(
      'locking KeyManagerService fails closed on encrypted chart reads and writes',
      () async {
        await service.createChart();
        final chartId = service.currentChartId!;
        await service.startNewCycle(DateTime(2026, 9, 1), ['6C']);

        keyManager.lock();

        final available = await service.streamAvailableCharts().first;
        expect(available.length, equals(1));
        expect(available.first['decryptionError'], isTrue);
        expect(
          available.first['displayTitle'],
          equals('Encrypted Chart (Locked)'),
        );

        expect(await service.streamCycles().first, isEmpty);
        // Locking keys must not unlink the active chart.
        expect(service.currentChartId, equals(chartId));
        expect(
          () => service.startNewCycle(DateTime(2026, 10, 1), ['6C']),
          throwsA(isA<ChartEncryptionException>()),
        );
      },
    );

    test(
      'switching accounts via authStateChanges clears previous user caches',
      () async {
        await service.createChart();
        final chartId = service.currentChartId!;
        await service.startNewCycle(DateTime(2026, 9, 1), ['6C']);
        await service.streamCycles().first;

        expect(service.hasCachedChartKey(chartId), isTrue);

        fakeAuth.currentUser = FakeUser(
          uid: 'user_other',
          email: 'other@example.com',
        );
        await Future<void>.delayed(Duration.zero);

        expect(service.hasCachedChartKey(chartId), isFalse);
        expect(service.cachedCyclesByChart, isEmpty);
      },
    );
  });
}
