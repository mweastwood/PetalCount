import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:petal_count/logic/logic.dart';
import 'package:petal_count/screens/settings/security_settings_card.dart';

class _FakeAppLockService implements AppLockService {
  AppLockAvailability availability;
  final List<AppLockAuthOutcome> outcomes;
  int authenticateCalls = 0;

  _FakeAppLockService({
    this.availability = AppLockAvailability.available,
    List<AppLockAuthOutcome>? outcomes,
  }) : outcomes = List<AppLockAuthOutcome>.from(
         outcomes ?? [AppLockAuthOutcome.authenticated],
       );

  @override
  bool get isAuthenticating => false;

  @override
  Future<AppLockAvailability> checkAvailability() async => availability;

  @override
  Future<bool> isSupported() async =>
      availability == AppLockAvailability.available;

  @override
  Future<AppLockAuthOutcome> authenticateWithOutcome({
    required String reason,
  }) async {
    authenticateCalls++;
    if (outcomes.isEmpty) return AppLockAuthOutcome.canceledOrFailed;
    return outcomes.removeAt(0);
  }

  @override
  Future<bool> authenticate({required String reason}) async {
    return (await authenticateWithOutcome(reason: reason)) ==
        AppLockAuthOutcome.authenticated;
  }
}

class _FailingWriteKeyStore extends InMemoryKeyStoreService {
  bool throwOnWrite = false;

  @override
  Future<void> setAppLockEnabled(bool enabled) async {
    if (throwOnWrite) {
      throw Exception('Keystore write failed');
    }
    return super.setAppLockEnabled(enabled);
  }
}

