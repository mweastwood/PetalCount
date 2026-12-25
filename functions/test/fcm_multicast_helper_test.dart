import 'package:functions/src/interop/firebase_admin.dart';
import 'package:functions/src/reminders.dart';
import 'package:test/test.dart';

import 'test_helpers.dart';

void main() {
  group('fcm_multicast_helper unit tests', () {
    test(
      'fetchUsersInBatches chunks user queries and respects chunkSize',
      () async {
        final mockDb = MockFirestoreDatabase();
        for (var i = 1; i <= 5; i++) {
          mockDb.collection('users').doc('u_$i').docData = {
            'uid': 'u_$i',
            'role': 'wife',
          };
        }

        final users = await fetchUsersInBatches(
          mockDb,
          ['u_1', 'u_2', 'u_3', 'u_4', 'u_5'],
          chunkSize: 2,
        );

        expect(users.keys, containsAll(['u_1', 'u_2', 'u_3', 'u_4', 'u_5']));
        expect(mockDb.getAllCalls.length, equals(3));
        expect(mockDb.getAllCalls[0].length, equals(2));
        expect(mockDb.getAllCalls[1].length, equals(2));
        expect(mockDb.getAllCalls[2].length, equals(1));
      },
    );

    test(
      'buildFcmMulticastPayload includes badge when apnsBadge is provided and omits when null',
      () {
        final withBadge = buildFcmMulticastPayload(
          tokens: ['t1'],
          title: 'Title',
          body: 'Body',
          data: {'type': 'test'},
          androidChannelId: 'channel_1',
          apnsBadge: 1,
        );
        final apsWithBadge =
            ((withBadge['apns'] as Map)['payload'] as Map)['aps'] as Map;
        expect(apsWithBadge['badge'], equals(1));

        final withoutBadge = buildFcmMulticastPayload(
          tokens: ['t1'],
          title: 'Title',
          body: 'Body',
          data: {'type': 'test'},
          androidChannelId: 'channel_2',
        );
        final apsWithoutBadge =
            ((withoutBadge['apns'] as Map)['payload'] as Map)['aps'] as Map;
        expect(apsWithoutBadge.containsKey('badge'), isFalse);
      },
    );

    test(
      'collectInvalidFcmTokens filters only invalid and unregistered token errors',
      () {
        const response = BatchResponse(
          successCount: 1,
          failureCount: 3,
          responses: [
            SendResponse(success: true),
            SendResponse(
              success: false,
              errorCode: 'messaging/invalid-registration-token',
            ),
            SendResponse(
              success: false,
              errorCode: 'messaging/internal-error',
            ),
            SendResponse(
              success: false,
              errorCode: 'messaging/registration-token-not-registered',
            ),
          ],
        );

        final invalid = collectInvalidFcmTokens(
          response,
          ['tok_ok', 'tok_invalid', 'tok_transient', 'tok_unregistered'],
        );
        expect(invalid, equals({'tok_invalid', 'tok_unregistered'}));
      },
    );

    test(
      'buildFcmDataOnlyPayload omits notification block and sets high priority for Android silent wakeups',
      () {
        final payload = buildFcmDataOnlyPayload(
          tokens: ['android_tok_1'],
          data: {
            'type': 'encrypted_chart_update',
            'chartId': 'chart_e2ee',
            'cycleDocId': 'cycle_uuid_1',
          },
        );
        expect(payload.containsKey('notification'), isFalse);
        expect(payload.containsKey('apns'), isFalse);
        expect(payload['tokens'], equals(['android_tok_1']));
        expect(payload['android'], equals({'priority': 'high'}));
        expect(
          payload['data'],
          equals({
            'type': 'encrypted_chart_update',
            'chartId': 'chart_e2ee',
            'cycleDocId': 'cycle_uuid_1',
          }),
        );
      },
    );

    test(
      'isEncryptedOrMigratingChart detects encrypted and migrating charts while returning false for legacy plaintext charts',
      () {
        expect(isEncryptedOrMigratingChart(null), isFalse);
        expect(
          isEncryptedOrMigratingChart({
            'id': 'legacy_1',
            'userIds': ['u1'],
            'emails': ['a@example.com'],
          }),
          isFalse,
        );
        expect(isEncryptedOrMigratingChart({'encryptionVersion': 1}), isTrue);
        expect(
          isEncryptedOrMigratingChart({'encryptionState': 'migrating'}),
          isTrue,
        );
        expect(
          isEncryptedOrMigratingChart({'encryptionState': 'active'}),
          isTrue,
        );
        expect(isEncryptedOrMigratingChart({'keyId': 'k1'}), isTrue);
        expect(
          isEncryptedOrMigratingChart({
            'wrappedKeys': {'u1': {}},
          }),
          isTrue,
        );
        expect(
          isEncryptedOrMigratingChart({'metadataCiphertext': {}}),
          isTrue,
        );
      },
    );

    test(
      'pruneInvalidUserFcmTokens prunes both fcmTokens and androidFcmTokens when present',
      () async {
        final mockDb = MockFirestoreDatabase();
        final userRef = mockDb.collection('users').doc('user_mixed');
        userRef.docData = {
          'fcmTokens': ['android_bad', 'ios_ok', 'ios_bad'],
          'androidFcmTokens': ['android_bad', 'android_ok'],
        };

        await pruneInvalidUserFcmTokens(
          mockDb,
          {
            'user_mixed': ['android_bad', 'ios_ok', 'ios_bad'],
          },
          {'android_bad', 'ios_bad'},
          androidTokensByUserId: {
            'user_mixed': ['android_bad', 'android_ok'],
          },
        );

        expect(userRef.updateCalls.length, equals(1));
        expect(
          userRef.updateCalls.first,
          equals({
            'fcmTokens': FieldValue.arrayRemove(['android_bad', 'ios_bad']),
            'androidFcmTokens': FieldValue.arrayRemove(['android_bad']),
          }),
        );
      },
    );
  });
}
