import 'package:core/core.dart';

import '../interop/firebase_admin.dart';
import 'fcm_multicast_helper.dart';
import 'reminder_models.dart';

/// Handles collaborator push notifications for an end-to-end encrypted cycle
/// document without inspecting any plaintext health data.
///
/// - Skips writes without a new `updateEventId` (preventing notification spam
///   during `rotateChartKey`, migration, or non-observation edits).
/// - Sends a high-priority data-only silent FCM (`encrypted_chart_update`) to
///   Android tokens so the device wakes and decrypts locally.
/// - Sends a generic zero-knowledge push notification (`PetalCount`:
///   `"Your partner updated the chart"`) to iOS / Web / legacy tokens.
Future<CollaboratorNotificationResult> _processEncryptedCycleNotification({
  required FirestoreDatabase database,
  required MessagingService messaging,
  required String chartIdentifier,
  required String? cycleIdentifier,
  required Map<String, dynamic>? previousCycleData,
  required Map<String, dynamic> currentCycleData,
}) async {
  final currentUpdateEventId =
      (currentCycleData['updateEventId'] as String?)?.trim() ?? '';
  final previousUpdateEventId =
      (previousCycleData?['updateEventId'] as String?)?.trim() ?? '';
  if (currentUpdateEventId.isEmpty ||
      currentUpdateEventId == previousUpdateEventId) {
    return const CollaboratorNotificationResult(
      notificationsDispatched: 0,
      tokensNotified: 0,
    );
  }

  final chartSnapshot =
      await database.collection('charts').doc(chartIdentifier).get();
  if (!chartSnapshot.exists) {
    return const CollaboratorNotificationResult(
      notificationsDispatched: 0,
      tokensNotified: 0,
    );
  }

  final chartData = chartSnapshot.data() ?? <String, dynamic>{};
  if (chartData['encryptionState'] == 'migrating') {
    return const CollaboratorNotificationResult(
      notificationsDispatched: 0,
      tokensNotified: 0,
    );
  }

  final rawPrefs = chartData['notificationPreferences'];
  final preferences = NotificationPreferences.fromMap(
    rawPrefs is Map ? Map<String, dynamic>.from(rawPrefs) : null,
  );
  if (!preferences.fertilePatternAlerts &&
      !preferences.partnerSupportReminders) {
    return const CollaboratorNotificationResult(
      notificationsDispatched: 0,
      tokensNotified: 0,
    );
  }

  final rawAuthor = currentCycleData['lastUpdatedByUid'];
  final authorUserIdentifier =
      rawAuthor is String && rawAuthor.trim().isNotEmpty
          ? rawAuthor.trim()
          : null;

  final chartUserIds = extractStringList(chartData['userIds']);
  if (authorUserIdentifier == null ||
      !chartUserIds.contains(authorUserIdentifier)) {
    return const CollaboratorNotificationResult(
      notificationsDispatched: 0,
      tokensNotified: 0,
    );
  }

  final collaboratorUserIdentifiers =
      chartUserIds.where((userId) => userId != authorUserIdentifier).toList();
  if (collaboratorUserIdentifiers.isEmpty) {
    return const CollaboratorNotificationResult(
      notificationsDispatched: 0,
      tokensNotified: 0,
    );
  }

  final collaboratorUsers = await fetchUsersInBatches(
    database,
    collaboratorUserIdentifiers,
  );

  final effectiveCycleDocId = (cycleIdentifier ?? '').trim();
  final payloadData = <String, String>{
    'type': 'encrypted_chart_update',
    'chartId': chartIdentifier,
    if (effectiveCycleDocId.isNotEmpty) 'cycleDocId': effectiveCycleDocId,
    'eventId': currentUpdateEventId,
  };
  final genericMessage =
      CycleNotificationFormatter.encryptedChartUpdatePushMessage();

  var notificationsDispatched = 0;
  var tokensNotified = 0;

  for (final collaboratorIdentifier in collaboratorUserIdentifiers) {
    final userData = collaboratorUsers[collaboratorIdentifier];
    if (userData == null) {
      continue;
    }

    final allRecipientTokens =
        extractStringList(userData['fcmTokens']).toSet().toList();
    if (allRecipientTokens.isEmpty) {
      continue;
    }

    final androidTokenList = extractStringList(userData['androidFcmTokens']);
    final androidTokenSet = androidTokenList.toSet();
    final androidTokens =
        allRecipientTokens.where(androidTokenSet.contains).toList();
    final genericTokens = allRecipientTokens
        .where((token) => !androidTokenSet.contains(token))
        .toList();

    var userSuccessCount = 0;
    final invalidForUser = <String>{};

    if (androidTokens.isNotEmpty) {
      final androidResponse = await messaging.sendEachForMulticast(
        buildFcmDataOnlyPayload(
          tokens: androidTokens,
          data: payloadData,
        ),
      );
      userSuccessCount += androidResponse.successCount;
      invalidForUser.addAll(
        collectInvalidFcmTokens(androidResponse, androidTokens),
      );
    }

    if (genericTokens.isNotEmpty) {
      final genericResponse = await messaging.sendEachForMulticast(
        buildFcmMulticastPayload(
          tokens: genericTokens,
          title: genericMessage.title,
          body: genericMessage.body,
          data: payloadData,
          androidChannelId: 'fertility_alerts',
        ),
      );
      userSuccessCount += genericResponse.successCount;
      invalidForUser.addAll(
        collectInvalidFcmTokens(genericResponse, genericTokens),
      );
    }

    if (userSuccessCount > 0) {
      notificationsDispatched++;
      tokensNotified += userSuccessCount;
    }

    if (invalidForUser.isNotEmpty) {
      await pruneInvalidUserFcmTokens(
        database,
        {collaboratorIdentifier: allRecipientTokens},
        invalidForUser,
        userCache: collaboratorUsers,
        androidTokensByUserId: {collaboratorIdentifier: androidTokenList},
      );
    }
  }

  return CollaboratorNotificationResult(
    notificationsDispatched: notificationsDispatched,
    tokensNotified: tokensNotified,
  );
}

