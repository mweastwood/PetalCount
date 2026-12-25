import 'package:core/core.dart';
import 'package:functions/src/interop/firebase_admin.dart';
import 'package:functions/src/reminders.dart';
import 'package:test/test.dart';

import 'test_helpers.dart';

void main() {
  group('processCollaboratorFertilityNotification', () {
    test(
      'dispatches push notification to partner when a fertile or Peak observation is added and prunes invalid tokens',
      () async {
        final previousCycle = <String, dynamic>{
          'id': '2026-06-01',
          'dailyEntries': <String, dynamic>{},
        };
        final currentCycle = <String, dynamic>{
          'id': '2026-06-01',
          'dailyEntries': {
            '2026-06-15': {
              'date': '2026-06-15',
              'stampType': 'peak',
              'peakDayLabel': 'P',
              'isPeakDay': true,
              'observations': [
                {
                  'id': 'obs_1',
                  'userId': 'user_wife',
                  'userRole': 'wife',
                },
              ],
            },
          },
        };

        final mockDb = MockFirestoreDatabase();
        mockDb.collection('charts').doc('chart_shared').docData = {
          'id': 'chart_shared',
          'userIds': ['user_wife', 'user_husband'],
          'notificationPreferences': {
            'fertilePatternAlerts': true,
            'partnerSupportReminders': true,
          },
        };

        final husbandRef = mockDb.collection('users').doc('user_husband');
        husbandRef.docData = {
          'uid': 'user_husband',
          'role': 'husband',
          'fcmTokens': ['husband_token_1', 'husband_stale_token'],
        };

        final mockMessaging = MockMessagingService(
          onSendEachForMulticast: (_) async => const BatchResponse(
            successCount: 1,
            failureCount: 1,
            responses: [
              SendResponse(success: true),
              SendResponse(
                success: false,
                errorCode: 'messaging/registration-token-not-registered',
              ),
            ],
          ),
        );

        final result = await processCollaboratorFertilityNotification(
          mockDb,
          mockMessaging,
          'chart_shared',
          previousCycle,
          currentCycle,
        );

        expect(result.notificationsDispatched, equals(1));
        expect(result.tokensNotified, equals(1));
        expect(mockMessaging.sentMessages.length, equals(1));
        expect(
          mockMessaging.sentMessages.first['tokens'],
          equals(['husband_token_1', 'husband_stale_token']),
        );
        expect(
          mockMessaging.sentMessages.first['notification'],
          equals({
            'title': 'Peak Day Identified',
            'body':
                'Partner alert: Today is marked as Peak (P) on your shared chart.',
          }),
        );
        expect(husbandRef.updateCalls.length, equals(1));
        expect(
          husbandRef.updateCalls.first,
          equals({
            'fcmTokens': FieldValue.arrayRemove(['husband_stale_token']),
          }),
        );
      },
    );

    test(
      'supports serialized package:core DailyEntry stampType (e.g. WhiteBaby) and NotificationPreferences',
      () async {
        final entry = DailyEntry(
          date: DateTime.utc(2026, 6, 16),
          resolvedVdrsCode: '10K',
          stampType: StampType.whiteBaby,
          observations: [
            Observation(
              id: 'obs_core_1',
              timestamp: DateTime.utc(2026, 6, 16, 12),
              sensation: Sensation.wet,
              stretch: Stretch.stretchy,
              consistencies: const [],
              colors: const [MucusColor.clear],
              bleeding: Bleeding.none,
              userId: 'user_wife',
              userRole: 'wife',
            ),
          ],
          painLevel: 0,
          painTypes: const [],
          comments: '',
        );

        final currentCycle = <String, dynamic>{
          'id': '2026-06-01',
          'dailyEntries': {
            '2026-06-16': entry.toMap(),
          },
        };

        final mockDb = MockFirestoreDatabase();
        mockDb.collection('charts').doc('chart_core').docData = {
          'id': 'chart_core',
          'userIds': ['user_wife', 'user_husband'],
          'notificationPreferences': const NotificationPreferences(
            fertilePatternAlerts: false,
            partnerSupportReminders: true,
          ).toMap(),
        };

        mockDb.collection('users').doc('user_husband').docData = {
          'uid': 'user_husband',
          'role': 'husband',
          'fcmTokens': ['husband_token_core'],
        };

        final mockMessaging = MockMessagingService();
        final result = await processCollaboratorFertilityNotification(
          mockDb,
          mockMessaging,
          'chart_core',
          null,
          currentCycle,
        );

        expect(result.notificationsDispatched, equals(1));
        expect(result.tokensNotified, equals(1));
        expect(
          mockMessaging.sentMessages.first['notification'],
          equals({
            'title': 'Kindness & Support Reminder',
            'body':
                'Your chart is in a fertile phase—a thoughtful gesture or word of encouragement goes a long way today!',
          }),
        );
      },
    );

    test(
      'batch-fetches multiple collaborators via db.getAll in a single round-trip',
      () async {
        final currentCycle = <String, dynamic>{
          'id': '2026-06-01',
          'dailyEntries': {
            '2026-06-15': {
              'date': '2026-06-15',
              'stampType': 'peak',
              'peakDayLabel': 'P',
              'isPeakDay': true,
              'observations': [
                {
                  'id': 'obs_1',
                  'userId': 'user_wife',
                  'userRole': 'wife',
                },
              ],
            },
          },
        };

        final mockDb = MockFirestoreDatabase();
        mockDb.collection('charts').doc('chart_multi_collab').docData = {
          'id': 'chart_multi_collab',
          'userIds': ['user_wife', 'user_husband_1', 'user_husband_2'],
          'notificationPreferences': {
            'fertilePatternAlerts': true,
            'partnerSupportReminders': true,
          },
        };

        mockDb.collection('users').doc('user_husband_1').docData = {
          'uid': 'user_husband_1',
          'role': 'husband',
          'fcmTokens': ['token_h1'],
        };
        mockDb.collection('users').doc('user_husband_2').docData = {
          'uid': 'user_husband_2',
          'role': 'husband',
          'fcmTokens': ['token_h2'],
        };

        final mockMessaging = MockMessagingService();
        final result = await processCollaboratorFertilityNotification(
          mockDb,
          mockMessaging,
          'chart_multi_collab',
          null,
          currentCycle,
        );

        expect(result.notificationsDispatched, equals(2));
        expect(result.tokensNotified, equals(2));
        expect(mockDb.getAllCalls.length, equals(1));
        expect(
          mockDb.getAllCalls.first.map((r) => r.id).toList(),
          equals(['user_husband_1', 'user_husband_2']),
        );
      },
    );

    test(
      'E2EE cycle write sends data-only silent FCM to Android and generic zero-knowledge push to iOS/Web while excluding author and pruning stale tokens',
      () async {
        final previousCycle = <String, dynamic>{
          'encryptionVersion': 1,
          'keyId': 'key_1',
          'nonce': 'aaaaaaaaaaaa',
          'ciphertext': 'old_cipher',
          'lastUpdatedByUid': 'user_wife',
          'updateEventId': 'evt_old',
        };
        final currentCycle = <String, dynamic>{
          'encryptionVersion': 1,
          'keyId': 'key_1',
          'nonce': 'bbbbbbbbbbbb',
          'ciphertext': 'new_cipher',
          'lastUpdatedByUid': 'user_wife',
          'updateEventId': 'evt_new',
        };

        final mockDb = MockFirestoreDatabase();
        mockDb.collection('charts').doc('chart_e2ee').docData = {
          'id': 'chart_e2ee',
          'encryptionVersion': 1,
          'encryptionState': 'active',
          'keyId': 'key_1',
          'userIds': ['user_wife', 'user_husband'],
          'notificationPreferences': {
            'fertilePatternAlerts': true,
            'partnerSupportReminders': false,
          },
        };
        mockDb.collection('users').doc('user_wife').docData = {
          'uid': 'user_wife',
          'fcmTokens': ['wife_android'],
          'androidFcmTokens': ['wife_android'],
        };
        final husbandRef = mockDb.collection('users').doc('user_husband');
        husbandRef.docData = {
          'uid': 'user_husband',
          'role': 'husband',
          'fcmTokens': [
            'husband_android_ok',
            'husband_android_stale',
            'husband_ios_ok'
          ],
          'androidFcmTokens': ['husband_android_ok', 'husband_android_stale'],
        };

        var callIdx = 0;
        final mockMessaging = MockMessagingService(
          onSendEachForMulticast: (msg) async {
            callIdx++;
            if (callIdx == 1) {
              // Android batch: second token stale
              return const BatchResponse(
                successCount: 1,
                failureCount: 1,
                responses: [
                  SendResponse(success: true),
                  SendResponse(
                    success: false,
                    errorCode: 'messaging/registration-token-not-registered',
                  ),
                ],
              );
            }
            return const BatchResponse(
              successCount: 1,
              failureCount: 0,
              responses: [SendResponse(success: true)],
            );
          },
        );

        final result = await processCollaboratorFertilityNotification(
          mockDb,
          mockMessaging,
          'chart_e2ee',
          previousCycle,
          currentCycle,
          cycleIdentifier: 'cycle_uuid_42',
        );

        expect(result.notificationsDispatched, equals(1));
        expect(result.tokensNotified, equals(2));
        expect(mockMessaging.sentMessages.length, equals(2));

        // 1st message: Android data-only silent wakeup (NO notification block, NO health info!)
        final androidMsg = mockMessaging.sentMessages[0];
        expect(
          androidMsg['tokens'],
          equals(['husband_android_ok', 'husband_android_stale']),
        );
        expect(androidMsg.containsKey('notification'), isFalse);
        expect(
          androidMsg['data'],
          equals({
            'type': 'encrypted_chart_update',
            'chartId': 'chart_e2ee',
            'cycleDocId': 'cycle_uuid_42',
            'eventId': 'evt_new',
          }),
        );

        // 2nd message: iOS / Web generic zero-knowledge notification
        final genericMsg = mockMessaging.sentMessages[1];
        expect(genericMsg['tokens'], equals(['husband_ios_ok']));
        expect(
          genericMsg['notification'],
          equals({
            'title': 'PetalCount',
            'body': 'Your partner updated the chart',
          }),
        );
        expect(
          genericMsg['data'],
          equals({
            'type': 'encrypted_chart_update',
            'chartId': 'chart_e2ee',
            'cycleDocId': 'cycle_uuid_42',
            'eventId': 'evt_new',
          }),
        );

        // Stale Android token pruned from BOTH fcmTokens and androidFcmTokens
        expect(husbandRef.updateCalls.length, equals(1));
        expect(
          husbandRef.updateCalls.first,
          equals({
            'fcmTokens': FieldValue.arrayRemove(['husband_android_stale']),
            'androidFcmTokens':
                FieldValue.arrayRemove(['husband_android_stale']),
          }),
        );
      },
    );

    test(
      'E2EE cycle write suppresses notifications during key rotation (no/unchanged updateEventId), migration, or disabled preferences',
      () async {
        final mockDb = MockFirestoreDatabase();
        mockDb.collection('charts').doc('chart_e2ee').docData = {
          'id': 'chart_e2ee',
          'encryptionVersion': 1,
          'encryptionState': 'active',
          'userIds': ['user_wife', 'user_husband'],
          'notificationPreferences': {
            'fertilePatternAlerts': true,
            'partnerSupportReminders': true,
          },
        };
        mockDb.collection('users').doc('user_husband').docData = {
          'uid': 'user_husband',
          'fcmTokens': ['husband_tok'],
        };

        final mockMessaging = MockMessagingService();

        // 1. Key rotation / non-observation write (no updateEventId) -> 0 notifications.
        var res = await processCollaboratorFertilityNotification(
          mockDb,
          mockMessaging,
          'chart_e2ee',
          {
            'encryptionVersion': 1,
            'keyId': 'k1',
            'nonce': 'n1',
            'ciphertext': 'c1'
          },
          {
            'encryptionVersion': 1,
            'keyId': 'k2',
            'nonce': 'n2',
            'ciphertext': 'c2'
          },
          cycleIdentifier: 'cycle_uuid_1',
        );
        expect(res.notificationsDispatched, equals(0));
        expect(mockMessaging.sentMessages, isEmpty);

        // 2. Unchanged updateEventId -> 0 notifications.
        res = await processCollaboratorFertilityNotification(
          mockDb,
          mockMessaging,
          'chart_e2ee',
          {
            'encryptionVersion': 1,
            'keyId': 'k1',
            'nonce': 'n1',
            'ciphertext': 'c1',
            'updateEventId': 'same_evt',
          },
          {
            'encryptionVersion': 1,
            'keyId': 'k1',
            'nonce': 'n2',
            'ciphertext': 'c2',
            'updateEventId': 'same_evt',
          },
          cycleIdentifier: 'cycle_uuid_1',
        );
        expect(res.notificationsDispatched, equals(0));

        // 3. Migrating chart -> 0 notifications even with new updateEventId.
        mockDb
            .collection('charts')
            .doc('chart_e2ee')
            .docData!['encryptionState'] = 'migrating';
        res = await processCollaboratorFertilityNotification(
          mockDb,
          mockMessaging,
          'chart_e2ee',
          null,
          {
            'encryptionVersion': 1,
            'keyId': 'k1',
            'nonce': 'n1',
            'ciphertext': 'c1',
            'lastUpdatedByUid': 'user_wife',
            'updateEventId': 'evt_mig',
          },
          cycleIdentifier: 'cycle_uuid_1',
        );
        expect(res.notificationsDispatched, equals(0));

        // 4. Both alert preferences disabled -> 0 notifications.
        mockDb
            .collection('charts')
            .doc('chart_e2ee')
            .docData!['encryptionState'] = 'active';
        mockDb
            .collection('charts')
            .doc('chart_e2ee')
            .docData!['notificationPreferences'] = {
          'fertilePatternAlerts': false,
          'partnerSupportReminders': false,
        };
        res = await processCollaboratorFertilityNotification(
          mockDb,
          mockMessaging,
          'chart_e2ee',
          null,
          {
            'encryptionVersion': 1,
            'keyId': 'k1',
            'nonce': 'n1',
            'ciphertext': 'c1',
            'lastUpdatedByUid': 'user_wife',
            'updateEventId': 'evt_disabled',
          },
          cycleIdentifier: 'cycle_uuid_1',
        );
        expect(res.notificationsDispatched, equals(0));
        expect(mockMessaging.sentMessages, isEmpty);

        // 5. Missing, blank, or non-member lastUpdatedByUid -> fails closed (0 notifications)
        // so solo or shared authors are never notified of their own writes.
        mockDb
            .collection('charts')
            .doc('chart_e2ee')
            .docData!['notificationPreferences'] = {
          'fertilePatternAlerts': true,
          'partnerSupportReminders': true,
        };
        for (final badAuthor in [null, '', '   ', 'outsider_uid']) {
          res = await processCollaboratorFertilityNotification(
            mockDb,
            mockMessaging,
            'chart_e2ee',
            null,
            {
              'encryptionVersion': 1,
              'keyId': 'k1',
              'nonce': 'n1',
              'ciphertext': 'c1',
              if (badAuthor != null) 'lastUpdatedByUid': badAuthor,
              'updateEventId': 'evt_bad_author_${badAuthor ?? 'null'}',
            },
            cycleIdentifier: 'cycle_uuid_1',
          );
          expect(res.notificationsDispatched, equals(0));
        }
        expect(mockMessaging.sentMessages, isEmpty);
      },
    );
  });
}
