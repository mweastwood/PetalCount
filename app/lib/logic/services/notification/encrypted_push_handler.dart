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

/// Top-level background FCM entry point for Android silent encrypted chart
/// wakeups (`type == 'encrypted_chart_update'`).
///
/// Runs in a dedicated background isolate, loads the cached Chart Key (or
/// unwraps it using the cached UMK in [SecureKeyStoreService]), decrypts the
/// updated cycle locally, evaluates fertility / Peak / partner-support alerts,
/// and posts the rich local notification without ever exposing health data to
/// Cloud Functions or FCM.
@pragma('vm:entry-point')
Future<void> petalCountFirebaseMessagingBackgroundHandler(
  RemoteMessage message,
) async {
  if (kIsWeb) return;
  if (message.data['type'] != EncryptedPushNotificationHandler.messageType) {
    return;
  }

  try {
    WidgetsFlutterBinding.ensureInitialized();
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp();
    }

    final auth = FirebaseAuth.instance;
    final firestore = FirebaseFirestore.instance;
    final keyStore = SecureKeyStoreService();
    final notifications = LocalNotificationService();
    await notifications.init();

    final handler = EncryptedPushNotificationHandler.forFirebase(
      auth: auth,
      firestore: firestore,
      keyStore: keyStore,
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
    return EncryptedPushNotificationHandler(
      getCurrentUserId: () => auth.currentUser?.uid,
      fetchChartData: (chartId) async {
        final snap = await firestore.collection('charts').doc(chartId).get();
        return snap.exists ? snap.data() : null;
      },
      fetchCycleData: (chartId, cycleDocId) async {
        final snap = await firestore
            .collection('charts')
            .doc(chartId)
            .collection('cycles')
            .doc(cycleDocId)
            .get();
        return snap.exists ? snap.data() : null;
      },
      fetchUserData: (uid) async {
        final snap = await firestore.collection('users').doc(uid).get();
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
  /// preferences, missing/locked keys, stale historical edit, or duplicate).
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
      final latestPartner = _findLatestPartnerObservation(cycle, uid);
      if (latestPartner == null) {
        _recordHandledEvent(dedupeKey);
        return false;
      }

      // Guard against stale alerts from edits to historical cycles.
      final currentNow = _now();
      final daysDelta = calendarDaysBetween(
        latestPartner.entry.date,
        currentNow,
      );
      if (daysDelta < -1 || daysDelta > 2) {
        _recordHandledEvent(dedupeKey);
        return false;
      }

      final targetEntry = latestPartner.entry;
      final isFertile = CreightonLogic.isFertileMucusPattern(
        entry: targetEntry,
        bipCodes: cycle.bipCodes,
      );
      final rawPeakLabel = targetEntry.peakDayLabel;
      final peakLabel = rawPeakLabel != null && rawPeakLabel.trim().isNotEmpty
          ? rawPeakLabel.trim()
          : null;
      final isAlertWorthy =
          isFertile || peakLabel != null || targetEntry.isPeakDay;

      if (!isAlertWorthy) {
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

      final notificationKey = eventId.isNotEmpty
          ? 'e2ee:$chartId:$eventId'
          : 'e2ee:$chartId:${targetEntry.date.dateKey}';
      await _notifications.showNotification(
        id: computeStableNotificationId(notificationKey),
        title: message.title,
        body: message.body,
      );

      _recordHandledEvent(dedupeKey);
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

    final wrappedKeys = chartData['wrappedKeys'];
    final rawWrap = wrappedKeys is Map ? wrappedKeys[uid] : null;
    if (rawWrap is! Map) {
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

  ({DailyEntry entry, Observation observation})? _findLatestPartnerObservation(
    Cycle cycle,
    String currentUid,
  ) {
    DailyEntry? bestEntry;
    Observation? bestObs;

    for (final entry in cycle.dailyEntries.values) {
      for (final obs in entry.observations) {
        final authorUid = obs.userId.trim();
        if (authorUid.isNotEmpty && authorUid == currentUid) {
          continue;
        }
        if (bestObs == null ||
            obs.timestamp.isAfter(bestObs.timestamp) ||
            (obs.timestamp.isAtSameMomentAs(bestObs.timestamp) &&
                entry.date.isAfter(bestEntry!.date))) {
          bestEntry = entry;
          bestObs = obs;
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