/// Dispatches FCM push notifications to partner/collaborator devices when a new
/// observation is logged on a fertile or Peak-count day (legacy plaintext
/// charts) or dispatches a zero-knowledge encrypted chart wakeup (E2EE charts).
Future<CollaboratorNotificationResult> processCollaboratorFertilityNotification(
  FirestoreDatabase database,
  MessagingService messaging,
  String chartIdentifier,
  Map<String, dynamic>? previousCycleData,
  Map<String, dynamic>? currentCycleData, {
  String? cycleIdentifier,
}) async {
  if (currentCycleData == null) {
    return const CollaboratorNotificationResult(
      notificationsDispatched: 0,
      tokensNotified: 0,
    );
  }

  if (EncryptedEnvelope.isEncryptedDocument(currentCycleData)) {
    return _processEncryptedCycleNotification(
      database: database,
      messaging: messaging,
      chartIdentifier: chartIdentifier,
      cycleIdentifier: cycleIdentifier,
      previousCycleData: previousCycleData,
      currentCycleData: currentCycleData,
    );
  }

  if (currentCycleData['dailyEntries'] is! Map) {
    return const CollaboratorNotificationResult(
      notificationsDispatched: 0,
      tokensNotified: 0,
    );
  }

  final previousEntries =
      (previousCycleData?['dailyEntries'] as Map?) ?? const {};
  final currentEntries = currentCycleData['dailyEntries'] as Map;

  // Find a date entry where a new observation was added
  String? modifiedDateKey;
  Map<String, dynamic>? modifiedDailyEntry;
  String? authorUserIdentifier;

  for (final entry in currentEntries.entries) {
    final dateKey = entry.key.toString();
    final rawCurrentEntry = entry.value;
    if (rawCurrentEntry is! Map) continue;
    final currentEntry = Map<String, dynamic>.from(rawCurrentEntry);

    final currentObservations = currentEntry['observations'] is List
        ? (currentEntry['observations'] as List)
        : const [];
    if (currentObservations.isEmpty) {
      continue;
    }

    final rawPreviousEntry = previousEntries[dateKey];
    final previousObservations =
        (rawPreviousEntry is Map && rawPreviousEntry['observations'] is List)
            ? (rawPreviousEntry['observations'] as List)
            : const [];

    if (currentObservations.length > previousObservations.length) {
      modifiedDateKey = dateKey;
      modifiedDailyEntry = currentEntry;
      final previousIds = <String>{};
      for (final obs in previousObservations) {
        if (obs is Map && obs['id'] is String) {
          previousIds.add(obs['id'] as String);
        }
      }

      Map? newlyAddedObservation;
      for (final obs in currentObservations) {
        if (obs is Map) {
          final id = obs['id'];
          if (id is String && id.isNotEmpty && !previousIds.contains(id)) {
            newlyAddedObservation = obs;
            break;
          }
        }
      }
      if (newlyAddedObservation == null) {
        final lastObs = currentObservations.last;
        if (lastObs is Map) {
          newlyAddedObservation = lastObs;
        }
      }
      final rawAuthor = newlyAddedObservation?['userId'];
      if (rawAuthor is String) {
        authorUserIdentifier = rawAuthor;
      }
      break;
    }
  }

  if (modifiedDateKey == null || modifiedDailyEntry == null) {
    return const CollaboratorNotificationResult(
      notificationsDispatched: 0,
      tokensNotified: 0,
    );
  }

  final stampType = modifiedDailyEntry['stampType']?.toString() ?? '';
  final rawPeakDayLabel = modifiedDailyEntry['peakDayLabel'];
  final peakDayLabel = rawPeakDayLabel is String ? rawPeakDayLabel : null;
  final isFertileStamp = StampType.isFertileStampValue(stampType);
  final hasPeakLabel = peakDayLabel != null && peakDayLabel.trim().isNotEmpty;
  final isPeakDayFlag = modifiedDailyEntry['isPeakDay'] == true;

  if (!isFertileStamp && !hasPeakLabel && !isPeakDayFlag) {
    return const CollaboratorNotificationResult(
      notificationsDispatched: 0,
      tokensNotified: 0,
    );
  }

  final chartSnapshot =
      await database.collection('charts').doc(chartIdentifier).get();
  if (!chartSnapshot.exists) {
    return const CollaboratorNotificationResult(
      notificationsDispatched: 0,
      tokensNotified: 0,
    );
  }

  final chartData = chartSnapshot.data() ?? <String, dynamic>{};
  if (isEncryptedOrMigratingChart(chartData)) {
    return const CollaboratorNotificationResult(
      notificationsDispatched: 0,
      tokensNotified: 0,
    );
  }

  final rawPrefs = chartData['notificationPreferences'];
  final preferences = NotificationPreferences.fromMap(
    rawPrefs is Map ? Map<String, dynamic>.from(rawPrefs) : null,
  );

  if (!preferences.fertilePatternAlerts &&
      !preferences.partnerSupportReminders) {
    return const CollaboratorNotificationResult(
      notificationsDispatched: 0,
      tokensNotified: 0,
    );
  }

  final collaboratorUserIdentifiers = extractStringList(chartData['userIds'])
      .where((userId) => userId != authorUserIdentifier)
      .toList();
  if (collaboratorUserIdentifiers.isEmpty) {
    return const CollaboratorNotificationResult(
      notificationsDispatched: 0,
      tokensNotified: 0,
    );
  }

  // Batch fetch all collaborator user documents in chunks via db.getAll
  final collaboratorUsers = await fetchUsersInBatches(
    database,
    collaboratorUserIdentifiers,
  );

  var notificationsDispatched = 0;
  var tokensNotified = 0;

  for (final collaboratorIdentifier in collaboratorUserIdentifiers) {
    final userData = collaboratorUsers[collaboratorIdentifier];
    if (userData == null) {
      continue;
    }

    final recipientTokens =
        extractStringList(userData['fcmTokens']).toSet().toList();
    if (recipientTokens.isEmpty) {
      continue;
    }

    final recipientRole = UserRole.fromString(userData['role'] as String?);
    final message = CycleNotificationFormatter.collaboratorFertilityPushMessage(
      recipientRole: recipientRole,
      preferences: preferences,
      peakDayLabel: peakDayLabel,
    );

    final multicastResponse = await messaging.sendEachForMulticast(
      buildFcmMulticastPayload(
        tokens: recipientTokens,
        title: message.title,
        body: message.body,
        data: {
          'chartId': chartIdentifier,
          'date': modifiedDateKey,
          'type': 'collaborator_fertility_alert',
        },
        androidChannelId: 'fertility_alerts',
      ),
    );

    if (multicastResponse.successCount > 0) {
      notificationsDispatched++;
      tokensNotified += multicastResponse.successCount;
    }

    final invalidRecipientTokens = collectInvalidFcmTokens(
      multicastResponse,
      recipientTokens,
    );
    if (invalidRecipientTokens.isNotEmpty) {
      await pruneInvalidUserFcmTokens(
        database,
        {collaboratorIdentifier: recipientTokens},
        invalidRecipientTokens,
        userCache: collaboratorUsers,
      );
    }
  }

  return CollaboratorNotificationResult(
    notificationsDispatched: notificationsDispatched,
    tokensNotified: tokensNotified,
  );
}
