import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:core/core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../security/key_store_service.dart';
import 'local_notification_service.dart';
import 'notification_service_interface.dart';

LocalNotificationService? _backgroundNotificationService;
EncryptedPushNotificationHandler? _backgroundEncryptedPushHandler;

/// Resets the isolate-scoped background push handler cache (for unit tests).
@visibleForTesting
void resetBackgroundEncryptedPushHandlerForTesting() {
  _backgroundNotificationService = null;
  _backgroundEncryptedPushHandler = null;
}

/// Top-level background FCM entry point for Android silent encrypted chart
/// wakeups (`type == 'encrypted_chart_update'`).
///
/// Runs in a dedicated background isolate on Android, loads the cached Chart
/// Key (or unwraps it using the cached UMK in [SecureKeyStoreService]),
/// decrypts the updated cycle locally from server data, evaluates fertility /
/// Peak / partner-support alerts for the newly logged observation, and posts
/// the rich local notification without ever exposing health data to Cloud
/// Functions or FCM.
@pragma('vm:entry-point')
Future<void> petalCountFirebaseMessagingBackgroundHandler(
  RemoteMessage message,
) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  if (message.data['type'] != EncryptedPushNotificationHandler.messageType) {
    return;
  }

  try {
    WidgetsFlutterBinding.ensureInitialized();
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp();
    }

    var notifications = _backgroundNotificationService;
    if (notifications == null) {
      notifications = LocalNotificationService();
      await notifications.init();
      _backgroundNotificationService = notifications;
    }

    final handler = _backgroundEncryptedPushHandler ??=
        EncryptedPushNotificationHandler.forFirebase(
          auth: FirebaseAuth.instance,
          firestore: FirebaseFirestore.instance,
          keyStore: SecureKeyStoreService(),
          notifications: notifications,
        );
    await handler.handleEncryptedChartUpdate(message.data);
  } catch (_) {
    // Fail closed silently in background isolate — never crash or log secrets.
  }
}

/// Processes data-only silent FCM wakeups (`type == 'encrypted_chart_update'`)
/// by fetching and decrypting the referenced cycle document locally on device
/// and dispatching a rich local alert when partner fertility/Peak rules match.
class EncryptedPushNotificationHandler {
  static const String messageType = 'encrypted_chart_update';
  static const String lastObservationEventField = 'lastObservationEvent';
  static const int _maxTrackedEventIds = 100;

  final String? Function() _getCurrentUserId;
  final Future<Map<String, dynamic>?> Function(String chartId) _fetchChartData;
  final Future<Map<String, dynamic>?> Function(
    String chartId,
    String cycleDocId,
  )
  _fetchCycleData;
  final Future<Map<String, dynamic>?> Function(String uid) _fetchUserData;
  final KeyStoreService _keyStore;
  final NotificationService _notifications;
  final DateTime Function() _now;

  final Set<String> _handledEventIds = <String>{};
  final Set<String> _inFlightEventIds = <String>{};

