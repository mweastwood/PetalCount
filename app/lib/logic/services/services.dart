import 'package:core/core.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import '../app_route_manager.dart';
import 'database_service.dart';
import 'notification/notification_service.dart';
import 'security/app_lock_service.dart';
import 'security/key_manager_service.dart';
import 'security/key_store_service.dart';
import 'security/passkey_prf_service.dart';

class Services {
  static DatabaseService db = InMemoryDatabaseService();
  static NotificationService notifications = InMemoryNotificationService();
  static KeyStoreService keyStore = InMemoryKeyStoreService();
  static AppLockService appLock = const UnsupportedAppLockService();
  static PasskeyPrfService passkeyPrf = const UnsupportedPasskeyPrfService();
  static KeyManagerService keyManager = NoOpKeyManagerService();
  static final AppLogger logger = AppLogger(
    logPrinter: (message) => debugPrint(message),
  );
  static bool get loggerInitialized => true;

  static Future<void> init({
    DatabaseService? dbService,
    NotificationService? notificationService,
    KeyStoreService? keyStoreService,
    AppLockService? appLockService,
    PasskeyPrfService? passkeyPrfService,
    KeyManagerService? keyManagerService,
  }) async {
    final binding = WidgetsFlutterBinding.ensureInitialized();
    final isRealAppBinding = binding is WidgetsFlutterBinding;

    try {
      if (keyStoreService != null) {
        keyStore = keyStoreService;
      } else if (isRealAppBinding) {
        keyStore = SecureKeyStoreService(logger: logger);
      } else {
        keyStore = InMemoryKeyStoreService();
      }
      // Pre-warm App Lock preference so AppLockGate knows synchronously before
      // the first frame whether to show the lock screen on cold start.
      await keyStore.isAppLockEnabled();
    } on MissingPluginException {
      keyStore = InMemoryKeyStoreService();
      logger.debug(
        'Secure storage plugin unavailable; using InMemoryKeyStoreService.',
        category: 'security',
      );
    } on UnsupportedError catch (e, st) {
      // e.g. WebCrypto unavailable in a non-HTTPS browser context.
      keyStore = InMemoryKeyStoreService();
      logger.warning(
        'Secure storage unsupported in current environment; using InMemoryKeyStoreService',
        category: 'security',
        error: e,
        stackTrace: st,
      );
    } catch (e, st) {
      // Preserve SecureKeyStoreService with uncached App Lock state on
      // transient storage errors so AppLockGate fails closed and retries.
      logger.error(
        'Transient error pre-warming KeyStoreService; retaining service in fail-closed state',
        category: 'security',
        error: e,
        stackTrace: st,
      );
    }

    try {
      if (appLockService != null) {
        appLock = appLockService;
      } else if (isRealAppBinding) {
        appLock = LocalAuthAppLockService(logger: logger);
      } else {
        appLock = const UnsupportedAppLockService();
      }
    } catch (e, st) {
      appLock = const UnsupportedAppLockService();
      logger.error(
        'Exception initializing AppLockService, falling back to UnsupportedAppLockService',
        category: 'security',
        error: e,
        stackTrace: st,
      );
    }

    try {
      if (passkeyPrfService != null) {
        passkeyPrf = passkeyPrfService;
      } else if (isRealAppBinding) {
        passkeyPrf = PluginPasskeyPrfService(logger: logger);
      } else {
        passkeyPrf = const UnsupportedPasskeyPrfService();
      }
    } catch (e, st) {
      passkeyPrf = const UnsupportedPasskeyPrfService();
      logger.error(
        'Exception initializing PasskeyPrfService, falling back to UnsupportedPasskeyPrfService',
        category: 'security',
        error: e,
        stackTrace: st,
      );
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
      if (keyManagerService != null) {
        keyManager = keyManagerService;
      } else if (db is FirebaseDatabaseService) {
        final fbDb = db as FirebaseDatabaseService;
        keyManager = KeyManagerService(
          keyStore: keyStore,
          passkeyPrf: passkeyPrf,
          remoteStore: FirestoreUserKeyRemoteStore(firestore: fbDb.firestore),
          logger: logger,
        );
      } else {
        keyManager = NoOpKeyManagerService();
      }
      if (db is FirebaseDatabaseService) {
        (db as FirebaseDatabaseService).attachKeyManager(keyManager);
      }
    } catch (e, st) {
      if (db is FirebaseDatabaseService) {
        // Fail closed in cloud mode — never fall back to NoOpKeyManagerService
        // which would bypass E2EE key onboarding/unlock enforcement.
        keyManager = KeyManagerService.failed(
          keyStore: keyStore,
          passkeyPrf: passkeyPrf,
          errorMessage:
              'Could not initialize encryption key manager. Please restart '
              'the app or sign in again.',
          logger: logger,
        );
        (db as FirebaseDatabaseService).attachKeyManager(keyManager);
      } else {
        keyManager = NoOpKeyManagerService();
      }
      logger.error(
        'Exception initializing KeyManagerService',
        category: 'security',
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

  static Future<void>? _pendingCloudKeyClear;

  /// Clears cached cloud encryption keys and tracks the in-flight operation so
  /// callers like [AuthGate] can await completion before reading keys for a
  /// subsequent sign-in.
  static Future<void> clearCloudKeysTracked() {
    final tracked = keyStore.clearCloudKeys().catchError((
      Object e,
      StackTrace st,
    ) {
      logger.error(
        'Failed to clear cached cloud keys',
        category: 'security',
        error: e,
        stackTrace: st,
      );
    });
    _pendingCloudKeyClear = tracked;
    return tracked.whenComplete(() {
      if (identical(_pendingCloudKeyClear, tracked)) {
        _pendingCloudKeyClear = null;
      }
    });
  }

  /// Waits for any in-flight cloud key cleanup triggered by sign-out or an
  /// auth state drop before reading keys for a newly signed-in user.
  static Future<void> awaitPendingCloudKeyClear() async {
    final pending = _pendingCloudKeyClear;
    if (pending != null) {
      try {
        await pending;
      } catch (_) {}
    }
  }

  /// Centralized sign-out that always locks in-memory keys and wipes cached
  /// cloud encryption keys before signing out of [db], guaranteeing sign-out
  /// completes even if key-store cleanup encounters a platform error.
  static Future<void> signOut() async {
    try {
      AppRouteManager.clearPendingPairingPayload();
      // Remove this device's FCM token while the user is still authenticated
      // so Firestore security rules permit updating users/{uid} and the
      // signed-out device stops receiving pushes for the previous account.
      try {
        final token = await notifications.getFcmToken();
        if (token != null && token.isNotEmpty) {
          await db.removeFcmToken(token);
        }
      } catch (e, st) {
        logger.warning(
          'Failed to remove FCM token during sign-out',
          category: 'notification',
          error: e,
          stackTrace: st,
        );
      }
      keyManager.lock();
      if (db is FirebaseDatabaseService) {
        (db as FirebaseDatabaseService).clearEncryptionCaches();
      }
      await clearCloudKeysTracked();
      try {
        await notifications.cancelDailyReminder();
      } catch (_) {}
      try {
        await notifications.teardownFcmPushNotifications();
      } catch (_) {}
    } catch (e, st) {
      logger.error(
        'Failed to clear cached cloud keys during sign-out',
        category: 'security',
        error: e,
        stackTrace: st,
      );
    } finally {
      await db.signOut();
    }
  }
}
