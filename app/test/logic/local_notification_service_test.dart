import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:petal_count/logic/logic.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

class ScheduledNotificationRecord {
  final int id;
  final String? title;
  final String? body;
  final tz.TZDateTime scheduledDate;
  final NotificationDetails notificationDetails;
  final AndroidScheduleMode androidScheduleMode;

  ScheduledNotificationRecord({
    required this.id,
    this.title,
    this.body,
    required this.scheduledDate,
    required this.notificationDetails,
    required this.androidScheduleMode,
  });
}

class ShownNotificationRecord {
  final int id;
  final String? title;
  final String? body;
  final NotificationDetails? notificationDetails;

  ShownNotificationRecord({
    required this.id,
    this.title,
    this.body,
    this.notificationDetails,
  });
}

class FakeAndroidFlutterLocalNotificationsPlugin extends Fake
    implements AndroidFlutterLocalNotificationsPlugin {
  bool? permissionResult = true;
  bool requestCalled = false;

  @override
  Future<bool?> requestNotificationsPermission() async {
    requestCalled = true;
    return permissionResult;
  }
}

class FakeIOSFlutterLocalNotificationsPlugin extends Fake
    implements IOSFlutterLocalNotificationsPlugin {
  bool? permissionResult = true;
  bool requestCalled = false;

  @override
  Future<bool?> requestPermissions({
    bool sound = false,
    bool alert = false,
    bool badge = false,
    bool provisional = false,
    bool critical = false,
    bool carPlay = false,
    bool providesAppNotificationSettings = false,
  }) async {
    requestCalled = true;
    return permissionResult;
  }
}

class FakeMacOSFlutterLocalNotificationsPlugin extends Fake
    implements MacOSFlutterLocalNotificationsPlugin {
  bool? permissionResult = true;
  bool requestCalled = false;

  @override
  Future<bool?> requestPermissions({
    bool sound = false,
    bool alert = false,
    bool badge = false,
    bool provisional = false,
    bool critical = false,
    bool providesAppNotificationSettings = false,
  }) async {
    requestCalled = true;
    return permissionResult;
  }
}

class FakeFlutterLocalNotificationsPlugin extends Fake
    implements FlutterLocalNotificationsPlugin {
  int initializeCallCount = 0;
  InitializationSettings? lastInitSettings;
  bool throwOnInitialize = false;
  bool throwOnZonedSchedule = false;
  bool throwOnExactZonedSchedule = false;
  bool throwOnCancel = false;
  bool throwOnShow = false;

  FakeAndroidFlutterLocalNotificationsPlugin? androidImplementation;
  FakeIOSFlutterLocalNotificationsPlugin? iosImplementation;
  FakeMacOSFlutterLocalNotificationsPlugin? macOSImplementation;

  final List<ScheduledNotificationRecord> scheduledNotifications = [];
  final Set<int> activeScheduledIds = {};
  final List<int> cancelledNotificationIds = [];
  final List<ShownNotificationRecord> shownNotifications = [];
  Future<void> Function(int id)? onZonedSchedule;

  @override
  Future<bool?> initialize({
    required InitializationSettings settings,
    DidReceiveNotificationResponseCallback? onDidReceiveNotificationResponse,
    DidReceiveBackgroundNotificationResponseCallback?
    onDidReceiveBackgroundNotificationResponse,
  }) async {
    if (throwOnInitialize) {
      throw Exception('Simulated initialize error');
    }
    initializeCallCount++;
    lastInitSettings = settings;
    return true;
  }

  @override
  T? resolvePlatformSpecificImplementation<
    T extends FlutterLocalNotificationsPlatform
  >() {
    if (T == AndroidFlutterLocalNotificationsPlugin) {
      return androidImplementation as T?;
    }
    if (T == IOSFlutterLocalNotificationsPlugin) {
      return iosImplementation as T?;
    }
    if (T == MacOSFlutterLocalNotificationsPlugin) {
      return macOSImplementation as T?;
    }
    return null;
  }

  @override
  Future<void> zonedSchedule({
    required int id,
    String? title,
    String? body,
    required tz.TZDateTime scheduledDate,
    required NotificationDetails notificationDetails,
    required AndroidScheduleMode androidScheduleMode,
    DateTimeComponents? matchDateTimeComponents,
    String? payload,
  }) async {
    if (onZonedSchedule != null) {
      await onZonedSchedule!(id);
    }
    if (throwOnZonedSchedule) {
      throw Exception('Simulated zonedSchedule error');
    }
    if (throwOnExactZonedSchedule &&
        androidScheduleMode == AndroidScheduleMode.exactAllowWhileIdle) {
      throw Exception('Simulated exact alarm permission denied');
    }
    activeScheduledIds.add(id);
    scheduledNotifications.add(
      ScheduledNotificationRecord(
        id: id,
        title: title,
        body: body,
        scheduledDate: scheduledDate,
        notificationDetails: notificationDetails,
        androidScheduleMode: androidScheduleMode,
      ),
    );
  }

  @override
  Future<void> cancel({required int id, String? tag}) async {
    if (throwOnCancel) {
      throw Exception('Simulated cancel error');
    }
    activeScheduledIds.remove(id);
    cancelledNotificationIds.add(id);
  }

  @override
  Future<void> show({
    required int id,
    String? title,
    String? body,
    NotificationDetails? notificationDetails,
    String? payload,
  }) async {
    if (throwOnShow) {
      throw Exception('Simulated show error');
    }
    shownNotifications.add(
      ShownNotificationRecord(
        id: id,
        title: title,
        body: body,
        notificationDetails: notificationDetails,
      ),
    );
  }
}

