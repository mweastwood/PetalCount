import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_auth/local_auth.dart';
import 'package:petal_count/logic/logic.dart';

class _StubLocalAuth extends LocalAuthentication {
  final bool deviceSupported;
  final bool biometricsCapable;
  final bool authResult;
  final Object? supportError;
  final Object? authError;
  Completer<bool>? pendingAuth;

  _StubLocalAuth({
    this.deviceSupported = false,
    this.biometricsCapable = false,
    this.authResult = false,
    this.supportError,
    this.authError,
  });

  @override
  Future<bool> isDeviceSupported() async {
    if (supportError != null) throw supportError!;
    return deviceSupported;
  }

  @override
  Future<bool> get canCheckBiometrics async {
    if (supportError != null) throw supportError!;
    return biometricsCapable;
  }

  @override
  Future<bool> authenticate({
    required String localizedReason,
    Iterable<Object> authMessages = const <Object>[],
    bool biometricOnly = false,
    bool sensitiveTransaction = true,
    bool persistAcrossBackgrounding = false,
  }) async {
    if (pendingAuth != null) {
      return pendingAuth!.future;
    }
    if (authError != null) throw authError!;
    return authResult;
  }
}

void main() {
  group('AppLockService Unit Tests', () {
    test(
      'UnsupportedAppLockService always reports unavailable and false',
      () async {
        const service = UnsupportedAppLockService();
        expect(service.isAuthenticating, isFalse);
        expect(
          await service.checkAvailability(),
          AppLockAvailability.unavailable,
        );
        expect(await service.isSupported(), isFalse);
        expect(
          await service.authenticateWithOutcome(reason: 'Unlock'),
          AppLockAuthOutcome.noCredentialsSet,
        );
        expect(await service.authenticate(reason: 'Unlock'), isFalse);
      },
    );

    test('LocalAuthAppLockService reports unavailable on web', () async {
      final service = LocalAuthAppLockService(
        localAuth: _StubLocalAuth(deviceSupported: true, authResult: true),
        isWebOverride: true,
      );
      expect(
        await service.checkAvailability(),
        AppLockAvailability.unavailable,
      );
      expect(await service.isSupported(), isFalse);
      expect(await service.authenticate(reason: 'Unlock'), isFalse);
    });

    test(
      'LocalAuthAppLockService relies solely on isDeviceSupported (does not fall back to canCheckBiometrics) and tracks isAuthenticating',
      () async {
        final stub = _StubLocalAuth(deviceSupported: true, authResult: true);
        final service = LocalAuthAppLockService(
          localAuth: stub,
          isWebOverride: false,
        );
        expect(
          await service.checkAvailability(),
          AppLockAvailability.available,
        );
        expect(await service.isSupported(), isTrue);
        expect(await service.authenticate(reason: '   '), isFalse);

        // Verify isAuthenticating is true while prompt is in flight and resets after
        stub.pendingAuth = Completer<bool>();
        final authFuture = service.authenticateWithOutcome(reason: 'Unlock');
        expect(service.isAuthenticating, isTrue);
        stub.pendingAuth!.complete(true);
        expect(await authFuture, AppLockAuthOutcome.authenticated);
        expect(service.isAuthenticating, isFalse);

        // Hardware sensor present (canCheckBiometrics=true) with no lockscreen
        // credentials (isDeviceSupported=false) MUST report unavailable!
        final unEnrolledHardware = LocalAuthAppLockService(
          localAuth: _StubLocalAuth(
            deviceSupported: false,
            biometricsCapable: true,
          ),
          isWebOverride: false,
        );
        expect(
          await unEnrolledHardware.checkAvailability(),
          AppLockAvailability.unavailable,
        );
        expect(await unEnrolledHardware.isSupported(), isFalse);
      },
    );

    test(
      'LocalAuthAppLockService distinguishes genuine unavailability from transient errors',
      () async {
        final logger = AppLogger(maxCapacity: 20);

        // Genuine unavailability (noCredentialsSet / MissingPluginException)
        for (final error in <Object>[
          const LocalAuthException(
            code: LocalAuthExceptionCode.noCredentialsSet,
          ),
          MissingPluginException(),
        ]) {
          final service = LocalAuthAppLockService(
            localAuth: _StubLocalAuth(supportError: error),
            logger: logger,
            isWebOverride: false,
          );
          expect(
            await service.checkAvailability(),
            AppLockAvailability.unavailable,
          );
        }

        // Transient or biometric-only errors must report AppLockAvailability.error (fail closed)
        for (final error in <Object>[
          const LocalAuthException(
            code: LocalAuthExceptionCode.noBiometricsEnrolled,
          ),
          const LocalAuthException(
            code: LocalAuthExceptionCode.temporaryLockout,
          ),
          const LocalAuthException(code: LocalAuthExceptionCode.uiUnavailable),
          PlatformException(code: 'NotAvailable'),
        ]) {
          final service = LocalAuthAppLockService(
            localAuth: _StubLocalAuth(supportError: error, authError: error),
            logger: logger,
            isWebOverride: false,
          );
          expect(await service.checkAvailability(), AppLockAvailability.error);
          expect(
            await service.authenticateWithOutcome(reason: 'Unlock'),
            AppLockAuthOutcome.transientError,
          );
          expect(service.isAuthenticating, isFalse);
        }

        // User cancellation maps to canceledOrFailed
        final canceledService = LocalAuthAppLockService(
          localAuth: _StubLocalAuth(
            deviceSupported: true,
            authError: const LocalAuthException(
              code: LocalAuthExceptionCode.userCanceled,
            ),
          ),
          logger: logger,
          isWebOverride: false,
        );
        expect(
          await canceledService.authenticateWithOutcome(reason: 'Unlock'),
          AppLockAuthOutcome.canceledOrFailed,
        );

        // noCredentialsSet during authenticate maps to noCredentialsSet
        final noCredsAuth = LocalAuthAppLockService(
          localAuth: _StubLocalAuth(
            deviceSupported: true,
            authError: const LocalAuthException(
              code: LocalAuthExceptionCode.noCredentialsSet,
            ),
          ),
          logger: logger,
          isWebOverride: false,
        );
        expect(
          await noCredsAuth.authenticateWithOutcome(reason: 'Unlock'),
          AppLockAuthOutcome.noCredentialsSet,
        );
      },
    );
  });
}