  EncryptedPushNotificationHandler({
    required this._getCurrentUserId,
    required this._fetchChartData,
    required this._fetchCycleData,
    required this._fetchUserData,
    required this._keyStore,
    required this._notifications,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  factory EncryptedPushNotificationHandler.forFirebase({
    required FirebaseAuth auth,
    required FirebaseFirestore firestore,
    required KeyStoreService keyStore,
    required NotificationService notifications,
    DateTime Function()? now,
  }) {
    const serverOnly = GetOptions(source: Source.server);
    return EncryptedPushNotificationHandler(
      getCurrentUserId: () => auth.currentUser?.uid,
      fetchChartData: (chartId) async {
        final snap = await firestore
            .collection('charts')
            .doc(chartId)
            .get(serverOnly);
        return snap.exists ? snap.data() : null;
      },
      fetchCycleData: (chartId, cycleDocId) async {
        final snap = await firestore
            .collection('charts')
            .doc(chartId)
            .collection('cycles')
            .doc(cycleDocId)
            .get(serverOnly);
        return snap.exists ? snap.data() : null;
      },
      fetchUserData: (uid) async {
        final snap = await firestore
            .collection('users')
            .doc(uid)
            .get(serverOnly);
        return snap.exists ? snap.data() : null;
      },
      keyStore: keyStore,
      notifications: notifications,
      now: now,
    );
  }

  /// Deterministic FNV-1a 32-bit hash mapped into the FCM local notification ID
  /// band (`[10000, 1010000)`), stable across isolates and app restarts.
  @visibleForTesting
  static int computeStableNotificationId(String key) {
    var hash = 0x811c9dc5;
    for (final unit in key.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return LocalNotificationService.computeFcmNotificationId(hash);
  }

  /// Handles an incoming `encrypted_chart_update` data payload.
  ///
  /// Returns `true` if a local notification was dispatched, or `false` if the
  /// update was ignored (signed out, self-authored, non-fertile, disabled
  /// preferences, missing/locked/revoked keys, stale historical edit, or
  /// duplicate).
  Future<bool> handleEncryptedChartUpdate(Map<String, dynamic> data) async {
    if (data['type']?.toString() != messageType) {
      return false;
    }

    final chartId = data['chartId']?.toString().trim() ?? '';
    final cycleDocId = data['cycleDocId']?.toString().trim() ?? '';
    final eventId = data['eventId']?.toString().trim() ?? '';

    if (!PairingPayload.isValidIdentifierSegment(chartId) ||
        !PairingPayload.isValidIdentifierSegment(cycleDocId)) {
      return false;
    }

    final uid = _getCurrentUserId()?.trim();
    if (uid == null ||
        uid.isEmpty ||
        !PairingPayload.isValidIdentifierSegment(uid)) {
      return false;
    }

    final dedupeKey = eventId.isNotEmpty ? '$uid:$eventId' : '';
    if (dedupeKey.isNotEmpty &&
        (_handledEventIds.contains(dedupeKey) ||
            _inFlightEventIds.contains(dedupeKey))) {
      return false;
    }

    if (dedupeKey.isNotEmpty) {
      _inFlightEventIds.add(dedupeKey);
    }

    try {
      final fetched = await Future.wait<Map<String, dynamic>?>([
        _fetchChartData(chartId),
        _fetchCycleData(chartId, cycleDocId),
        _fetchUserData(uid),
      ]);
      final chartData = fetched[0];
      final cycleData = fetched[1];
      final userData = fetched[2];

      if (chartData == null || cycleData == null) {
        return false;
      }

      final userIds = (chartData['userIds'] is List)
          ? (chartData['userIds'] as List)
                .whereType<String>()
                .where((id) => id.isNotEmpty)
                .toList()
          : const <String>[];
      if (!userIds.contains(uid)) {
        return false;
      }

      if (chartData['encryptionState'] == 'migrating') {
        return false;
      }

      final rawPrefs = chartData['notificationPreferences'];
      final preferences = NotificationPreferences.fromMap(
        rawPrefs is Map ? Map<String, dynamic>.from(rawPrefs) : null,
      );
      if (!preferences.fertilePatternAlerts &&
          !preferences.partnerSupportReminders) {
        _recordHandledEvent(dedupeKey);
        return false;
      }

      final lastUpdatedByUid = (cycleData['lastUpdatedByUid'] as String?)
          ?.trim();
      if (lastUpdatedByUid != null && lastUpdatedByUid == uid) {
        _recordHandledEvent(dedupeKey);
        return false;
      }

      if (!EncryptedEnvelope.isEncryptedDocument(cycleData)) {
        return false;
      }

      final EncryptedEnvelope envelope;
      try {
        envelope = EncryptedEnvelope.fromMap(cycleData);
      } on FormatException {
        return false;
      }

      final chartKey = await _resolveChartKeyForBackground(
        chartId: chartId,
        uid: uid,
        requiredKeyId: envelope.keyId,
        chartData: chartData,
      );
      if (chartKey == null) {
        return false;
      }

      final Map<String, dynamic> plaintext;
      try {
        plaintext = await PetalCrypto.decryptJsonMap(
          envelope: envelope,
          key: chartKey,
          aad: PetalCrypto.buildDocumentAad(
            chartId: chartId,
            collection: 'cycles',
            docId: cycleDocId,
          ),
        );
      } on PetalCryptoException {
        return false;
      }

      final cycle = Cycle.fromMap(plaintext);
      final target = _resolveTriggeringPartnerObservation(
        cycle: cycle,
        plaintext: plaintext,
        currentUid: uid,
      );
      if (target == null) {
        _recordHandledEvent(dedupeKey);
        return false;
      }

      // Guard against stale alerts from edits to historical dates/cycles.
      final currentNow = _now();
      final daysDelta = calendarDaysBetween(target.entry.date, currentNow);
      if (daysDelta < -1 || daysDelta > 2) {
        _recordHandledEvent(dedupeKey);
        return false;
      }

      final targetEntry = target.entry;
      final targetObs = target.observation;

      // Pain-only or intercourse-only observations never trigger fertility alerts.
      if (!targetObs.hasFertilityData) {
        _recordHandledEvent(dedupeKey);
        return false;
      }

      final entryIsFertile = CreightonLogic.isFertileMucusPattern(
        entry: targetEntry,
        bipCodes: cycle.bipCodes,
      );
      final singleObsEntry = DailyEntry(
        date: targetEntry.date,
        resolvedVdrsCode: targetObs.vdrsCode,
        observations: [targetObs],
        painLevel: 0,
        painTypes: const [],
        comments: '',
      );
      final obsIsFertile =
          entryIsFertile &&
          CreightonLogic.isFertileMucusPattern(
            entry: singleObsEntry,
            bipCodes: cycle.bipCodes,
          );

      final rawPeakLabel = targetEntry.peakDayLabel;
      final peakLabel = rawPeakLabel != null && rawPeakLabel.trim().isNotEmpty
          ? rawPeakLabel.trim()
          : null;
      final isAlertWorthy =
          obsIsFertile || peakLabel != null || targetEntry.isPeakDay;

      if (!isAlertWorthy) {
        _recordHandledEvent(dedupeKey);
        return false;
      }

      final phaseKey = peakLabel ?? 'fertile';
      final notificationKey =
          'e2ee:$chartId:${targetEntry.date.dateKey}:$phaseKey';
      final alertDedupeKey = '$uid:$notificationKey';
      if (_handledEventIds.contains(alertDedupeKey)) {
        _recordHandledEvent(dedupeKey);
        return false;
      }

      final recipientRole = UserRole.fromString(userData?['role'] as String?);
      final message =
          CycleNotificationFormatter.collaboratorFertilityPushMessage(
            recipientRole: recipientRole,
            preferences: preferences,
            peakDayLabel: peakLabel,
          );

      await _notifications.showNotification(
        id: computeStableNotificationId(notificationKey),
        title: message.title,
        body: message.body,
      );

      _recordHandledEvent(dedupeKey);
      _recordHandledEvent(alertDedupeKey);
      return true;
    } finally {
      if (dedupeKey.isNotEmpty) {
        _inFlightEventIds.remove(dedupeKey);
      }
    }
  }

  Future<SecretKey?> _resolveChartKeyForBackground({
    required String chartId,
    required String uid,
    required String requiredKeyId,
    required Map<String, dynamic> chartData,
  }) async {
    // Verify wrappedKeys[uid] is still present before reusing any cached key
    // so revoked collaborators fail closed and evict stale local cache.
    final wrappedKeys = chartData['wrappedKeys'];
    final rawWrap = wrappedKeys is Map ? wrappedKeys[uid] : null;
    if (rawWrap is! Map) {
      try {
        await _keyStore.deleteChartKey(chartId);
      } catch (_) {}
      return null;
    }

    final cached = await _keyStore.readChartKey(chartId);
    if (cached != null && cached.keyId == requiredKeyId) {
      return cached.key;
    }

    // Fallback: unwrap from charts/{chartId}.wrappedKeys[uid] using cached UMK
    // (for example, if the Chart Key cache was evicted or rotated).
    final chartKeyId = (chartData['keyId'] as String?)?.trim() ?? '';
    if (chartKeyId != requiredKeyId ||
        !PairingPayload.isValidIdentifierSegment(requiredKeyId)) {
      return null;
    }

    final umk = await _keyStore.readUserMasterKey(uid);
    if (umk == null) {
      return null;
    }

    try {
      final wrappedEnv = EncryptedEnvelope.fromMap(
        Map<String, dynamic>.from(rawWrap),
      );
      final unwrapped = await PetalCrypto.unwrapKey(
        wrapped: wrappedEnv,
        wrappingKey: umk,
        context: 'ck:$chartId:$uid:$requiredKeyId',
      );
      try {
        await _keyStore.saveChartKey(
          chartId: chartId,
          keyId: requiredKeyId,
          key: unwrapped,
        );
      } catch (_) {
        // Best-effort cache refresh; proceed with unwrapped key.
      }
      return unwrapped;
    } catch (_) {
      return null;
    }
  }

  /// Resolves the specific partner observation that triggered this cycle write.
  ///
  /// Prefers the AEAD-encrypted `lastObservationEvent` metadata embedded by
  /// `saveObservation` (which identifies the exact `dateKey` and
  /// `observationId` saved, avoiding clinical-date timestamp inversions and
  /// backfill false positives). Falls back to wall-clock creation order encoded
  /// in `Observation.id` (`obs_<micros>_<rand>`) if absent.
  ({DailyEntry entry, Observation observation})?
  _resolveTriggeringPartnerObservation({
    required Cycle cycle,
    required Map<String, dynamic> plaintext,
    required String currentUid,
  }) {
    final rawEvent = plaintext[lastObservationEventField];
    if (rawEvent is Map) {
      final eventDateKey = rawEvent['dateKey']?.toString().trim() ?? '';
      final eventObsId = rawEvent['observationId']?.toString().trim() ?? '';
      if (eventDateKey.isNotEmpty && eventObsId.isNotEmpty) {
        final entry = cycle.dailyEntries[eventDateKey];
        if (entry == null) {
          return null;
        }
        for (final obs in entry.observations) {
          if (obs.id == eventObsId) {
            final authorUid = obs.userId.trim();
            if (authorUid.isNotEmpty && authorUid == currentUid) {
              return null;
            }
            return (entry: entry, observation: obs);
          }
        }
        return null;
      }
    }

    return _findLatestPartnerObservationFallback(cycle, currentUid);
  }

  /// Parses wall-clock creation order from observation IDs formatted by
  /// `CycleCoordinator.generateObservationIdentifier()` (`<micros>_<seq>`) as
  /// well as optional `obs_<micros>_<seq>` IDs.
  static ({int micros, int seq})? _extractObservationCreationOrder(
    String observationId,
  ) {
    final parts = observationId.split('_');
    if (parts.length < 2) return null;
    final firstAsInt = int.tryParse(parts[0]);
    if (firstAsInt != null) {
      return (micros: firstAsInt, seq: int.tryParse(parts[1]) ?? 0);
    }
    if (parts[0] == 'obs') {
      final secondAsInt = int.tryParse(parts[1]);
      if (secondAsInt != null) {
        final seq = parts.length >= 3 ? (int.tryParse(parts[2]) ?? 0) : 0;
        return (micros: secondAsInt, seq: seq);
      }
    }
    return null;
  }

  ({DailyEntry entry, Observation observation})?
  _findLatestPartnerObservationFallback(Cycle cycle, String currentUid) {
    DailyEntry? bestEntry;
    Observation? bestObs;
    ({int micros, int seq})? bestOrder;

    for (final entry in cycle.dailyEntries.values) {
      for (final obs in entry.observations) {
        final authorUid = obs.userId.trim();
        if (authorUid.isNotEmpty && authorUid == currentUid) {
          continue;
        }
        final order = _extractObservationCreationOrder(obs.id);
        final bool isNewer;
        if (bestObs == null) {
          isNewer = true;
        } else if (order != null && bestOrder != null) {
          isNewer =
              order.micros > bestOrder.micros ||
              (order.micros == bestOrder.micros &&
                  (order.seq > bestOrder.seq ||
                      (order.seq == bestOrder.seq &&
                          entry.date.isAfter(bestEntry!.date))));
        } else if (order != null && bestOrder == null) {
          isNewer = true;
        } else if (order == null && bestOrder != null) {
          isNewer = false;
        } else {
          isNewer =
              obs.timestamp.isAfter(bestObs.timestamp) ||
              (obs.timestamp.isAtSameMomentAs(bestObs.timestamp) &&
                  entry.date.isAfter(bestEntry!.date));
        }
        if (isNewer) {
          bestEntry = entry;
          bestObs = obs;
          bestOrder = order;
        }
      }
    }

    if (bestEntry == null || bestObs == null) {
      return null;
    }
    return (entry: bestEntry, observation: bestObs);
  }

  void _recordHandledEvent(String dedupeKey) {
    if (dedupeKey.isEmpty) return;
    if (_handledEventIds.length >= _maxTrackedEventIds) {
      _handledEventIds.remove(_handledEventIds.first);
    }
    _handledEventIds.add(dedupeKey);
  }
}
