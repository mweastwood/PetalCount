import 'dart:async';
import 'dart:io' show Platform;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:core/core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

import '../services.dart';
import 'encrypted_push_handler.dart';
import 'notification_service_interface.dart';

class LocalNotificationService implements NotificationService {
  static const int dailyReminderNotificationId = 900;
  static const int fertilePatternNotificationId = 901;
  static const int peakDayNotificationId = 902;
  static const int kindnessSupportNotificationId = 903;
  static const int breastSelfExamNotificationId = 904;

  /// Number of consecutive days of one-shot 9:00 PM local reminders scheduled
  /// ahead on each sync so E2EE users keep receiving daily reminders even if
  /// they miss a day without opening the app.
  static const int dailyReminderWindowDays = 14;
  static const int _dailyReminderExtraSlotStartId = 910;

  /// Returns the notification ID for day [dayOffset] (0-indexed) in the
  /// rolling daily reminder window (`900`, `910..922`), avoiding collisions
  /// with alert IDs (`901..904`) and the FCM band (`>= 10000`).
  static int dailyReminderNotificationIdForDay(int dayOffset) {
    if (dayOffset == 0) return dailyReminderNotificationId;
    return _dailyReminderExtraSlotStartId + (dayOffset - 1);
  }

  static const String notificationChannelId = 'daily_logging_reminders';
  static const String notificationChannelName = 'Daily Logging Reminders';
  static const String notificationChannelDescription =
      'Reminders to log daily Creighton observations by 9:00 PM';

  static const String cycleAlertChannelId = 'cycle_pattern_alerts';
  static const String cycleAlertChannelName = 'Cycle & Phase Alerts';
  static const String cycleAlertChannelDescription =
      'Notifications for fertile mucus patterns, peak day shifts, and partner support';

  final FlutterLocalNotificationsPlugin _notificationsPlugin;
  bool _isInitialized = false;
  bool _isReminderScheduled = false;
  DateTime? _scheduledReminderTime;
  final Set<String> _sentNotificationKeys = {};
  bool _fcmConfigured = false;
  bool _isConfiguringFcm = false;
  String? _configuredForUid;
  StreamSubscription<String>? _tokenRefreshSubscription;
  StreamSubscription<RemoteMessage>? _onMessageSubscription;

  static const int fcmNotificationIdOffset = 10000;
  static const int fcmNotificationIdRange = 1000000;

  LocalNotificationService({
    FlutterLocalNotificationsPlugin? notificationsPlugin,
  }) : _notificationsPlugin =
           notificationsPlugin ?? FlutterLocalNotificationsPlugin();

  bool get isFcmConfigured => _fcmConfigured;

  /// Maps a hash integer into the non-overlapping FCM local notification ID band.
  static int computeFcmNotificationId(int hashCode) {
    final positiveHash = hashCode & 0x7FFFFFFF;
    return fcmNotificationIdOffset + (positiveHash % fcmNotificationIdRange);
  }

  @override
  Future<void> teardownFcmPushNotifications() async {
    await _tokenRefreshSubscription?.cancel();
    _tokenRefreshSubscription = null;
    await _onMessageSubscription?.cancel();
    _onMessageSubscription = null;
    _fcmConfigured = false;
    _isConfiguringFcm = false;
    _configuredForUid = null;
    _foregroundEncryptedPushHandler = null;
  }

  @visibleForTesting
  Future<void> resetFcmForTesting() async {
    await teardownFcmPushNotifications();
  }

  @override
  bool get isReminderScheduled => _isReminderScheduled;

  @override
  DateTime? get scheduledReminderTime => _scheduledReminderTime;