void main() {
  group('SecuritySettingsCard Widget Tests', () {
    testWidgets('disables switch when device does not support local auth', (
      WidgetTester tester,
    ) async {
      final keyStore = InMemoryKeyStoreService();
      final appLock = _FakeAppLockService(
        availability: AppLockAvailability.unavailable,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SecuritySettingsCard(
              keyStore: keyStore,
              appLockService: appLock,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Security & Privacy'), findsOneWidget);
      expect(
        find.textContaining('not available on this device'),
        findsOneWidget,
      );
      final switchTile = tester.widget<SwitchListTile>(
        find.byKey(const Key('app_lock_switch')),
      );
      expect(switchTile.onChanged, isNull);
      expect(switchTile.value, isFalse);
    });

    testWidgets('requires authentication to enable and disable App Lock', (
      WidgetTester tester,
    ) async {
      final keyStore = InMemoryKeyStoreService();
      final appLock = _FakeAppLockService(
        outcomes: [
          AppLockAuthOutcome.canceledOrFailed,
          AppLockAuthOutcome.authenticated,
          AppLockAuthOutcome.canceledOrFailed,
          AppLockAuthOutcome.authenticated,
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SecuritySettingsCard(
              keyStore: keyStore,
              appLockService: appLock,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final switchFinder = find.byKey(const Key('app_lock_switch'));

      // 1. Failed auth while enabling keeps App Lock OFF
      await tester.tap(switchFinder);
      await tester.pumpAndSettle();
      expect(await keyStore.isAppLockEnabled(), isFalse);
      expect(find.textContaining('Authentication failed'), findsOneWidget);

      // 2. Successful auth enables App Lock
      await tester.tap(switchFinder);
      await tester.pumpAndSettle();
      expect(await keyStore.isAppLockEnabled(), isTrue);
      expect(tester.widget<SwitchListTile>(switchFinder).value, isTrue);

      // 3. Failed auth while disabling keeps App Lock ON
      await tester.tap(switchFinder);
      await tester.pumpAndSettle();
      expect(await keyStore.isAppLockEnabled(), isTrue);

      // 4. Successful auth disables App Lock
      await tester.tap(switchFinder);
      await tester.pumpAndSettle();
      expect(await keyStore.isAppLockEnabled(), isFalse);
      expect(tester.widget<SwitchListTile>(switchFinder).value, isFalse);
      expect(appLock.authenticateCalls, 4);
    });

    testWidgets(
      'recovers from setAppLockEnabled errors and reacts to external keyStore stream updates',
      (WidgetTester tester) async {
        final keyStore = _FailingWriteKeyStore()..throwOnWrite = true;
        final appLock = _FakeAppLockService(
          outcomes: [
            AppLockAuthOutcome.authenticated,
            AppLockAuthOutcome.authenticated,
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SecuritySettingsCard(
                keyStore: keyStore,
                appLockService: appLock,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final switchFinder = find.byKey(const Key('app_lock_switch'));

        // Keystore write throws -> switch recovers (not stuck disabled) & shows SnackBar
        await tester.tap(switchFinder);
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Unable to update App Lock setting'),
          findsOneWidget,
        );
        expect(
          tester.widget<SwitchListTile>(switchFinder).onChanged,
          isNotNull,
        );
        expect(tester.widget<SwitchListTile>(switchFinder).value, isFalse);

        // Once write succeeds, external clearAll() stream event updates switch back to false
        keyStore.throwOnWrite = false;
        await tester.tap(switchFinder);
        await tester.pumpAndSettle();
        expect(tester.widget<SwitchListTile>(switchFinder).value, isTrue);

        await keyStore.clearAll();
        await tester.pumpAndSettle();
        expect(tester.widget<SwitchListTile>(switchFinder).value, isFalse);
      },
    );

    testWidgets(
      'shows Encryption Passkey tile when KeyManagerService is enforced and unlocked',
      (WidgetTester tester) async {
        final keyStore = InMemoryKeyStoreService();
        final remoteStore = InMemoryUserKeyRemoteStore();
        final passkeyKey = await PetalCrypto.generateRandomKey();
        final passkeyPrf = _FakePasskeyPrfService(
          outcome: PasskeyPrfRegistrationOutcome(
            status: PasskeyPrfStatus.succeeded,
            credentialId: 'cred_settings_1',
            prfSalt: 'salt_settings_1',
            rpId: 'petal-count-dev.web.app',
            wrappingKey: passkeyKey,
          ),
        );
        final keyManager = KeyManagerService(
          keyStore: keyStore,
          passkeyPrf: passkeyPrf,
          remoteStore: remoteStore,
        );
        addTearDown(() {
          keyStore.dispose();
          keyManager.dispose();
        });

        final draft = await keyManager.createSetupDraft('uid_settings');
        await keyManager.completeSetup(draft: draft);
        expect(keyManager.activeProfile?.hasPasskeyWrap, isFalse);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SecuritySettingsCard(
                keyStore: keyStore,
                appLockService: const UnsupportedAppLockService(),
                keyManager: keyManager,
                idTokenProvider: () async => 'tok_settings',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('passkey_settings_tile')), findsOneWidget);
        expect(find.text('Add'), findsOneWidget);

        await tester.tap(
          find.byKey(const Key('enroll_passkey_settings_button')),
        );
        await tester.pumpAndSettle();

        expect(keyManager.activeProfile?.hasPasskeyWrap, isTrue);
        expect(find.text('Replace'), findsOneWidget);

        // Tapping Replace must show confirmation dialog before replacing
        await tester.tap(
          find.byKey(const Key('enroll_passkey_settings_button')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Replace Encryption Passkey?'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(passkeyPrf.registerCalls, 1);

        await tester.tap(
          find.byKey(const Key('enroll_passkey_settings_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('confirm_replace_passkey_button')),
        );
        await tester.pumpAndSettle();
        expect(passkeyPrf.registerCalls, 2);
      },
    );
  });
}

class _FakePasskeyPrfService implements PasskeyPrfService {
  final PasskeyPrfRegistrationOutcome outcome;
  int registerCalls = 0;

  _FakePasskeyPrfService({required this.outcome});

  @override
  Future<bool> isPasskeySupported() async => true;

  @override
  Future<PasskeyPrfRegistrationOutcome> registerAndDeriveWrappingKey({
    required String userId,
    required String idToken,
    String? rpId,
    String? displayName,
    String? replaceCredentialId,
    bool allowReplace = false,
  }) async {
    registerCalls++;
    return outcome;
  }

  @override
  Future<PasskeyPrfAuthOutcome> authenticateAndDeriveWrappingKey({
    required String userId,
    required String idToken,
    String? rpId,
    String? credentialId,
    String? expectedPrfSalt,
  }) async => const PasskeyPrfAuthOutcome(status: PasskeyPrfStatus.failed);

  @override
  void dispose() {}
}
