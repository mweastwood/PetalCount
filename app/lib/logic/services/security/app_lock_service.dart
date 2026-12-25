import 'package:core/core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';

/// Abstraction over platform Biometric / Device PIN authentication so
/// [AppLockGate] and [SecuritySettingsCard] remain fully unit-testable.
abstract class AppLockService {
  /// Returns `true` if this device supports biometric or device-credential
  /// (PIN / pattern / passcode) authentication.
  Future<bool> isSupported();

  /// Prompts the user to authenticate using biometrics or device credentials.
  ///
  /// Returns `true` only when authentication succeeds. Returns `false` if the
  /// user cancels, authentication fails, or the platform does not support local
  /// authentication.
  Future<bool> authenticate({required String reason});
}

/// Platform [AppLockService] backed by `local_auth`.
class LocalAuthAppLockService implements AppLockService {
  final LocalAuthentication _localAuth;
  final AppLogger? logger;
  final bool _isWebOverride;

  LocalAuthAppLockService({
    LocalAuthentication? localAuth,
    this.logger,
    bool? isWebOverride,
  }) : _localAuth = localAuth ?? LocalAuthentication(),
       _isWebOverride = isWebOverride ?? kIsWeb;

  @override
  Future<bool> isSupported() async {
    if (_isWebOverride) return false;
    try {
      final deviceSupported = await _localAuth.isDeviceSupported();
      if (deviceSupported) return true;
      return await _localAuth.canCheckBiometrics;
    } on LocalAuthException catch (e) {
      logger?.warning(
        'Local auth capability check failed',
        category: 'security',
        metadata: {'code': e.code.name},
      );
      return false;
    } on PlatformException catch (e) {
      logger?.warning(
        'Platform exception checking local auth capability',
        category: 'security',
        metadata: {'code': e.code},
      );
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> authenticate({required String reason}) async {
    if (_isWebOverride || reason.trim().isEmpty) return false;
    try {
      return await _localAuth.authenticate(
        localizedReason: reason,
        biometricOnly: false,
        sensitiveTransaction: true,
        persistAcrossBackgrounding: true,
      );
    } on LocalAuthException catch (e) {
      logger?.info(
        'Local authentication did not succeed',
        category: 'security',
        metadata: {'code': e.code.name},
      );
      return false;
    } on PlatformException catch (e) {
      logger?.warning(
        'Platform exception during local authentication',
        category: 'security',
        metadata: {'code': e.code},
      );
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}

/// No-op [AppLockService] used on unsupported platforms and as the safe
/// default in headless unit/widget tests.
class UnsupportedAppLockService implements AppLockService {
  const UnsupportedAppLockService();

  @override
  Future<bool> isSupported() async => false;

  @override
  Future<bool> authenticate({required String reason}) async => false;
}
