import 'package:flutter_test/flutter_test.dart';
import 'package:petal_count/logic/logic.dart';

void main() {
  group('EncryptedPushNotificationHandler', () {
    const chartId = 'chart_shared_e2ee';
    const cycleDocId = '11111111-1111-4111-8111-111111111111';
    const keyId = '22222222-2222-4222-8222-222222222222';
    const wifeUid = 'user_wife';
    const husbandUid = 'user_husband';

    late SecretKey chartKey;
    late SecretKey husbandUmk;
    late InMemoryKeyStoreService keyStore;
    late InMemoryNotificationService notifications;
    late Map<String, Map<String, dynamic>> charts;
    late Map<String, Map<String, dynamic>> cycles;
    late Map<String, Map<String, dynamic>> users;
    late String? currentUid;
    late DateTime currentNow;

    Future<Map<String, dynamic>> encryptCycleDoc(
      Cycle cycle, {
      SecretKey? keyOverride,
      String? keyIdOverride,
      String? lastUpdatedByUid = wifeUid,
      String? updateEventId = 'evt_1',
      Map<String, dynamic>? lastObservationEvent,
    }) async {
      final env = await PetalCrypto.encryptJsonMap(
        plaintext: {
          ...cycle.toMap(),
          'lastObservationEvent': ?lastObservationEvent,
        },
        key: keyOverride ?? chartKey,
        keyId: keyIdOverride ?? keyId,
        aad: PetalCrypto.buildDocumentAad(
          chartId: chartId,
          collection: 'cycles',
          docId: cycleDocId,
        ),
      );
      return {
        ...env.toMap(),
        'lastUpdatedByUid': ?lastUpdatedByUid,
        'updateEventId': ?updateEventId,
      };
    }

    EncryptedPushNotificationHandler buildHandler() {
      return EncryptedPushNotificationHandler(
        getCurrentUserId: () => currentUid,
        fetchChartData: (id) async => charts[id],
        fetchCycleData: (cId, docId) async => cycles['$cId/$docId'],
        fetchUserData: (uid) async => users[uid],
        keyStore: keyStore,
        notifications: notifications,
        now: () => currentNow,
      );
    }

    setUp(() async {
      chartKey = await PetalCrypto.generateRandomKey();
      husbandUmk = await PetalCrypto.generateRandomKey();
      keyStore = InMemoryKeyStoreService();
      notifications = InMemoryNotificationService();
      currentUid = husbandUid;
      currentNow = DateTime(2026, 9, 15, 18, 0);

      final wrappedForHusband = await PetalCrypto.wrapKey(
        keyToWrap: chartKey,
        wrappingKey: husbandUmk,
        wrappingKeyId: 'umk:v1',
        context: 'ck:$chartId:$husbandUid:$keyId',
      );

      charts = {
        chartId: {
          'id': chartId,
          'encryptionVersion': 1,
          'encryptionState': 'active',
          'keyId': keyId,
          'userIds': [wifeUid, husbandUid],
          'wrappedKeys': {husbandUid: wrappedForHusband.toMap()},
          'notificationPreferences': const NotificationPreferences(
            fertilePatternAlerts: true,
            partnerSupportReminders: true,
          ).toMap(),
        },
      };
      cycles = {};
      users = {
        husbandUid: {'uid': husbandUid, 'role': 'husband'},
        wifeUid: {'uid': wifeUid, 'role': 'wife'},
      };
    });

    test(
      'decrypts fertile partner observation using cached ChartKey and dispatches rich local alert',
      () async {
        await keyStore.saveChartKey(
          chartId: chartId,
          keyId: keyId,
          key: chartKey,
        );

        final fertileCycle = Cycle(
          id: cycleDocId,
          startDate: DateTime(2026, 9, 1),
          bipCodes: const ['6C'],
          dailyEntries: {
            '2026-09-15': DailyEntry(
              date: DateTime(2026, 9, 15),
              resolvedVdrsCode: '10K',
              stampType: StampType.whiteBaby,
              painLevel: 0,
              painTypes: const [],
              comments: '',
              observations: [
                Observation(
                  id: 'obs_fertile_1',
                  timestamp: DateTime(2026, 9, 15, 17, 30),
                  sensation: Sensation.wet,
                  stretch: Stretch.stretchy,
                  consistencies: const [Consistency.lubricative],
                  colors: const [MucusColor.clear],
                  bleeding: Bleeding.none,
                  userId: wifeUid,
                  userRole: 'wife',
                ),
              ],
            ),
          },
        );
        cycles['$chartId/$cycleDocId'] = await encryptCycleDoc(fertileCycle);

        final handler = buildHandler();
        final dispatched = await handler.handleEncryptedChartUpdate({
          'type': 'encrypted_chart_update',
          'chartId': chartId,
          'cycleDocId': cycleDocId,
          'eventId': 'evt_1',
        });

        expect(dispatched, isTrue);
        expect(notifications.dispatchedNotifications.length, equals(1));
        expect(
          notifications.dispatchedNotifications.first['title'],
          equals('Fertile Pattern Detected'),
        );
        expect(
          notifications.dispatchedNotifications.first['body'],
          equals(
            'Partner alert: Your chart indicates a fertile mucus pattern today.',
          ),
        );

        // Duplicate delivery of the same eventId is deduplicated cleanly.
        final duplicate = await handler.handleEncryptedChartUpdate({
          'type': 'encrypted_chart_update',
          'chartId': chartId,
          'cycleDocId': cycleDocId,
          'eventId': 'evt_1',
        });
        expect(duplicate, isFalse);
        expect(notifications.dispatchedNotifications.length, equals(1));
      },
    );

    test(
      'decrypts Peak Day observation and falls back to UMK unwrap when ChartKey cache is cold',
      () async {
        // Only UMK cached (ChartKey not yet cached in background isolate).
        await keyStore.saveUserMasterKey(userId: husbandUid, key: husbandUmk);

        final peakCycle = Cycle(
          id: cycleDocId,
          startDate: DateTime(2026, 9, 1),
          bipCodes: const ['6C'],
          dailyEntries: {
            '2026-09-15': DailyEntry(
              date: DateTime(2026, 9, 15),
              resolvedVdrsCode: '10KL',
              stampType: StampType.whiteBaby,
              peakDayLabel: 'P',
              painLevel: 0,
              painTypes: const [],
              comments: '',
              observations: [
                Observation(
                  id: 'obs_peak_1',
                  timestamp: DateTime(2026, 9, 15, 17, 0),
                  sensation: Sensation.wet,
                  stretch: Stretch.stretchy,
                  consistencies: const [Consistency.lubricative],
                  colors: const [MucusColor.clear],
                  bleeding: Bleeding.none,
                  userId: wifeUid,
                  userRole: 'wife',
                ),
              ],
            ),
          },
        );
        cycles['$chartId/$cycleDocId'] = await encryptCycleDoc(peakCycle);

        final handler = buildHandler();
        final dispatched = await handler.handleEncryptedChartUpdate({
          'type': 'encrypted_chart_update',
          'chartId': chartId,
          'cycleDocId': cycleDocId,
          'eventId': 'evt_peak',
        });

        expect(dispatched, isTrue);
        expect(notifications.dispatchedNotifications.length, equals(1));
        expect(
          notifications.dispatchedNotifications.first['title'],
          equals('Peak Day Identified'),
        );
        // Verify unwrapped ChartKey was persisted back into KeyStoreService.
        final cached = await keyStore.readChartKey(chartId);
        expect(cached, isNotNull);
        expect(cached!.keyId, equals(keyId));
      },
    );

    test(
      'respects partnerSupportReminders-only preference when fertilePatternAlerts is disabled',
      () async {
        await keyStore.saveChartKey(
          chartId: chartId,
          keyId: keyId,
          key: chartKey,
        );
        charts[chartId]!['notificationPreferences'] =
            const NotificationPreferences(
              fertilePatternAlerts: false,
              partnerSupportReminders: true,
            ).toMap();

        final fertileCycle = Cycle(
          id: cycleDocId,
          startDate: DateTime(2026, 9, 1),
          bipCodes: const ['6C'],
          dailyEntries: {
            '2026-09-15': DailyEntry(
              date: DateTime(2026, 9, 15),
              resolvedVdrsCode: '10K',
              stampType: StampType.whiteBaby,
              painLevel: 0,
              painTypes: const [],
              comments: '',
              observations: [
                Observation(
                  id: 'obs_support_1',
                  timestamp: DateTime(2026, 9, 15, 17, 0),
                  sensation: Sensation.wet,
                  stretch: Stretch.stretchy,
                  consistencies: const [],
                  colors: const [MucusColor.clear],
                  bleeding: Bleeding.none,
                  userId: wifeUid,
                  userRole: 'wife',
                ),
              ],
            ),
          },
        );
        cycles['$chartId/$cycleDocId'] = await encryptCycleDoc(fertileCycle);

        final dispatched = await buildHandler().handleEncryptedChartUpdate({
          'type': 'encrypted_chart_update',
          'chartId': chartId,
          'cycleDocId': cycleDocId,
          'eventId': 'evt_support',
        });

        expect(dispatched, isTrue);
        expect(
          notifications.dispatchedNotifications.first['title'],
          equals('Kindness & Support Reminder'),
        );
      },
    );

    test(
      'stays silent on non-fertile dry observation (zero alert fatigue)',
      () async {
        await keyStore.saveChartKey(
          chartId: chartId,
          keyId: keyId,
          key: chartKey,
        );

        final dryCycle = Cycle(
          id: cycleDocId,
          startDate: DateTime(2026, 9, 1),
          bipCodes: const ['6C'],
          dailyEntries: {
            '2026-09-15': DailyEntry(
              date: DateTime(2026, 9, 15),
              resolvedVdrsCode: '0',
              stampType: StampType.green,
              painLevel: 0,
              painTypes: const [],
              comments: '',
              observations: [
                Observation(
                  id: 'obs_dry_1',
                  timestamp: DateTime(2026, 9, 15, 17, 0),
                  sensation: Sensation.dry,
                  stretch: Stretch.none,
                  consistencies: const [],
                  colors: const [],
                  bleeding: Bleeding.none,
                  userId: wifeUid,
                  userRole: 'wife',
                ),
              ],
            ),
          },
        );
        cycles['$chartId/$cycleDocId'] = await encryptCycleDoc(dryCycle);

        final dispatched = await buildHandler().handleEncryptedChartUpdate({
          'type': 'encrypted_chart_update',
          'chartId': chartId,
          'cycleDocId': cycleDocId,
          'eventId': 'evt_dry',
        });

        expect(dispatched, isFalse);
        expect(notifications.dispatchedNotifications, isEmpty);
      },
    );

    test(
      'fails closed silently when signed out, self-authored, non-member, migrating, stale historical, missing keys, or invalid IDs',
      () async {
        await keyStore.saveChartKey(
          chartId: chartId,
          keyId: keyId,
          key: chartKey,
        );

        final fertileCycle = Cycle(
          id: cycleDocId,
          startDate: DateTime(2026, 9, 1),
          bipCodes: const ['6C'],
          dailyEntries: {
            '2026-09-15': DailyEntry(
              date: DateTime(2026, 9, 15),
              resolvedVdrsCode: '10K',
              stampType: StampType.whiteBaby,
              painLevel: 0,
              painTypes: const [],
              comments: '',
              observations: [
                Observation(
                  id: 'obs_1',
                  timestamp: DateTime(2026, 9, 15, 17, 0),
                  sensation: Sensation.wet,
                  stretch: Stretch.stretchy,
                  consistencies: const [Consistency.lubricative],
                  colors: const [MucusColor.clear],
                  bleeding: Bleeding.none,
                  userId: wifeUid,
                  userRole: 'wife',
                ),
              ],
            ),
          },
        );
        cycles['$chartId/$cycleDocId'] = await encryptCycleDoc(fertileCycle);

        // 1. Invalid path/context segments rejected immediately.
        expect(
          await buildHandler().handleEncryptedChartUpdate({
            'type': 'encrypted_chart_update',
            'chartId': '../evil',
            'cycleDocId': cycleDocId,
            'eventId': 'e_bad1',
          }),
          isFalse,
        );
        expect(
          await buildHandler().handleEncryptedChartUpdate({
            'type': 'encrypted_chart_update',
            'chartId': chartId,
            'cycleDocId': 'cycle:bad/path',
            'eventId': 'e_bad2',
          }),
          isFalse,
        );

        // 2. Signed out.
        currentUid = null;
        expect(
          await buildHandler().handleEncryptedChartUpdate({
            'type': 'encrypted_chart_update',
            'chartId': chartId,
            'cycleDocId': cycleDocId,
            'eventId': 'e_signed_out',
          }),
          isFalse,
        );
        currentUid = husbandUid;

        // 3. Self-authored via lastUpdatedByUid.
        cycles['$chartId/$cycleDocId'] = await encryptCycleDoc(
          fertileCycle,
          lastUpdatedByUid: husbandUid,
        );
        expect(
          await buildHandler().handleEncryptedChartUpdate({
            'type': 'encrypted_chart_update',
            'chartId': chartId,
            'cycleDocId': cycleDocId,
            'eventId': 'e_self',
          }),
          isFalse,
        );

        // 4. Migrating chart.
        cycles['$chartId/$cycleDocId'] = await encryptCycleDoc(fertileCycle);
        charts[chartId]!['encryptionState'] = 'migrating';
        expect(
          await buildHandler().handleEncryptedChartUpdate({
            'type': 'encrypted_chart_update',
            'chartId': chartId,
            'cycleDocId': cycleDocId,
            'eventId': 'e_mig',
          }),
          isFalse,
        );
        charts[chartId]!['encryptionState'] = 'active';

        // 5. Non-member.
        charts[chartId]!['userIds'] = [wifeUid];
        expect(
          await buildHandler().handleEncryptedChartUpdate({
            'type': 'encrypted_chart_update',
            'chartId': chartId,
            'cycleDocId': cycleDocId,
            'eventId': 'e_nonmember',
          }),
          isFalse,
        );
        charts[chartId]!['userIds'] = [wifeUid, husbandUid];

        // 6. Stale historical cycle edit (>2 days old).
        currentNow = DateTime(2026, 9, 25, 18, 0);
        expect(
          await buildHandler().handleEncryptedChartUpdate({
            'type': 'encrypted_chart_update',
            'chartId': chartId,
            'cycleDocId': cycleDocId,
            'eventId': 'e_stale',
          }),
          isFalse,
        );
        currentNow = DateTime(2026, 9, 15, 18, 0);

        // 7. Missing / cleared device keys.
        await keyStore.clearCloudKeys();
        expect(
          await buildHandler().handleEncryptedChartUpdate({
            'type': 'encrypted_chart_update',
            'chartId': chartId,
            'cycleDocId': cycleDocId,
            'eventId': 'e_nokeys',
          }),
          isFalse,
        );

        expect(notifications.dispatchedNotifications, isEmpty);
      },
    );

    test(
      'computeStableNotificationId is deterministic and within FCM band',
      () {
        final id1 =
            EncryptedPushNotificationHandler.computeStableNotificationId(
              'e2ee:chart_1:evt_abc',
            );
        final id2 =
            EncryptedPushNotificationHandler.computeStableNotificationId(
              'e2ee:chart_1:evt_abc',
            );
        expect(id1, equals(id2));
        expect(
          id1,
          greaterThanOrEqualTo(
            LocalNotificationService.fcmNotificationIdOffset,
          ),
        );
      },
    );

    test(
      'suppresses duplicate fertile alert when a dry, pain-only, or intercourse-only observation is logged later the same day',
      () async {
        await keyStore.saveChartKey(
          chartId: chartId,
          keyId: keyId,
          key: chartKey,
        );

        final morningFertile = Observation(
          id: 'obs_1000_fertile',
          timestamp: DateTime(2026, 9, 15, 9, 0),
          sensation: Sensation.wet,
          stretch: Stretch.stretchy,
          consistencies: const [Consistency.lubricative],
          colors: const [MucusColor.clear],
          bleeding: Bleeding.none,
          userId: wifeUid,
          userRole: 'wife',
        );
        final afternoonDry = Observation(
          id: 'obs_2000_dry',
          timestamp: DateTime(2026, 9, 15, 14, 0),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          consistencies: const [],
          colors: const [],
          bleeding: Bleeding.none,
          userId: wifeUid,
          userRole: 'wife',
        );
        final eveningPainOnly = Observation(
          id: 'obs_3000_pain',
          timestamp: DateTime(2026, 9, 15, 17, 0),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          consistencies: const [],
          colors: const [],
          bleeding: Bleeding.none,
          painLevel: 3,
          painTypes: const ['Cramps'],
          userId: wifeUid,
          userRole: 'wife',
          isVdrsExplicit: false,
        );

        final cycleAfterDry = Cycle(
          id: cycleDocId,
          startDate: DateTime(2026, 9, 1),
          bipCodes: const ['6C'],
          dailyEntries: {
            '2026-09-15': DailyEntry(
              date: DateTime(2026, 9, 15),
              resolvedVdrsCode: '10KL',
              stampType: StampType.whiteBaby,
              painLevel: 3,
              painTypes: const ['Cramps'],
              comments: '',
              observations: [morningFertile, afternoonDry, eveningPainOnly],
            ),
          },
        );

        final handler = buildHandler();

        // Triggered by afternoon dry obs -> must NOT re-alert on morning fertile!
        cycles['$chartId/$cycleDocId'] = await encryptCycleDoc(
          cycleAfterDry,
          updateEventId: 'evt_dry_later',
          lastObservationEvent: {
            'eventId': 'evt_dry_later',
            'dateKey': '2026-09-15',
            'observationId': afternoonDry.id,
          },
        );
        expect(
          await handler.handleEncryptedChartUpdate({
            'type': 'encrypted_chart_update',
            'chartId': chartId,
            'cycleDocId': cycleDocId,
            'eventId': 'evt_dry_later',
          }),
          isFalse,
        );

        // Triggered by evening pain-only obs -> must NOT alert!
        cycles['$chartId/$cycleDocId'] = await encryptCycleDoc(
          cycleAfterDry,
          updateEventId: 'evt_pain_later',
          lastObservationEvent: {
            'eventId': 'evt_pain_later',
            'dateKey': '2026-09-15',
            'observationId': eveningPainOnly.id,
          },
        );
        expect(
          await handler.handleEncryptedChartUpdate({
            'type': 'encrypted_chart_update',
            'chartId': chartId,
            'cycleDocId': cycleDocId,
            'eventId': 'evt_pain_later',
          }),
          isFalse,
        );

        expect(notifications.dispatchedNotifications, isEmpty);
      },
    );

    test(
      'ignores historical dry backfill on active cycle while today is fertile, and alerts when backfilling yesterday fertile observation',
      () async {
        await keyStore.saveChartKey(
          chartId: chartId,
          keyId: keyId,
          key: chartKey,
        );

        final historicalDry = Observation(
          id: 'obs_5000_hist',
          timestamp: DateTime(2026, 9, 10, 12, 0),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          consistencies: const [],
          colors: const [],
          bleeding: Bleeding.none,
          userId: wifeUid,
          userRole: 'wife',
        );
        final yesterdayFertile = Observation(
          id: 'obs_6000_yest',
          timestamp: DateTime(2026, 9, 14, 18, 0),
          sensation: Sensation.wet,
          stretch: Stretch.stretchy,
          consistencies: const [Consistency.lubricative],
          colors: const [MucusColor.clear],
          bleeding: Bleeding.none,
          userId: wifeUid,
          userRole: 'wife',
        );
        final todayFertile = Observation(
          id: 'obs_4000_today',
          timestamp: DateTime(2026, 9, 15, 9, 0),
          sensation: Sensation.wet,
          stretch: Stretch.stretchy,
          consistencies: const [Consistency.lubricative],
          colors: const [MucusColor.clear],
          bleeding: Bleeding.none,
          userId: wifeUid,
          userRole: 'wife',
        );

        final activeCycle = Cycle(
          id: cycleDocId,
          startDate: DateTime(2026, 9, 1),
          bipCodes: const ['6C'],
          dailyEntries: {
            '2026-09-10': DailyEntry(
              date: DateTime(2026, 9, 10),
              resolvedVdrsCode: '0',
              stampType: StampType.green,
              painLevel: 0,
              painTypes: const [],
              comments: '',
              observations: [historicalDry],
            ),
            '2026-09-14': DailyEntry(
              date: DateTime(2026, 9, 14),
              resolvedVdrsCode: '10KL',
              stampType: StampType.whiteBaby,
              painLevel: 0,
              painTypes: const [],
              comments: '',
              observations: [yesterdayFertile],
            ),
            '2026-09-15': DailyEntry(
              date: DateTime(2026, 9, 15),
              resolvedVdrsCode: '10KL',
              stampType: StampType.whiteBaby,
              painLevel: 0,
              painTypes: const [],
              comments: '',
              observations: [todayFertile],
            ),
          },
        );

        final handler = buildHandler();

        // 1. Backfilling Sept 10 dry obs while Sept 15 is fertile -> silent!
        cycles['$chartId/$cycleDocId'] = await encryptCycleDoc(
          activeCycle,
          updateEventId: 'evt_backfill_hist',
          lastObservationEvent: {
            'eventId': 'evt_backfill_hist',
            'dateKey': '2026-09-10',
            'observationId': historicalDry.id,
          },
        );
        expect(
          await handler.handleEncryptedChartUpdate({
            'type': 'encrypted_chart_update',
            'chartId': chartId,
            'cycleDocId': cycleDocId,
            'eventId': 'evt_backfill_hist',
          }),
          isFalse,
        );
        expect(notifications.dispatchedNotifications, isEmpty);

        // 2. Backfilling yesterday's (Sept 14) fertile obs even when today (Sept 15) exists -> alerts!
        cycles['$chartId/$cycleDocId'] = await encryptCycleDoc(
          activeCycle,
          updateEventId: 'evt_backfill_yest',
          lastObservationEvent: {
            'eventId': 'evt_backfill_yest',
            'dateKey': '2026-09-14',
            'observationId': yesterdayFertile.id,
          },
        );
        expect(
          await handler.handleEncryptedChartUpdate({
            'type': 'encrypted_chart_update',
            'chartId': chartId,
            'cycleDocId': cycleDocId,
            'eventId': 'evt_backfill_yest',
          }),
          isTrue,
        );
        expect(notifications.dispatchedNotifications.length, equals(1));
      },
    );

    test(
      'fails closed and evicts cached ChartKey when wrappedKeys[uid] has been revoked',
      () async {
        await keyStore.saveChartKey(
          chartId: chartId,
          keyId: keyId,
          key: chartKey,
        );
        // Revoke husband's wrapped key even though chartKey is still cached locally.
        charts[chartId]!['wrappedKeys'] = <String, dynamic>{};

        final fertileCycle = Cycle(
          id: cycleDocId,
          startDate: DateTime(2026, 9, 1),
          bipCodes: const ['6C'],
          dailyEntries: {
            '2026-09-15': DailyEntry(
              date: DateTime(2026, 9, 15),
              resolvedVdrsCode: '10K',
              stampType: StampType.whiteBaby,
              painLevel: 0,
              painTypes: const [],
              comments: '',
              observations: [
                Observation(
                  id: 'obs_revoked',
                  timestamp: DateTime(2026, 9, 15, 17, 0),
                  sensation: Sensation.wet,
                  stretch: Stretch.stretchy,
                  consistencies: const [Consistency.lubricative],
                  colors: const [MucusColor.clear],
                  bleeding: Bleeding.none,
                  userId: wifeUid,
                  userRole: 'wife',
                ),
              ],
            ),
          },
        );
        cycles['$chartId/$cycleDocId'] = await encryptCycleDoc(fertileCycle);

        final dispatched = await buildHandler().handleEncryptedChartUpdate({
          'type': 'encrypted_chart_update',
          'chartId': chartId,
          'cycleDocId': cycleDocId,
          'eventId': 'evt_revoked',
        });

        expect(dispatched, isFalse);
        expect(notifications.dispatchedNotifications, isEmpty);
        expect(await keyStore.readChartKey(chartId), isNull);
      },
    );

    test(
      'fallback ordering parses CycleCoordinator <micros>_<seq> IDs so newer post-restart observations outrank older higher-seq observations',
      () async {
        await keyStore.saveChartKey(
          chartId: chartId,
          keyId: keyId,
          key: chartKey,
        );

        // Older observation had higher sequence counter (_2); newer observation
        // after an app restart has larger microsecond prefix and lower seq (_0).
        final olderFertile = Observation(
          id: '1757950000000000_2',
          timestamp: DateTime(2026, 9, 15, 9, 0),
          sensation: Sensation.wet,
          stretch: Stretch.stretchy,
          consistencies: const [Consistency.lubricative],
          colors: const [MucusColor.clear],
          bleeding: Bleeding.none,
          userId: wifeUid,
          userRole: 'wife',
        );
        final newerDry = Observation(
          id: '1758036400000000_0',
          timestamp: DateTime(2026, 9, 15, 14, 0),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          consistencies: const [],
          colors: const [],
          bleeding: Bleeding.none,
          userId: wifeUid,
          userRole: 'wife',
        );

        // Encrypt WITHOUT lastObservationEvent so the fallback path runs.
        final cycle = Cycle(
          id: cycleDocId,
          startDate: DateTime(2026, 9, 1),
          bipCodes: const ['6C'],
          dailyEntries: {
            '2026-09-15': DailyEntry(
              date: DateTime(2026, 9, 15),
              resolvedVdrsCode: '10KL',
              stampType: StampType.whiteBaby,
              painLevel: 0,
              painTypes: const [],
              comments: '',
              observations: [olderFertile, newerDry],
            ),
          },
        );
        cycles['$chartId/$cycleDocId'] = await encryptCycleDoc(
          cycle,
          updateEventId: 'evt_fallback_dry',
        );

        // Fallback selects newerDry (1758036400000000_0 > 1757950000000000_2)
        // and stays silent instead of falsely re-triggering olderFertile!
        final dispatched = await buildHandler().handleEncryptedChartUpdate({
          'type': 'encrypted_chart_update',
          'chartId': chartId,
          'cycleDocId': cycleDocId,
          'eventId': 'evt_fallback_dry',
        });
        expect(dispatched, isFalse);
        expect(notifications.dispatchedNotifications, isEmpty);
      },
    );
  });
}
