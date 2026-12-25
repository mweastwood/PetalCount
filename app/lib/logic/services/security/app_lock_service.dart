import 'package:core/core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';

/// Capability status returned by [AppLockService.checkAvailability].
enum AppLockAvailability {
  /// Device has biometrics or OS screen-lock credentials configured.
  available,

  /// Device/platform genuinely lacks local authentication or OS credentials.
  unavailable,

  /// Capability check failed transiently; callers must fail closed.
  error,
}

/// Outcome returned by [AppLockService.authenticateWithOutcome].
enum AppLockAuthOutcome {
  /// User successfully verified via biometrics or device PIN/passcode.
  authenticated,

  /// User canceled or failed verification.
  canceledOrFailed,

  /// Device has no screen-lock credentials/biometrics enrolled anymore.
  noCredentialsSet,

  /// A transient OS/hardware/lockout error occurred; callers must fail closed.
  transientError,
}

/// Abstraction over platform Biometric / Device PIN authentication so
/// [AppLockGate] and [SecuritySettingsCard] remain fully unit-testable.
abstract class AppLockService {
  /// Returns `true` while an OS authentication sheet initiated through this
  /// service is currently in flight, allowing [AppLockGate] to ignore
  /// lifecycle transitions caused by the prompt itself (including Settings
  /// confirmation prompts).
  bool get isAuthenticating;

  /// Checks whether this device supports biometric or device-credential
  /// authentication, distinguishing genuine unavailability from transient
  /// errors so callers never fail open.
  Future<AppLockAvailability> checkAvailability();

  /// Convenience wrapper returning `true` only when [checkAvailability]
  /// reports [AppLockAvailability.available].
  Future<bool> isSupported();

  /// Prompts the user to authenticate using biometrics or device credentials
  /// and returns a typed [AppLockAuthOutcome].
  Future<AppLockAuthOutcome> authenticateWithOutcome({required String reason});

  /// Convenience wrapper returning `true` only when [authenticateWithOutcome]
  /// succeeds with [AppLockAuthOutcome.authenticated].
  Future<bool> authenticate({required String reason});
}

/// Platform [AppLockService] backed by `local_auth`.
class LocalAuthAppLockService implements AppLockService {
  final LocalAuthentication _localAuth;
  final AppLogger? logger;
  final bool _isWebOverride;
  bool _isAuthenticating = false;

  LocalAuthAppLockService({
    LocalAuthentication? localAuth,
    this.logger,
    bool? isWebOverride,
  }) : _localAuth = localAuth ?? LocalAuthentication(),
       _isWebOverride = isWebOverride ?? kIsWeb;

  @override
  bool get isAuthenticating => _isAuthenticating;

  @override
  Future<AppLockAvailability> checkAvailability() async {
    if (_isWebOverride) return AppLockAvailability.unavailable;
    try {
      // Rely solely on `isDeviceSupported()` — it accurately checks whether
      // device credentials (PIN/passcode) or biometrics are actually usable,
      // unlike `canCheckBiometrics` which on Android returns true for un-enrolled
      // hardware sensors.
      final supported = await _localAuth.isDeviceSupported();
      return supported
          ? AppLockAvailability.available
          : AppLockAvailability.unavailable;
    } on LocalAuthException catch (e) {
      logger?.warning(
        'Local auth capability check failed',
        category: 'security',
        metadata: {'code': e.code.name},
      );
      if (e.code == LocalAuthExceptionCode.noCredentialsSet ||
          e.code == LocalAuthExceptionCode.noBiometricsEnrolled ||
          e.code == LocalAuthExceptionCode.noBiometricHardware) {
        return AppLockAvailability.unavailable;
      }
      return AppLockAvailability.error;
    } on PlatformException catch (e) {
      logger?.warning(
        'Platform exception checking local auth capability',
        category: 'security',
        metadata: {'code': e.code},
      );
      return AppLockAvailability.error;
    } on MissingPluginException {
      return AppLockAvailability.unavailable;
    }
  }

  @override
  Future<bool> isSupported() async {
    return (await checkAvailability()) == AppLockAvailability.available;
  }

  @override
  Future<AppLockAuthOutcome> authenticateWithOutcome({
    required String reason,
  }) async {
    if (_isWebOverride || reason.trim().isEmpty) {
      return AppLockAuthOutcome.canceledOrFailed;
    }
    _isAuthenticating = true;
    try {
      final success = await _localAuth.authenticate(
        localizedReason: reason,
        biometricOnly: false,
        sensitiveTransaction: true,
        persistAcrossBackgrounding: true,
      );
      return success
          ? AppLockAuthOutcome.authenticated
          : AppLockAuthOutcome.canceledOrFailed;
    } on LocalAuthException catch (e) {
      logger?.info(
        'Local authentication did not succeed',
        category: 'security',
        metadata: {'code': e.code.name},
      );
      if (e.code == LocalAuthExceptionCode.noCredentialsSet) {
        return AppLockAuthOutcome.noCredentialsSet;
      }
      if (e.code == LocalAuthExceptionCode.userCanceled ||
          e.code == LocalAuthExceptionCode.systemCanceled) {
        return AppLockAuthOutcome.canceledOrFailed;
      }
      return AppLockAuthOutcome.transientError;
    } on PlatformException catch (e) {
      logger?.warning(
        'Platform exception during local authentication',
        category: 'security',
        metadata: {'code': e.code},
      );
      return AppLockAuthOutcome.transientError;
    } on MissingPluginException {
      return AppLockAuthOutcome.noCredentialsSet;
    } finally {
      _isAuthenticating = false;
    }
  }

  @override
  Future<bool> authenticate({required String reason}) async {
    return (await authenticateWithOutcome(reason: reason)) ==
        AppLockAuthOutcome.authenticated;
  }
}

/// No-op [AppLockService] used on unsupported platforms and as the safe
/// default in headless unit/widget tests.
class UnsupportedAppLockService implements AppLockService {
  const UnsupportedAppLockService();

  @override
  bool get isAuthenticating => false;

  @override
  Future<AppLockAvailability> checkAvailability() async =>
      AppLockAvailability.unavailable;

  @override
  Future<bool> isSupported() async => false;

  @override
  Future<AppLockAuthOutcome> authenticateWithOutcome({
    required String reason,
  }) async => AppLockAuthOutcome.noCredentialsSet;

  @override
  Future<bool> authenticate({required String reason}) async => false;
}
