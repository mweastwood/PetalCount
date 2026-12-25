import 'package:flutter_test/flutter_test.dart';
import 'package:petal_count/logic/app_config.dart';

void main() {
  group('AppConfig', () {
    setUp(() {
      // Reset to dev before each test to avoid order-dependency
      AppConfig.environment = AppEnvironment.dev;
    });

    tearDown(() {
      AppConfig.environment = AppEnvironment.dev;
    });

    test('default environment is dev', () {
      expect(AppConfig.environment, AppEnvironment.dev);
    });

    test('dev environment returns dev OAuth client ID', () {
      AppConfig.environment = AppEnvironment.dev;
      expect(
        AppConfig.googleServerClientId,
        '688587508865-fhe9rghlo1f909rn8t7vqjvld7km36sl.apps.googleusercontent.com',
      );
    });

    test('prod environment returns prod OAuth client ID', () {
      AppConfig.environment = AppEnvironment.prod;
      expect(
        AppConfig.googleServerClientId,
        '847947122489-kbpqd3e7m8b3aehd3ah9714rgsd10es3.apps.googleusercontent.com',
      );
    });

    test('dev and prod client IDs are distinct', () {
      AppConfig.environment = AppEnvironment.dev;
      final devId = AppConfig.googleServerClientId;

      AppConfig.environment = AppEnvironment.prod;
      final prodId = AppConfig.googleServerClientId;

      expect(devId, isNot(equals(prodId)));
    });

    test('all AppEnvironment values are handled exhaustively', () {
      // Ensures no environment returns null or empty string
      for (final env in AppEnvironment.values) {
        AppConfig.environment = env;
        expect(AppConfig.googleServerClientId, isNotEmpty);
        expect(AppConfig.webAuthnRpId, isNotEmpty);
      }
    });

    test('webAuthnRpId resolves flavor defaults when no override is set', () {
      expect(
        AppConfig.resolveWebAuthnRpId(environment: AppEnvironment.dev),
        'petal-count-dev.web.app',
      );
      expect(
        AppConfig.resolveWebAuthnRpId(environment: AppEnvironment.prod),
        'petal-count-prod.web.app',
      );

      AppConfig.environment = AppEnvironment.dev;
      expect(AppConfig.webAuthnRpId, 'petal-count-dev.web.app');

      AppConfig.environment = AppEnvironment.prod;
      expect(AppConfig.webAuthnRpId, 'petal-count-prod.web.app');
    });

    test(
      'resolveWebAuthnRpId normalizes custom override, allows localhost in dev only, and rejects malformed domains',
      () {
        expect(
          AppConfig.resolveWebAuthnRpId(
            environment: AppEnvironment.prod,
            override: '  PetalCount.App  ',
          ),
          'petalcount.app',
        );
        expect(
          AppConfig.resolveWebAuthnRpId(
            environment: AppEnvironment.dev,
            override: '   ',
          ),
          'petal-count-dev.web.app',
        );
        expect(
          AppConfig.resolveWebAuthnRpId(
            environment: AppEnvironment.dev,
            override: 'localhost',
          ),
          'localhost',
        );
        expect(
          () => AppConfig.resolveWebAuthnRpId(
            environment: AppEnvironment.prod,
            override: 'localhost',
          ),
          throwsArgumentError,
        );

        for (final invalid in [
          'https://petalcount.app',
          'https://petalcount.app/',
          'petalcount.app/',
          'petalcount.app/path',
          'petalcount.app:443',
          'petalcount.app?foo=1',
          'petalcount.app#frag',
          'petal count.app',
          '.petalcount.app',
          'petalcount.app.',
          '-bad.example.com',
          'bad-.example.com',
          '127.0.0.1',
          '192.168.1.1',
          'singlelabel',
        ]) {
          expect(
            () => AppConfig.resolveWebAuthnRpId(
              environment: AppEnvironment.prod,
              override: invalid,
            ),
            throwsArgumentError,
            reason: 'Expected "$invalid" to be rejected',
          );
        }
      },
    );

    test(
      'resolveCloudFunctionsBaseUrl returns flavor defaults and validates overrides',
      () {
        expect(
          AppConfig.resolveCloudFunctionsBaseUrl(
            environment: AppEnvironment.dev,
          ),
          'https://us-central1-petal-count-dev.cloudfunctions.net',
        );
        expect(
          AppConfig.resolveCloudFunctionsBaseUrl(
            environment: AppEnvironment.prod,
          ),
          'https://us-central1-petal-count-prod.cloudfunctions.net',
        );
        expect(
          AppConfig.resolveCloudFunctionsBaseUrl(
            environment: AppEnvironment.prod,
            override: 'https://api.petalcount.app///',
          ),
          'https://api.petalcount.app',
        );
        expect(
          AppConfig.resolveCloudFunctionsBaseUrl(
            environment: AppEnvironment.dev,
            override: 'http://localhost:5001/petal-count-dev/us-central1',
          ),
          'http://localhost:5001/petal-count-dev/us-central1',
        );

        for (final invalid in [
          'http://localhost:5001/petal-count-prod/us-central1',
          'http://example.com',
          'https://api.petalcount.app?foo=bar',
          'https://api.petalcount.app#frag',
          'https://user:pass@api.petalcount.app',
          '///',
          'not-a-url',
        ]) {
          expect(
            () => AppConfig.resolveCloudFunctionsBaseUrl(
              environment: AppEnvironment.prod,
              override: invalid,
            ),
            throwsArgumentError,
            reason: 'Expected "$invalid" to be rejected',
          );
        }
      },
    );
  });
}