void main() {
  setUpAll(() {
    tz.initializeTimeZones();
  });

  late FakeFlutterLocalNotificationsPlugin fakePlugin;
  late LocalNotificationService service;

  setUp(() {
    fakePlugin = FakeFlutterLocalNotificationsPlugin();
    service = LocalNotificationService(notificationsPlugin: fakePlugin);
  });

  group('LocalNotificationService - Channel & Constant Definitions', () {
    test('verifies static channel and notification constants', () {
      expect(LocalNotificationService.dailyReminderNotificationId, 900);
      expect(LocalNotificationService.fertilePatternNotificationId, 901);
      expect(LocalNotificationService.peakDayNotificationId, 902);
      expect(LocalNotificationService.kindnessSupportNotificationId, 903);
      expect(LocalNotificationService.breastSelfExamNotificationId, 904);

      expect(
        LocalNotificationService.notificationChannelId,
        'daily_logging_reminders',
      );
      expect(
        LocalNotificationService.notificationChannelName,
        'Daily Logging Reminders',
      );
      expect(
        LocalNotificationService.notificationChannelDescription,
        'Reminders to log daily Creighton observations by 9:00 PM',
      );

      expect(
        LocalNotificationService.cycleAlertChannelId,
        'cycle_pattern_alerts',
      );
      expect(
        LocalNotificationService.cycleAlertChannelName,
        'Cycle & Phase Alerts',
      );
      expect(
        LocalNotificationService.cycleAlertChannelDescription,
        'Notifications for fertile mucus patterns, peak day shifts, and partner support',
      );
    });
  });

  group('LocalNotificationService - Initialization (init)', () {
    test('initializes with platform-specific settings', () async {
      await service.init();

      expect(fakePlugin.initializeCallCount, 1);
      final initSettings = fakePlugin.lastInitSettings;
      expect(initSettings, isNotNull);
      expect(initSettings!.android, isNotNull);
      expect(initSettings.android!.defaultIcon, '@mipmap/ic_launcher');
      expect(initSettings.iOS, isNotNull);
      expect(initSettings.iOS!.requestAlertPermission, isFalse);
      expect(initSettings.iOS!.requestBadgePermission, isFalse);
      expect(initSettings.iOS!.requestSoundPermission, isFalse);
      expect(initSettings.macOS, isNotNull);
      expect(initSettings.macOS!.requestAlertPermission, isFalse);
      expect(initSettings.macOS!.requestBadgePermission, isFalse);
      expect(initSettings.macOS!.requestSoundPermission, isFalse);
    });

    test('init is idempotent and only initializes once', () async {
      await service.init();
      await service.init();
      await service.init();

      expect(fakePlugin.initializeCallCount, 1);
    });

    test(
      'handles plugin initialization errors gracefully without throwing',
      () async {
        fakePlugin.throwOnInitialize = true;

        // Should catch exception and mark initialized
        await expectLater(service.init(), completes);
        // Subsequent call should do nothing because initialized flag is true
        await service.init();
        expect(fakePlugin.initializeCallCount, 0);
      },
    );

    test('default constructor creates instance without throwing', () {
      final defaultService = LocalNotificationService();
      expect(defaultService.isReminderScheduled, isFalse);
      expect(defaultService.scheduledReminderTime, isNull);
    });
  });

  group('LocalNotificationService - Platform Implementations Resolution', () {
    test('resolves Android platform plugin implementation correctly', () {
      final fakeAndroid = FakeAndroidFlutterLocalNotificationsPlugin();
      fakePlugin.androidImplementation = fakeAndroid;

      final resolved = fakePlugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      expect(resolved, same(fakeAndroid));
    });

    test('resolves iOS platform plugin implementation correctly', () {
      final fakeIos = FakeIOSFlutterLocalNotificationsPlugin();
      fakePlugin.iosImplementation = fakeIos;

      final resolved = fakePlugin
          .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >();
      expect(resolved, same(fakeIos));
    });

    test('resolves macOS platform plugin implementation correctly', () {
      final fakeMacOs = FakeMacOSFlutterLocalNotificationsPlugin();
      fakePlugin.macOSImplementation = fakeMacOs;

      final resolved = fakePlugin
          .resolvePlatformSpecificImplementation<
            MacOSFlutterLocalNotificationsPlugin
          >();
      expect(resolved, same(fakeMacOs));
    });

    test(
      'requestPermissions returns false on non-mobile/desktop test runner or unconfigured platform',
      () async {
        final result = await service.requestPermissions();
        expect(result, isFalse);
      },
    );
  });

  group('LocalNotificationService - calculateNextReminderTime', () {
    test(
      'schedules for today at 9:00 PM when not logged and before 9:00 PM',
      () {
        final now = DateTime(2026, 8, 17, 14, 30);
        final next = service.calculateNextReminderTime(
          now: now,
          isTodayLogged: false,
        );
        expect(next, DateTime(2026, 8, 17, 21, 0));
      },
    );

    test(
      'schedules for tomorrow at 9:00 PM when not logged and after 9:00 PM',
      () {
        final now = DateTime(2026, 8, 17, 21, 15);
        final next = service.calculateNextReminderTime(
          now: now,
          isTodayLogged: false,
        );
        expect(next, DateTime(2026, 8, 18, 21, 0));
      },
    );

    test('schedules for tomorrow at 9:00 PM when today is already logged', () {
      final now = DateTime(2026, 8, 17, 10, 0);
      final next = service.calculateNextReminderTime(
        now: now,
        isTodayLogged: true,
      );
      expect(next, DateTime(2026, 8, 18, 21, 0));
    });

    test('handles month rollover', () {
      final now = DateTime(2026, 8, 31, 22, 0);
      final next = service.calculateNextReminderTime(
        now: now,
        isTodayLogged: false,
      );
      expect(next, DateTime(2026, 9, 1, 21, 0));
    });

    test('handles year rollover', () {
      final now = DateTime(2026, 12, 31, 22, 0);
      final next = service.calculateNextReminderTime(
        now: now,
        isTodayLogged: false,
      );
      expect(next, DateTime(2027, 1, 1, 21, 0));
    });
  });

  group('LocalNotificationService - Daily Reminder Scheduling & Cancellation', () {
    test(
      'schedules daily reminder for wife with exact channel and payload details',
      () async {
        final triggerTime = DateTime(2026, 8, 17, 21, 0);

        await service.scheduleDailyReminder(
          triggerTime: triggerTime,
          role: UserRole.wife,
        );

        expect(service.isReminderScheduled, isTrue);
        expect(service.scheduledReminderTime, triggerTime);
        expect(
          fakePlugin.scheduledNotifications.length,
          LocalNotificationService.dailyReminderWindowDays,
        );

        final record = fakePlugin.scheduledNotifications.first;
        expect(record.id, LocalNotificationService.dailyReminderNotificationId);
        expect(record.id, 900);
        expect(
          record.title,
          CycleNotificationFormatter.dailyLoggingReminder(UserRole.wife).title,
        );
        expect(
          record.body,
          CycleNotificationFormatter.dailyLoggingReminder(UserRole.wife).body,
        );
        expect(record.scheduledDate.year, 2026);
        expect(record.scheduledDate.month, 8);
        expect(record.scheduledDate.day, 17);
        expect(record.scheduledDate.hour, 21);
        expect(record.scheduledDate.minute, 0);
        expect(
          record.androidScheduleMode,
          AndroidScheduleMode.exactAllowWhileIdle,
        );

        // Last slot covers triggerTime + 13 days with non-colliding IDs.
        final lastRecord = fakePlugin.scheduledNotifications.last;
        expect(lastRecord.scheduledDate.year, 2026);
        expect(lastRecord.scheduledDate.month, 8);
        expect(lastRecord.scheduledDate.day, 30);
        expect(lastRecord.scheduledDate.hour, 21);
        final allIds = fakePlugin.scheduledNotifications
            .map((r) => r.id)
            .toSet();
        expect(allIds.length, LocalNotificationService.dailyReminderWindowDays);
        expect(allIds, isNot(contains(901)));
        expect(allIds, isNot(contains(902)));
        expect(allIds, isNot(contains(903)));
        expect(allIds, isNot(contains(904)));

        final androidDetails = record.notificationDetails.android;
        expect(androidDetails, isNotNull);
        expect(
          androidDetails!.channelId,
          LocalNotificationService.notificationChannelId,
        );
        expect(
          androidDetails.channelName,
          LocalNotificationService.notificationChannelName,
        );
        expect(
          androidDetails.channelDescription,
          LocalNotificationService.notificationChannelDescription,
        );
        expect(androidDetails.importance, Importance.high);
        expect(androidDetails.priority, Priority.high);

        final iosDetails = record.notificationDetails.iOS;
        expect(iosDetails, isNotNull);
        expect(iosDetails!.presentAlert, isTrue);
        expect(iosDetails.presentBadge, isTrue);
        expect(iosDetails.presentSound, isTrue);
      },
    );

    test(
      'falls back to inexactAllowWhileIdle across rolling window when exact alarm scheduling throws',
      () async {
        fakePlugin.throwOnExactZonedSchedule = true;
        final triggerTime = DateTime(2026, 8, 17, 21, 0);

        await service.scheduleDailyReminder(triggerTime: triggerTime);

        expect(service.isReminderScheduled, isTrue);
        expect(
          fakePlugin.scheduledNotifications.length,
          LocalNotificationService.dailyReminderWindowDays,
        );
        expect(
          fakePlugin.scheduledNotifications.every(
            (r) =>
                r.androidScheduleMode ==
                AndroidScheduleMode.inexactAllowWhileIdle,
          ),
          isTrue,
        );
      },
    );

    test(
      'schedules daily reminder for husband with partner-specific message',
      () async {
        final triggerTime = DateTime(2026, 8, 17, 21, 0);

        await service.scheduleDailyReminder(
          triggerTime: triggerTime,
          role: UserRole.husband,
        );

        expect(service.isReminderScheduled, isTrue);
        expect(service.scheduledReminderTime, triggerTime);
        expect(
          fakePlugin.scheduledNotifications.length,
          LocalNotificationService.dailyReminderWindowDays,
        );

        final record = fakePlugin.scheduledNotifications.first;
        expect(record.id, 900);
        expect(
          record.title,
          CycleNotificationFormatter.dailyLoggingReminder(
            UserRole.husband,
          ).title,
        );
        expect(
          record.body,
          CycleNotificationFormatter.dailyLoggingReminder(
            UserRole.husband,
          ).body,
        );
      },
    );

    test(
      'catches errors during zonedSchedule without unhandled exception',
      () async {
        fakePlugin.throwOnZonedSchedule = true;
        final triggerTime = DateTime(2026, 8, 17, 21, 0);

        await expectLater(
          service.scheduleDailyReminder(triggerTime: triggerTime),
          completes,
        );
        expect(service.isReminderScheduled, isTrue);
        expect(service.scheduledReminderTime, triggerTime);
      },
    );

    test(
      'cancels all rolling daily reminder slots and resets scheduled state',
      () async {
        final triggerTime = DateTime(2026, 8, 17, 21, 0);
        await service.scheduleDailyReminder(triggerTime: triggerTime);
        expect(service.isReminderScheduled, isTrue);
        expect(service.scheduledReminderTime, triggerTime);
        fakePlugin.cancelledNotificationIds.clear();

        await service.cancelDailyReminder();

        expect(service.isReminderScheduled, isFalse);
        expect(service.scheduledReminderTime, isNull);
        expect(
          fakePlugin.cancelledNotificationIds.length,
          LocalNotificationService.dailyReminderWindowDays,
        );
        for (
          var day = 0;
          day < LocalNotificationService.dailyReminderWindowDays;
          day++
        ) {
          expect(
            fakePlugin.cancelledNotificationIds,
            contains(
              LocalNotificationService.dailyReminderNotificationIdForDay(day),
            ),
          );
        }
      },
    );

    test(
      'catches errors during cancelDailyReminder without unhandled exception',
      () async {
        fakePlugin.throwOnCancel = true;

        await expectLater(service.cancelDailyReminder(), completes);
        expect(service.isReminderScheduled, isFalse);
        expect(service.scheduledReminderTime, isNull);
      },
    );

    test(
      'calling cancelDailyReminder while scheduleDailyReminder is mid-loop aborts remaining slots and leaves zero active reminders',
      () async {
        final pauseAtSlot2 = Completer<void>();
        final reachedSlot2 = Completer<void>();
        var callCount = 0;

        fakePlugin.onZonedSchedule = (int id) async {
          callCount++;
          if (callCount == 3) {
            reachedSlot2.complete();
            await pauseAtSlot2.future;
          }
        };

        final scheduleFuture = service.scheduleDailyReminder(
          triggerTime: DateTime(2026, 8, 17, 21, 0),
        );
        await reachedSlot2.future;

        // Trigger sign-out cancellation while scheduleDailyReminder is paused.
        final cancelFuture = service.cancelDailyReminder();
        pauseAtSlot2.complete();

        await Future.wait([scheduleFuture, cancelFuture]);

        expect(service.isReminderScheduled, isFalse);
        expect(service.scheduledReminderTime, isNull);
        expect(fakePlugin.activeScheduledIds, isEmpty);
        expect(
          callCount,
          lessThan(LocalNotificationService.dailyReminderWindowDays),
        );
      },
    );
  });

  group(
    'LocalNotificationService - Reminder Schedule Sync (syncReminderSchedule)',
    () {
      test('cancels daily reminder when chartId is null', () async {
        final triggerTime = DateTime(2026, 8, 17, 21, 0);
        await service.scheduleDailyReminder(triggerTime: triggerTime);
        expect(service.isReminderScheduled, isTrue);

        await service.syncReminderSchedule(
          chartId: null,
          reminderEnabled: true,
          isTodayLogged: false,
        );

        expect(service.isReminderScheduled, isFalse);
        expect(service.scheduledReminderTime, isNull);
        expect(
          fakePlugin.cancelledNotificationIds,
          contains(LocalNotificationService.dailyReminderNotificationId),
        );
      });

      test('cancels daily reminder when reminderEnabled is false', () async {
        final triggerTime = DateTime(2026, 8, 17, 21, 0);
        await service.scheduleDailyReminder(triggerTime: triggerTime);
        expect(service.isReminderScheduled, isTrue);

        await service.syncReminderSchedule(
          chartId: 'chart_abc',
          reminderEnabled: false,
          isTodayLogged: false,
        );

        expect(service.isReminderScheduled, isFalse);
        expect(service.scheduledReminderTime, isNull);
        expect(
          fakePlugin.cancelledNotificationIds,
          contains(LocalNotificationService.dailyReminderNotificationId),
        );
      });

      test(
        'computes and schedules next reminder when enabled and not logged today',
        () async {
          final now = DateTime(2026, 8, 17, 15, 0);

          await service.syncReminderSchedule(
            chartId: 'chart_abc',
            reminderEnabled: true,
            isTodayLogged: false,
            now: now,
            role: UserRole.wife,
          );

          expect(service.isReminderScheduled, isTrue);
          expect(service.scheduledReminderTime, DateTime(2026, 8, 17, 21, 0));
          expect(
            fakePlugin.scheduledNotifications.length,
            LocalNotificationService.dailyReminderWindowDays,
          );
        },
      );

      test(
        'computes and schedules rolling reminder starting tomorrow when already logged today',
        () async {
          final now = DateTime(2026, 8, 17, 15, 0);

          await service.syncReminderSchedule(
            chartId: 'chart_abc',
            reminderEnabled: true,
            isTodayLogged: true,
            now: now,
            role: UserRole.husband,
          );

          expect(service.isReminderScheduled, isTrue);
          expect(service.scheduledReminderTime, DateTime(2026, 8, 18, 21, 0));
          expect(
            fakePlugin.scheduledNotifications.length,
            LocalNotificationService.dailyReminderWindowDays,
          );
          expect(fakePlugin.scheduledNotifications.first.scheduledDate.day, 18);
          expect(fakePlugin.scheduledNotifications[1].scheduledDate.day, 19);
          expect(
            fakePlugin.scheduledNotifications.first.body,
            CycleNotificationFormatter.dailyLoggingReminder(
              UserRole.husband,
            ).body,
          );
        },
      );
    },
  );

  group('LocalNotificationService - Immediate & Cycle Phase Notifications', () {
    test(
      'showNotification dispatches alert on cycle_pattern_alerts channel',
      () async {
        await service.showNotification(
          id: 12345,
          title: 'Custom Alert Title',
          body: 'Custom Alert Body',
        );

        expect(fakePlugin.shownNotifications.length, 1);
        final record = fakePlugin.shownNotifications.first;
        expect(record.id, 12345);
        expect(record.title, 'Custom Alert Title');
        expect(record.body, 'Custom Alert Body');

        final android = record.notificationDetails?.android;
        expect(android, isNotNull);
        expect(
          android!.channelId,
          LocalNotificationService.cycleAlertChannelId,
        );
        expect(
          android.channelName,
          LocalNotificationService.cycleAlertChannelName,
        );
        expect(
          android.channelDescription,
          LocalNotificationService.cycleAlertChannelDescription,
        );
        expect(android.importance, Importance.high);
        expect(android.priority, Priority.high);

        final ios = record.notificationDetails?.iOS;
        expect(ios, isNotNull);
        expect(ios!.presentAlert, isTrue);
        expect(ios.presentBadge, isTrue);
        expect(ios.presentSound, isTrue);
      },
    );

    test('showNotification catches plugin errors gracefully', () async {
      fakePlugin.throwOnShow = true;

      await expectLater(
        service.showNotification(id: 1, title: 'T', body: 'B'),
        completes,
      );
    });

    test(
      'notifyFertilePattern dispatches notification 901 and deduplicates per day',
      () async {
        final now = DateTime(2026, 8, 20);

        // First dispatch for wife
        await service.notifyFertilePattern(role: UserRole.wife, now: now);
        expect(fakePlugin.shownNotifications.length, 1);
        expect(
          fakePlugin.shownNotifications.first.id,
          LocalNotificationService.fertilePatternNotificationId,
        );
        expect(
          fakePlugin.shownNotifications.first.title,
          CycleNotificationFormatter.fertilePatternMessage(UserRole.wife).title,
        );
        expect(
          fakePlugin.shownNotifications.first.body,
          CycleNotificationFormatter.fertilePatternMessage(UserRole.wife).body,
        );

        // Duplicate dispatch on same day should be skipped
        await service.notifyFertilePattern(role: UserRole.wife, now: now);
        expect(fakePlugin.shownNotifications.length, 1);

        // Force dispatch bypasses deduplication
        await service.notifyFertilePattern(
          role: UserRole.wife,
          now: now,
          force: true,
        );
        expect(fakePlugin.shownNotifications.length, 2);

        // Dispatch for husband has distinct deduplication key and message
        await service.notifyFertilePattern(role: UserRole.husband, now: now);
        expect(fakePlugin.shownNotifications.length, 3);
        expect(
          fakePlugin.shownNotifications.last.title,
          CycleNotificationFormatter.fertilePatternMessage(
            UserRole.husband,
          ).title,
        );
        expect(
          fakePlugin.shownNotifications.last.body,
          CycleNotificationFormatter.fertilePatternMessage(
            UserRole.husband,
          ).body,
        );
      },
    );

    test(
      'notifyPeakDay dispatches notification 902 with custom/fallback label and deduplicates',
      () async {
        final now = DateTime(2026, 8, 22);

        // Fallback label 'P' for wife
        await service.notifyPeakDay(role: UserRole.wife, now: now);
        expect(fakePlugin.shownNotifications.length, 1);
        expect(
          fakePlugin.shownNotifications.first.id,
          LocalNotificationService.peakDayNotificationId,
        );
        expect(
          fakePlugin.shownNotifications.first.title,
          CycleNotificationFormatter.peakDayMessage(UserRole.wife).title,
        );
        expect(
          fakePlugin.shownNotifications.first.body,
          CycleNotificationFormatter.peakDayMessage(UserRole.wife).body,
        );

        // Duplicate call with same label is deduplicated
        await service.notifyPeakDay(role: UserRole.wife, now: now);
        expect(fakePlugin.shownNotifications.length, 1);

        // Different label 'P+1' is not deduplicated
        await service.notifyPeakDay(
          role: UserRole.wife,
          peakLabel: 'P+1',
          now: now,
        );
        expect(fakePlugin.shownNotifications.length, 2);

        // Force flag bypasses deduplication
        await service.notifyPeakDay(
          role: UserRole.wife,
          peakLabel: 'P+1',
          now: now,
          force: true,
        );
        expect(fakePlugin.shownNotifications.length, 3);

        // Husband message
        await service.notifyPeakDay(
          role: UserRole.husband,
          peakLabel: 'P+2',
          now: now,
        );
        expect(fakePlugin.shownNotifications.length, 4);
        expect(
          fakePlugin.shownNotifications.last.title,
          CycleNotificationFormatter.peakDayMessage(
            UserRole.husband,
            peakLabel: 'P+2',
          ).title,
        );
        expect(
          fakePlugin.shownNotifications.last.body,
          CycleNotificationFormatter.peakDayMessage(
            UserRole.husband,
            peakLabel: 'P+2',
          ).body,
        );
      },
    );

    test(
      'notifyKindnessSupport dispatches notification 903 and deduplicates',
      () async {
        final now = DateTime(2026, 8, 23);

        // Wife kindness notification
        await service.notifyKindnessSupport(role: UserRole.wife, now: now);
        expect(fakePlugin.shownNotifications.length, 1);
        expect(
          fakePlugin.shownNotifications.first.id,
          LocalNotificationService.kindnessSupportNotificationId,
        );
        expect(
          fakePlugin.shownNotifications.first.title,
          CycleNotificationFormatter.kindnessSupportMessage(
            UserRole.wife,
          ).title,
        );
        expect(
          fakePlugin.shownNotifications.first.body,
          CycleNotificationFormatter.kindnessSupportMessage(UserRole.wife).body,
        );

        // Duplicate on same date
        await service.notifyKindnessSupport(role: UserRole.wife, now: now);
        expect(fakePlugin.shownNotifications.length, 1);

        // Force bypasses deduplication
        await service.notifyKindnessSupport(
          role: UserRole.wife,
          now: now,
          force: true,
        );
        expect(fakePlugin.shownNotifications.length, 2);

        // Husband kindness reminder
        await service.notifyKindnessSupport(role: UserRole.husband, now: now);
        expect(fakePlugin.shownNotifications.length, 3);
        expect(
          fakePlugin.shownNotifications.last.title,
          CycleNotificationFormatter.kindnessSupportMessage(
            UserRole.husband,
          ).title,
        );
        expect(
          fakePlugin.shownNotifications.last.body,
          CycleNotificationFormatter.kindnessSupportMessage(
            UserRole.husband,
          ).body,
        );
      },
    );

    test(
      'notifyBreastSelfExam dispatches notification 904 and deduplicates',
      () async {
        final now = DateTime(2026, 8, 24);

        // Wife BSE notification
        await service.notifyBreastSelfExam(role: UserRole.wife, now: now);
        expect(fakePlugin.shownNotifications.length, 1);
        expect(
          fakePlugin.shownNotifications.first.id,
          LocalNotificationService.breastSelfExamNotificationId,
        );
        expect(
          fakePlugin.shownNotifications.first.title,
          CycleNotificationFormatter.breastSelfExamMessage(UserRole.wife).title,
        );
        expect(
          fakePlugin.shownNotifications.first.body,
          CycleNotificationFormatter.breastSelfExamMessage(UserRole.wife).body,
        );

        // Duplicate on same date
        await service.notifyBreastSelfExam(role: UserRole.wife, now: now);
        expect(fakePlugin.shownNotifications.length, 1);

        // Force bypasses deduplication
        await service.notifyBreastSelfExam(
          role: UserRole.wife,
          now: now,
          force: true,
        );
        expect(fakePlugin.shownNotifications.length, 2);

        // Husband BSE notification
        await service.notifyBreastSelfExam(role: UserRole.husband, now: now);
        expect(fakePlugin.shownNotifications.length, 3);
        expect(
          fakePlugin.shownNotifications.last.title,
          CycleNotificationFormatter.breastSelfExamMessage(
            UserRole.husband,
          ).title,
        );
        expect(
          fakePlugin.shownNotifications.last.body,
          CycleNotificationFormatter.breastSelfExamMessage(
            UserRole.husband,
          ).body,
        );
      },
    );
  });

  group('LocalNotificationService - FCM Push Notifications & Tokens', () {
    test(
      'computeFcmNotificationId masks hash codes to distinct isolated range avoiding static IDs',
      () {
        expect(LocalNotificationService.computeFcmNotificationId(0), 10000);
        expect(LocalNotificationService.computeFcmNotificationId(12345), 22345);
        // Bit 31 set: in 32-bit signed int this would be negative, masked to 0
        expect(
          LocalNotificationService.computeFcmNotificationId(0x80000000),
          10000,
        );
        // Negative number masked to positive 31-bit integer
        expect(
          LocalNotificationService.computeFcmNotificationId(-1),
          10000 + (0x7FFFFFFF % 1000000),
        );
        expect(
          LocalNotificationService.computeFcmNotificationId(
            -9223372036854775808,
          ),
          10000,
        );
        // 64-bit Dart VM hash
        final masked = LocalNotificationService.computeFcmNotificationId(
          0x7FFFFFFFFFFFFFFF,
        );
        expect(masked >= 10000, isTrue);
        expect(masked < 1010000, isTrue);

        // Verify collision avoidance with static IDs (900-904)
        for (final staticId in [900, 901, 902, 903, 904]) {
          expect(masked != staticId, isTrue);
        }
      },
    );

    test(
      'setupFcmPushNotifications safely completes when Firebase is uninitialized',
      () async {
        expect(service.isFcmConfigured, isFalse);
        await expectLater(service.setupFcmPushNotifications(), completes);
        expect(service.isFcmConfigured, isFalse);
      },
    );

    test(
      'getFcmToken returns null safely when Firebase is uninitialized',
      () async {
        final token = await service.getFcmToken();
        expect(token, isNull);
      },
    );

    test(
      'setupFcmPushNotifications configures listeners and handles incoming messages',
      () async {
        final inMemoryDb = InMemoryDatabaseService();
        Services.db = inMemoryDb;

        final tokenController = StreamController<String>.broadcast();
        final messageController = StreamController<RemoteMessage>.broadcast();

        expect(service.isFcmConfigured, isFalse);

        await service.setupFcmPushNotifications(
          tokenRefreshStream: tokenController.stream,
          onMessageStream: messageController.stream,
          getToken: () async => 'initial_token_abc',
          requestPermission: () async {},
        );

        expect(service.isFcmConfigured, isTrue);
        expect(inMemoryDb.fcmTokens, contains('initial_token_abc'));

        // Token refresh stream
        tokenController.add('refreshed_token_xyz');
        await pumpEventQueue();
        expect(inMemoryDb.fcmTokens, contains('refreshed_token_xyz'));

        // Remote message stream
        const msg = RemoteMessage(
          notification: RemoteNotification(
            title: 'Fertile Window Notice',
            body: 'Phase updated today',
          ),
        );
        messageController.add(msg);
        await pumpEventQueue();

        expect(fakePlugin.shownNotifications.length, 1);
        final shown = fakePlugin.shownNotifications.first;
        expect(
          shown.id,
          LocalNotificationService.computeFcmNotificationId(msg.hashCode),
        );
        expect(shown.id >= 10000, isTrue);
        expect(shown.id < 1010000, isTrue);
        expect(shown.title, 'Fertile Window Notice');
        expect(shown.body, 'Phase updated today');

        await service.resetFcmForTesting();
        await tokenController.close();
        await messageController.close();
      },
    );

    test(
      'setupFcmPushNotifications is idempotent and does not duplicate listeners when re-invoked',
      () async {
        final inMemoryDb = InMemoryDatabaseService();
        Services.db = inMemoryDb;

        final tokenController = StreamController<String>.broadcast();
        final messageController = StreamController<RemoteMessage>.broadcast();

        int getTokenCallCount = 0;
        int requestPermissionCallCount = 0;

        Future<String?> mockGetToken() async {
          getTokenCallCount++;
          return 'token_test';
        }

        Future<void> mockRequestPermission() async {
          requestPermissionCallCount++;
        }

        // Initial setup
        await service.setupFcmPushNotifications(
          tokenRefreshStream: tokenController.stream,
          onMessageStream: messageController.stream,
          getToken: mockGetToken,
          requestPermission: mockRequestPermission,
        );

        expect(service.isFcmConfigured, isTrue);
        expect(getTokenCallCount, 1);
        expect(requestPermissionCallCount, 1);

        // Multiple subsequent calls (simulating dashboard screen re-mounts)
        await service.setupFcmPushNotifications(
          tokenRefreshStream: tokenController.stream,
          onMessageStream: messageController.stream,
          getToken: mockGetToken,
          requestPermission: mockRequestPermission,
        );
        await service.setupFcmPushNotifications(
          tokenRefreshStream: tokenController.stream,
          onMessageStream: messageController.stream,
          getToken: mockGetToken,
          requestPermission: mockRequestPermission,
        );

        // Should NOT have run setup logic again
        expect(getTokenCallCount, 1);
        expect(requestPermissionCallCount, 1);

        // Emit single message and assert only 1 notification is dispatched
        const msg = RemoteMessage(
          notification: RemoteNotification(
            title: 'Cycle Alert Single',
            body: 'Only once',
          ),
        );
        messageController.add(msg);
        await pumpEventQueue();

        expect(fakePlugin.shownNotifications.length, 1);
        expect(fakePlugin.shownNotifications.first.title, 'Cycle Alert Single');

        await service.resetFcmForTesting();
        await tokenController.close();
        await messageController.close();
      },
    );

    test(
      'setupFcmPushNotifications handles concurrent in-flight invocations without duplicate registration',
      () async {
        final inMemoryDb = InMemoryDatabaseService();
        Services.db = inMemoryDb;

        final tokenController = StreamController<String>.broadcast();
        final messageController = StreamController<RemoteMessage>.broadcast();

        int getTokenCallCount = 0;
        int requestPermissionCallCount = 0;
        final completer = Completer<String?>();

        Future<String?> mockGetToken() async {
          getTokenCallCount++;
          return completer.future;
        }

        Future<void> mockRequestPermission() async {
          requestPermissionCallCount++;
        }

        // Launch concurrent in-flight calls
        final future1 = service.setupFcmPushNotifications(
          tokenRefreshStream: tokenController.stream,
          onMessageStream: messageController.stream,
          getToken: mockGetToken,
          requestPermission: mockRequestPermission,
        );
        final future2 = service.setupFcmPushNotifications(
          tokenRefreshStream: tokenController.stream,
          onMessageStream: messageController.stream,
          getToken: mockGetToken,
          requestPermission: mockRequestPermission,
        );

        // Pump event queue so future1 advances through requestPermission to getToken
        await pumpEventQueue();

        // While future1 is waiting on completer, future2 was invoked and returned early
        expect(getTokenCallCount, 1);
        expect(requestPermissionCallCount, 1);

        completer.complete('concurrent_token');
        await Future.wait([future1, future2]);

        expect(service.isFcmConfigured, isTrue);
        expect(getTokenCallCount, 1);
        expect(requestPermissionCallCount, 1);
        expect(inMemoryDb.fcmTokens, contains('concurrent_token'));

        // Emit single message and assert only 1 notification is dispatched
        const msg = RemoteMessage(
          notification: RemoteNotification(
            title: 'Concurrent Test',
            body: 'Only once',
          ),
        );
        messageController.add(msg);
        await pumpEventQueue();

        expect(fakePlugin.shownNotifications.length, 1);
        expect(fakePlugin.shownNotifications.first.title, 'Concurrent Test');

        await service.resetFcmForTesting();
        await tokenController.close();
        await messageController.close();
      },
    );

    test(
      'resetFcmForTesting cancels active subscriptions and resets configured state',
      () async {
        final inMemoryDb = InMemoryDatabaseService();
        Services.db = inMemoryDb;

        final tokenController = StreamController<String>.broadcast();
        final messageController = StreamController<RemoteMessage>.broadcast();

        await service.setupFcmPushNotifications(
          tokenRefreshStream: tokenController.stream,
          onMessageStream: messageController.stream,
          getToken: () async => 'token_1',
          requestPermission: () async {},
        );

        expect(service.isFcmConfigured, isTrue);

        // Reset FCM
        await service.resetFcmForTesting();
        expect(service.isFcmConfigured, isFalse);

        // Further message emissions on old stream should NOT trigger notifications
        const msg = RemoteMessage(
          notification: RemoteNotification(
            title: 'After Reset',
            body: 'Should not show',
          ),
        );
        messageController.add(msg);
        await pumpEventQueue();

        expect(fakePlugin.shownNotifications, isEmpty);

        await tokenController.close();
        await messageController.close();
      },
    );

    test(
      'setupFcmPushNotifications catches errors gracefully and leaves isFcmConfigured false for retry',
      () async {
        final tokenController = StreamController<String>.broadcast();
        final messageController = StreamController<RemoteMessage>.broadcast();

        // Setup fails on first attempt
        await service.setupFcmPushNotifications(
          tokenRefreshStream: tokenController.stream,
          onMessageStream: messageController.stream,
          getToken: () async => throw Exception('FCM token network failure'),
          requestPermission: () async {},
        );

        expect(service.isFcmConfigured, isFalse);

        // Retry succeeds
        await service.setupFcmPushNotifications(
          tokenRefreshStream: tokenController.stream,
          onMessageStream: messageController.stream,
          getToken: () async => 'recovered_token',
          requestPermission: () async {},
        );

        expect(service.isFcmConfigured, isTrue);

        await service.resetFcmForTesting();
        await tokenController.close();
        await messageController.close();
      },
    );

    test(
      'setupFcmPushNotifications safely handles stream errors and keeps processing',
      () async {
        final inMemoryDb = InMemoryDatabaseService();
        Services.db = inMemoryDb;

        final tokenController = StreamController<String>.broadcast();
        final messageController = StreamController<RemoteMessage>.broadcast();

        await service.setupFcmPushNotifications(
          tokenRefreshStream: tokenController.stream,
          onMessageStream: messageController.stream,
          getToken: () async => 'initial_token',
          requestPermission: () async {},
        );
        expect(service.isFcmConfigured, isTrue);

        tokenController.addError(Exception('token stream failure'));
        messageController.addError(Exception('message stream failure'));
        await pumpEventQueue();

        // Subsequent events are still handled.
        tokenController.add('token_after_error');
        messageController.add(
          const RemoteMessage(
            notification: RemoteNotification(
              title: 'After Error',
              body: 'Still works',
            ),
          ),
        );
        await pumpEventQueue();

        expect(fakePlugin.shownNotifications.length, 1);
        expect(fakePlugin.shownNotifications.first.title, 'After Error');

        await service.resetFcmForTesting();
        await tokenController.close();
        await messageController.close();
      },
    );

    test(
      'setupFcmPushNotifications safely succeeds with partial custom delegates when Firebase is uninitialized',
      () async {
        final inMemoryDb = InMemoryDatabaseService();
        Services.db = inMemoryDb;

        // Provide only getToken without requestPermission or streams
        await service.setupFcmPushNotifications(
          getToken: () async => 'partial_custom_token',
        );

        expect(service.isFcmConfigured, isTrue);
        expect(inMemoryDb.fcmTokens, contains('partial_custom_token'));

        await service.resetFcmForTesting();
      },
    );

    test(
      'setupFcmPushNotifications routes data-only encrypted_chart_update foreground messages to onEncryptedChartUpdate without blank alerts',
      () async {
        final inMemoryDb = InMemoryDatabaseService();
        Services.db = inMemoryDb;

        final messageController = StreamController<RemoteMessage>.broadcast();
        final capturedPayloads = <Map<String, dynamic>>[];

        await service.setupFcmPushNotifications(
          onMessageStream: messageController.stream,
          getToken: () async => 'android_token_1',
          requestPermission: () async {},
          onEncryptedChartUpdate: (data) async {
            capturedPayloads.add(data);
            return true;
          },
        );

        messageController.add(
          const RemoteMessage(
            data: {
              'type': 'encrypted_chart_update',
              'chartId': 'chart_e2ee_1',
              'cycleDocId': 'cycle_uuid_99',
              'eventId': 'evt_fg_1',
            },
          ),
        );
        await pumpEventQueue();

        expect(capturedPayloads.length, equals(1));
        expect(capturedPayloads.first['chartId'], equals('chart_e2ee_1'));
        expect(capturedPayloads.first['cycleDocId'], equals('cycle_uuid_99'));
        expect(fakePlugin.shownNotifications, isEmpty);

        await service.resetFcmForTesting();
        await messageController.close();
      },
    );

    test(
      'teardownFcmPushNotifications and user UID changes allow subsequent users to re-register FCM tokens',
      () async {
        final dbUserA = InMemoryDatabaseService();
        Services.db = dbUserA;

        await service.setupFcmPushNotifications(
          getToken: () async => 'shared_device_token',
          requestPermission: () async {},
        );
        expect(service.isFcmConfigured, isTrue);
        expect(dbUserA.fcmTokens, contains('shared_device_token'));

        // Explicit teardown (called during Services.signOut) resets state.
        await service.teardownFcmPushNotifications();
        expect(service.isFcmConfigured, isFalse);

        // Next user signs in and registers the same device token cleanly.
        final dbUserB = InMemoryDatabaseService();
        Services.db = dbUserB;
        await service.setupFcmPushNotifications(
          getToken: () async => 'shared_device_token',
          requestPermission: () async {},
        );
        expect(service.isFcmConfigured, isTrue);
        expect(dbUserB.fcmTokens, contains('shared_device_token'));

        // Even without explicit teardown, switching to a different UID re-registers.
        final dbUserC = InMemoryDatabaseService()
          ..setMockCurrentUser(
            MockUser(uid: 'user_c', email: 'user_c@example.com'),
          );
        Services.db = dbUserC;
        await service.setupFcmPushNotifications(
          getToken: () async => 'shared_device_token',
          requestPermission: () async {},
        );
        expect(dbUserC.fcmTokens, contains('shared_device_token'));

        await service.resetFcmForTesting();
      },
    );
  });
}