  @override
  Future<void> init() async {
    if (_isInitialized) return;

    try {
      tz.initializeTimeZones();
      if (!kIsWeb) {
        final localTimezoneInfo = await FlutterTimezone.getLocalTimezone();
        tz.setLocalLocation(tz.getLocation(localTimezoneInfo.identifier));
      }
    } catch (error) {
      Services.logger.warning(
        'Timezone initialization failed',
        category: 'notification',
        error: error,
      );
    }

    if (kIsWeb) {
      _isInitialized = true;
      return;
    }

    try {
      const androidSettings = AndroidInitializationSettings(
        '@mipmap/ic_launcher',
      );
      const darwinSettings = DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      );
      const initializationSettings = InitializationSettings(
        android: androidSettings,
        iOS: darwinSettings,
        macOS: darwinSettings,
      );

      await _notificationsPlugin.initialize(settings: initializationSettings);
      _isInitialized = true;
    } catch (error) {
      Services.logger.warning(
        'FlutterLocalNotificationsPlugin initialize failed',
        category: 'notification',
        error: error,
      );
      _isInitialized = true;
    }
  }

  @override
  Future<bool> requestPermissions() async {
    if (kIsWeb) return true;

    try {
      if (Platform.isAndroid) {
        final androidImplementation = _notificationsPlugin
            .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin
            >();
        final granted = await androidImplementation
            ?.requestNotificationsPermission();
        return granted ?? false;
      } else if (Platform.isIOS) {
        final iosImplementation = _notificationsPlugin
            .resolvePlatformSpecificImplementation<
              IOSFlutterLocalNotificationsPlugin
            >();
        final granted = await iosImplementation?.requestPermissions(
          alert: true,
          badge: true,
          sound: true,
        );
        return granted ?? false;
      } else if (Platform.isMacOS) {
        final macOSImplementation = _notificationsPlugin
            .resolvePlatformSpecificImplementation<
              MacOSFlutterLocalNotificationsPlugin
            >();
        final granted = await macOSImplementation?.requestPermissions(
          alert: true,
          badge: true,
          sound: true,
        );
        return granted ?? false;
      }
    } catch (e) {
      Services.logger.warning(
        'requestPermissions failed',
        category: 'notification',
        error: e,
      );
    }
    return false;
  }

  @override
  DateTime calculateNextReminderTime({
    required DateTime now,
    required bool isTodayLogged,
  }) {
    final today9pm = DateTime(now.year, now.month, now.day, 21, 0, 0);
    if (isTodayLogged) {
      final tomorrow = now.addCalendarDays(1);
      return DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 21, 0, 0);
    } else {
      if (now.isBefore(today9pm)) {
        return today9pm;
      } else {
        final tomorrow = now.addCalendarDays(1);
        return DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 21, 0, 0);
      }
    }
  }

  int _dailyReminderOpGeneration = 0;
  Future<void> _dailyReminderOpQueue = Future<void>.value();

  Future<void> _enqueueDailyReminderOp(Future<void> Function() action) {
    final next = _dailyReminderOpQueue.catchError((_) {}).then((_) => action());
    _dailyReminderOpQueue = next;
    return next;
  }

  @override
  Future<void> scheduleDailyReminder({
    required DateTime triggerTime,
    UserRole role = UserRole.wife,
  }) async {
    final opGen = ++_dailyReminderOpGeneration;
    _scheduledReminderTime = triggerTime;
    _isReminderScheduled = true;

    if (kIsWeb) return;

    await _enqueueDailyReminderOp(() async {
      if (opGen != _dailyReminderOpGeneration) return;
      try {
        // Clear any previously scheduled slots first so stale dates never linger.
        await _cancelAllDailyReminderSlots(expectedOpGen: opGen);
        if (opGen != _dailyReminderOpGeneration) return;

        final tzLocation = tz.local;
        final reminderMsg = CycleNotificationFormatter.dailyLoggingReminder(
          role,
        );

        const androidDetails = AndroidNotificationDetails(
          notificationChannelId,
          notificationChannelName,
          channelDescription: notificationChannelDescription,
          importance: Importance.high,
          priority: Priority.high,
        );
        const iosDetails = DarwinNotificationDetails(
          presentAlert: true,
          presentBadge: true,
          presentSound: true,
        );
        const notificationDetails = NotificationDetails(
          android: androidDetails,
          iOS: iosDetails,
          macOS: iosDetails,
        );

        var useInexactFallback = false;
        for (
          var dayOffset = 0;
          dayOffset < dailyReminderWindowDays;
          dayOffset++
        ) {
          if (opGen != _dailyReminderOpGeneration) return;
          final targetDay = triggerTime.addCalendarDays(dayOffset);
          final scheduledTzDate = tz.TZDateTime(
            tzLocation,
            targetDay.year,
            targetDay.month,
            targetDay.day,
            triggerTime.hour,
            triggerTime.minute,
            triggerTime.second,
          );
          final slotId = dailyReminderNotificationIdForDay(dayOffset);

          if (!useInexactFallback) {
            try {
              await _notificationsPlugin.zonedSchedule(
                id: slotId,
                title: reminderMsg.title,
                body: reminderMsg.body,
                scheduledDate: scheduledTzDate,
                notificationDetails: notificationDetails,
                androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
              );
              continue;
            } catch (_) {
              // Android 12+ may disallow exact alarms if the user hasn't granted
              // SCHEDULE_EXACT_ALARM; switch this and remaining slots to
              // inexactAllowWhileIdle so local 9:00 PM reminders stay reliable.
              useInexactFallback = true;
            }
          }

          if (opGen != _dailyReminderOpGeneration) return;
          try {
            await _notificationsPlugin.zonedSchedule(
              id: slotId,
              title: reminderMsg.title,
              body: reminderMsg.body,
              scheduledDate: scheduledTzDate,
              notificationDetails: notificationDetails,
              androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
            );
          } catch (inexactError) {
            Services.logger.warning(
              'Failed to zonedSchedule notification',
              category: 'notification',
              error: inexactError,
            );
            break;
          }
        }
      } catch (e) {
        Services.logger.warning(
          'Failed to zonedSchedule notification',
          category: 'notification',
          error: e,
        );
      }
    });
  }

  Future<void> _cancelAllDailyReminderSlots({int? expectedOpGen}) async {
    for (var dayOffset = 0; dayOffset < dailyReminderWindowDays; dayOffset++) {
      if (expectedOpGen != null &&
          expectedOpGen != _dailyReminderOpGeneration) {
        return;
      }
      try {
        await _notificationsPlugin.cancel(
          id: dailyReminderNotificationIdForDay(dayOffset),
        );
      } catch (e) {
        Services.logger.warning(
          'Failed to cancel notification',
          category: 'notification',
          error: e,
        );
        // Stop retrying remaining slots if the underlying platform channel
        // is unavailable or throwing uniformly.
        break;
      }
    }
  }

  @override
  Future<void> cancelDailyReminder() async {
    final opGen = ++_dailyReminderOpGeneration;
    _scheduledReminderTime = null;
    _isReminderScheduled = false;

    if (kIsWeb) return;

    await _enqueueDailyReminderOp(() async {
      if (opGen != _dailyReminderOpGeneration) return;
      await _cancelAllDailyReminderSlots(expectedOpGen: opGen);
    });
  }

  @override
  Future<void> syncReminderSchedule({
    required String? chartId,
    required bool reminderEnabled,
    required bool isTodayLogged,
    DateTime? now,
    UserRole role = UserRole.wife,
  }) async {
    if (chartId == null || !reminderEnabled) {
      await cancelDailyReminder();
      return;
    }

    final effectiveNow = now ?? DateTime.now();
    final nextTime = calculateNextReminderTime(
      now: effectiveNow,
      isTodayLogged: isTodayLogged,
    );
    await scheduleDailyReminder(triggerTime: nextTime, role: role);
  }

  @override
  Future<void> showNotification({
    required int id,
    required String title,
    required String body,
  }) async {
    if (kIsWeb) return;

    try {
      const androidDetails = AndroidNotificationDetails(
        cycleAlertChannelId,
        cycleAlertChannelName,
        channelDescription: cycleAlertChannelDescription,
        importance: Importance.high,
        priority: Priority.high,
        onlyAlertOnce: true,
      );
      const iosDetails = DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
      );
      const notificationDetails = NotificationDetails(
        android: androidDetails,
        iOS: iosDetails,
        macOS: iosDetails,
      );

      await _notificationsPlugin.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: notificationDetails,
      );
    } catch (e) {
      Services.logger.warning(
        'showNotification failed',
        category: 'notification',
        error: e,
      );
    }
  }

  @override
  Future<void> notifyFertilePattern({
    required UserRole role,
    DateTime? now,
    bool force = false,
  }) async {
    final effectiveNow = now ?? DateTime.now();
    final dedupeKey = '${effectiveNow.dateKey}_fertile_${role.name}';
    if (!force && _sentNotificationKeys.contains(dedupeKey)) {
      return;
    }
    _sentNotificationKeys.add(dedupeKey);

    final msg = CycleNotificationFormatter.fertilePatternMessage(role);
    await showNotification(
      id: fertilePatternNotificationId,
      title: msg.title,
      body: msg.body,
    );
  }

  @override
  Future<void> notifyPeakDay({
    required UserRole role,
    String? peakLabel,
    DateTime? now,
    bool force = false,
  }) async {
    final effectiveNow = now ?? DateTime.now();
    final labelKey = peakLabel ?? 'P';
    final dedupeKey = '${effectiveNow.dateKey}_peak_${labelKey}_${role.name}';
    if (!force && _sentNotificationKeys.contains(dedupeKey)) {
      return;
    }
    _sentNotificationKeys.add(dedupeKey);

    final msg = CycleNotificationFormatter.peakDayMessage(
      role,
      peakLabel: peakLabel,
    );
    await showNotification(
      id: peakDayNotificationId,
      title: msg.title,
      body: msg.body,
    );
  }

  @override
  Future<void> notifyKindnessSupport({
    required UserRole role,
    DateTime? now,
    bool force = false,
  }) async {
    final effectiveNow = now ?? DateTime.now();
    final dedupeKey = '${effectiveNow.dateKey}_kindness_${role.name}';
    if (!force && _sentNotificationKeys.contains(dedupeKey)) {
      return;
    }
    _sentNotificationKeys.add(dedupeKey);

    final msg = CycleNotificationFormatter.kindnessSupportMessage(role);
    await showNotification(
      id: kindnessSupportNotificationId,
      title: msg.title,
      body: msg.body,
    );
  }

  @override
  Future<void> notifyBreastSelfExam({
    required UserRole role,
    DateTime? now,
    bool force = false,
  }) async {
    final effectiveNow = now ?? DateTime.now();
    final dedupeKey = '${effectiveNow.dateKey}_bse_${role.name}';
    if (!force && _sentNotificationKeys.contains(dedupeKey)) {
      return;
    }
    _sentNotificationKeys.add(dedupeKey);

    final msg = CycleNotificationFormatter.breastSelfExamMessage(role);
    await showNotification(
      id: breastSelfExamNotificationId,
      title: msg.title,
      body: msg.body,
    );
  }

  EncryptedPushNotificationHandler? _foregroundEncryptedPushHandler;

  EncryptedPushNotificationHandler? _getForegroundEncryptedPushHandler() {
    if (_foregroundEncryptedPushHandler != null) {
      return _foregroundEncryptedPushHandler;
    }
    if (Firebase.apps.isEmpty) return null;
    _foregroundEncryptedPushHandler =
        EncryptedPushNotificationHandler.forFirebase(
          auth: FirebaseAuth.instance,
          firestore: FirebaseFirestore.instance,
          keyStore: Services.keyStore,
          notifications: this,
        );
    return _foregroundEncryptedPushHandler;
  }

  @override
  Future<void> setupFcmPushNotifications({
    @visibleForTesting Stream<String>? tokenRefreshStream,
    @visibleForTesting Stream<RemoteMessage>? onMessageStream,
    @visibleForTesting Future<String?> Function()? getToken,
    @visibleForTesting Future<void> Function()? requestPermission,
    @visibleForTesting
    Future<bool> Function(Map<String, dynamic> data)? onEncryptedChartUpdate,
  }) async {
    if (kIsWeb) return;
    if (_isConfiguringFcm) return;
    final currentUid = Services.db.currentUser?.uid;
    if (_fcmConfigured && _configuredForUid == currentUid) return;
    if (_fcmConfigured && _configuredForUid != currentUid) {
      await teardownFcmPushNotifications();
    }
    _isConfiguringFcm = true;

    final isCustomSetup =
        tokenRefreshStream != null ||
        onMessageStream != null ||
        getToken != null ||
        requestPermission != null ||
        onEncryptedChartUpdate != null;
    if (!isCustomSetup && Firebase.apps.isEmpty) {
      _isConfiguringFcm = false;
      return;
    }

    try {
      if (requestPermission != null) {
        await requestPermission();
      } else if (Firebase.apps.isNotEmpty) {
        final messaging = FirebaseMessaging.instance;
        await messaging.requestPermission(
          alert: true,
          badge: true,
          sound: true,
          provisional: false,
        );
      }

      final token = getToken != null
          ? await getToken()
          : (Firebase.apps.isNotEmpty
                ? await FirebaseMessaging.instance.getToken()
                : null);
      if (token != null && token.isNotEmpty) {
        await Services.db.saveFcmToken(token);
      }

      await _tokenRefreshSubscription?.cancel();
      final effectiveTokenStream =
          tokenRefreshStream ??
          (Firebase.apps.isNotEmpty
              ? FirebaseMessaging.instance.onTokenRefresh
              : null);
      if (effectiveTokenStream != null) {
        _tokenRefreshSubscription = effectiveTokenStream.listen(
          (newToken) async {
            if (newToken.isNotEmpty) {
              await Services.db.saveFcmToken(newToken);
            }
          },
          onError: (Object error) {
            Services.logger.warning(
              'FCM tokenRefreshStream error',
              category: 'notification',
              error: error,
            );
          },
        );
      }

      // Handle notifications received when the app is in the foreground
      await _onMessageSubscription?.cancel();
      final effectiveOnMessageStream =
          onMessageStream ??
          (Firebase.apps.isNotEmpty ? FirebaseMessaging.onMessage : null);
      if (effectiveOnMessageStream != null) {
        _onMessageSubscription = effectiveOnMessageStream.listen(
          (RemoteMessage message) async {
            final notification = message.notification;
            if (notification == null &&
                message.data['type'] ==
                    EncryptedPushNotificationHandler.messageType) {
              try {
                if (onEncryptedChartUpdate != null) {
                  await onEncryptedChartUpdate(message.data);
                } else {
                  await _getForegroundEncryptedPushHandler()
                      ?.handleEncryptedChartUpdate(message.data);
                }
              } catch (error) {
                Services.logger.warning(
                  'Encrypted foreground push handling failed',
                  category: 'notification',
                  error: error,
                );
              }
              return;
            }
            if (notification != null) {
              await showNotification(
                id: computeFcmNotificationId(message.hashCode),
                title: notification.title ?? 'Cycle Alert',
                body: notification.body ?? '',
              );
            }
          },
          onError: (Object error) {
            Services.logger.warning(
              'FCM onMessageStream error',
              category: 'notification',
              error: error,
            );
          },
        );
      }

      _fcmConfigured = true;
      _configuredForUid = currentUid;
    } catch (e) {
      await _tokenRefreshSubscription?.cancel();
      _tokenRefreshSubscription = null;
      await _onMessageSubscription?.cancel();
      _onMessageSubscription = null;
      _fcmConfigured = false;
      _configuredForUid = null;
      Services.logger.warning(
        'setupFcmPushNotifications failed',
        category: 'notification',
        error: e,
      );
    } finally {
      _isConfiguringFcm = false;
    }
  }

  @override
  Future<String?> getFcmToken() async {
    if (kIsWeb) return null;
    if (Firebase.apps.isEmpty) return null;
    try {
      return await FirebaseMessaging.instance.getToken();
    } catch (e) {
      Services.logger.warning(
        'getFcmToken failed',
        category: 'notification',
        error: e,
      );
      return null;
    }
  }
}
