import 'package:core/core.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/widgets.dart';
import 'database_service.dart';
import 'notification/notification_service.dart';
import 'security/app_lock_service.dart';
import 'security/key_store_service.dart';

class Services {
  static DatabaseService db = InMemoryDatabaseService();
  static NotificationService notifications = InMemoryNotificationService();
  static KeyStoreService keyStore = InMemoryKeyStoreService();
  static AppLockService appLock = const UnsupportedAppLockService();
  static final AppLogger logger = AppLogger(
    logPrinter: (message) => debugPrint(message),
  );
  static bool get loggerInitialized => true;

  static Future<void> init({
    DatabaseService? dbService,
    NotificationService? notificationService,
    KeyStoreService? keyStoreService,
    AppLockService? appLockService,
  }) async {
    WidgetsFlutterBinding.ensureInitialized();
    try {
      if (keyStoreService != null) {
        keyStore = keyStoreService;
      } else if (Firebase.apps.isNotEmpty) {
        keyStore = SecureKeyStoreService(logger: logger);
      } else {
        keyStore = InMemoryKeyStoreService();
      }
      // Pre-warm App Lock preference so AppLockGate knows synchronously before
      // the first frame whether to show the lock screen on cold start.
      await keyStore.isAppLockEnabled();
    } catch (e, st) {
      keyStore = InMemoryKeyStoreService();
      logger.error(
        'Exception initializing KeyStoreService, falling back to InMemoryKeyStoreService',
        category: 'security',
        error: e,
        stackTrace: st,
      );
    }

    if (appLockService != null) {
      appLock = appLockService;
    } else if (Firebase.apps.isNotEmpty) {
      appLock = LocalAuthAppLockService(logger: logger);
    } else {
      appLock = const UnsupportedAppLockService();
    }

    try {
      if (dbService != null) {
        db = dbService;
      } else if (Firebase.apps.isNotEmpty) {
        db = FirebaseDatabaseService();
        logger.info(
          'Firebase initialized and FirebaseDatabaseService selected.',
          category: 'init',
        );
      } else {
        db = InMemoryDatabaseService();
        logger.info(
          'Firebase not initialized. Falling back to InMemoryDatabaseService.',
          category: 'init',
        );
      }
    } catch (e, st) {
      db = InMemoryDatabaseService();
      logger.error(
        'Exception initializing services, falling back to InMemoryDatabaseService',
        category: 'init',
        error: e,
        stackTrace: st,
      );
    }

    try {
      if (notificationService != null) {
        notifications = notificationService;
      } else if (Firebase.apps.isNotEmpty) {
        notifications = LocalNotificationService();
      } else {
        notifications = InMemoryNotificationService();
      }
      await notifications.init();
      logger.info('NotificationService initialized.', category: 'init');
    } catch (e, st) {
      notifications = InMemoryNotificationService();
      await notifications.init();
      logger.error(
        'Exception initializing NotificationService, falling back to InMemoryNotificationService',
        category: 'init',
        error: e,
        stackTrace: st,
      );
    }
  }
}
