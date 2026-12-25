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
    if (authError != null) throw authError!;
    return authResult;
  }
}

void main() {
  group('AppLockService Unit Tests', () {
    test('UnsupportedAppLockService always returns false', () async {
      const service = UnsupportedAppLockService();
      expect(await service.isSupported(), isFalse);
      expect(await service.authenticate(reason: 'Unlock'), isFalse);
    });

    test('LocalAuthAppLockService returns false on web', () async {
      final service = LocalAuthAppLockService(
        localAuth: _StubLocalAuth(deviceSupported: true, authResult: true),
        isWebOverride: true,
      );
      expect(await service.isSupported(), isFalse);
      expect(await service.authenticate(reason: 'Unlock'), isFalse);
    });

    test(
      'LocalAuthAppLockService checks device support/biometrics and delegates authenticate',
      () async {
        final service = LocalAuthAppLockService(
          localAuth: _StubLocalAuth(deviceSupported: true, authResult: true),
          isWebOverride: false,
        );
        expect(await service.isSupported(), isTrue);
        expect(await service.authenticate(reason: 'Unlock'), isTrue);
        expect(await service.authenticate(reason: '   '), isFalse);

        final bioOnly = LocalAuthAppLockService(
          localAuth: _StubLocalAuth(
            deviceSupported: false,
            biometricsCapable: true,
            authResult: false,
          ),
          isWebOverride: false,
        );
        expect(await bioOnly.isSupported(), isTrue);
        expect(await bioOnly.authenticate(reason: 'Unlock'), isFalse);
      },
    );

    test(
      'LocalAuthAppLockService handles LocalAuthException, PlatformException, and MissingPluginException gracefully',
      () async {
        final logger = AppLogger(maxCapacity: 20);
        for (final error in <Object>[
          const LocalAuthException(
            code: LocalAuthExceptionCode.noCredentialsSet,
          ),
          PlatformException(code: 'NotAvailable'),
          MissingPluginException(),
        ]) {
          final service = LocalAuthAppLockService(
            localAuth: _StubLocalAuth(supportError: error, authError: error),
            logger: logger,
            isWebOverride: false,
          );
          expect(await service.isSupported(), isFalse);
          expect(await service.authenticate(reason: 'Unlock'), isFalse);
        }
      },
    );
  });
}
