import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:petal_count/logic/logic.dart';
import 'package:petal_count/main.dart';
import 'package:petal_count/screens/security/key_setup_screen.dart';
import 'package:petal_count/screens/security/key_unlock_screen.dart';

class _MockPasskeyPrfService implements PasskeyPrfService {
  bool supported;
  PasskeyPrfRegistrationOutcome? registrationOutcome;
  PasskeyPrfAuthOutcome? authOutcome;

  _MockPasskeyPrfService({this.supported = true});

  @override
  Future<bool> isPasskeySupported() async => supported;

  @override
  Future<PasskeyPrfRegistrationOutcome> registerAndDeriveWrappingKey({
    required String userId,
    required String idToken,
    String? rpId,
    String? displayName,
    String? replaceCredentialId,
    bool allowReplace = false,
  }) async {
    return registrationOutcome ??
        const PasskeyPrfRegistrationOutcome(
          status: PasskeyPrfStatus.prfUnsupported,
          errorMessage: 'PRF not supported on this device.',
        );
  }

  @override
  Future<PasskeyPrfAuthOutcome> authenticateAndDeriveWrappingKey({
    required String userId,
    required String idToken,
    String? rpId,
    String? credentialId,
    String? expectedPrfSalt,
  }) async {
    return authOutcome ??
        const PasskeyPrfAuthOutcome(
          status: PasskeyPrfStatus.failed,
          errorMessage: 'Passkey unlock failed.',
        );
  }

  @override
  void dispose() {}
}

void main() {
  group('KeySetupScreen', () {
    late InMemoryKeyStoreService keyStore;
    late InMemoryUserKeyRemoteStore remoteStore;
    late _MockPasskeyPrfService passkeyPrf;
    late KeyManagerService manager;

    setUp(() {
      keyStore = InMemoryKeyStoreService();
      remoteStore = InMemoryUserKeyRemoteStore();
      passkeyPrf = _MockPasskeyPrfService();
      manager = KeyManagerService(
        keyStore: keyStore,
        passkeyPrf: passkeyPrf,
        remoteStore: remoteStore,
      );
    });

    tearDown(() {
      keyStore.dispose();
      manager.dispose();
    });

    testWidgets(
      'displays Recovery Key + QR, requires checkbox before enabling Complete Setup, and supports Passkey registration',
      (tester) async {
        final passkeyKey = await PetalCrypto.generateRandomKey();
        passkeyPrf.registrationOutcome = PasskeyPrfRegistrationOutcome(
          status: PasskeyPrfStatus.succeeded,
          credentialId: 'cred_ui_1',
          prfSalt: 'salt_ui_1',
          rpId: 'petal-count-dev.web.app',
          wrappingKey: passkeyKey,
        );

        var downloadedKey = '';
        var printedKey = '';

        await tester.pumpWidget(
          MaterialApp(
            home: KeySetupScreen(
              userId: 'uid_ui',
              userEmail: 'alice@example.com',
              keyManager: manager,
              idTokenProvider: () async => 'fake_id_token',
              onDownloadText: (k) async => downloadedKey = k,
              onPrintPdf: (k) async => printedKey = k,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('recovery_key_text')), findsOneWidget);
        expect(find.byKey(const Key('recovery_key_qr')), findsOneWidget);

        final recoveryKeyText = (tester.widget<SelectableText>(
          find.byKey(const Key('recovery_key_text')),
        )).data!;
        expect(await RecoveryKeyCodec.isValid(recoveryKeyText), isTrue);

        // Complete button must start disabled before checkbox confirmation
        final completeFinder = find.byKey(
          const Key('complete_key_setup_button'),
        );
        await tester.ensureVisible(completeFinder);
        await tester.pumpAndSettle();
        expect(tester.widget<FilledButton>(completeFinder).onPressed, isNull);

        // Download & Print callbacks fire with the formatted Recovery Key
        final downloadFinder = find.byKey(
          const Key('download_recovery_key_button'),
        );
        await tester.ensureVisible(downloadFinder);
        await tester.pumpAndSettle();
        await tester.tap(downloadFinder);
        await tester.pumpAndSettle();
        expect(downloadedKey, recoveryKeyText);

        final printFinder = find.byKey(const Key('print_recovery_key_button'));
        await tester.ensureVisible(printFinder);
        await tester.pumpAndSettle();
        await tester.tap(printFinder);
        await tester.pumpAndSettle();
        expect(printedKey, recoveryKeyText);

        // Register Passkey
        final passkeyBtnFinder = find.byKey(const Key('setup_passkey_button'));
        await tester.ensureVisible(passkeyBtnFinder);
        await tester.pumpAndSettle();
        await tester.tap(passkeyBtnFinder);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('passkey_setup_success_text')),
          findsOneWidget,
        );

        // Check mandatory backup confirmation checkbox
        final checkboxFinder = find.byKey(
          const Key('recovery_key_saved_checkbox'),
        );
        await tester.ensureVisible(checkboxFinder);
        await tester.pumpAndSettle();
        await tester.tap(checkboxFinder);
        await tester.pumpAndSettle();

        // Now Complete Setup is enabled and unlocks KeyManagerService
        await tester.ensureVisible(completeFinder);
        await tester.pumpAndSettle();
        expect(
          tester.widget<FilledButton>(completeFinder).onPressed,
          isNotNull,
        );
        await tester.tap(completeFinder);
        await tester.pumpAndSettle();

        expect(manager.status, UserKeyStatus.unlocked);
        expect(manager.activeProfile?.hasPasskeyWrap, isTrue);
      },
    );

    testWidgets(
      'gracefully falls back to Recovery Key setup when device lacks Passkey PRF',
      (tester) async {
        passkeyPrf.supported = false;

        await tester.pumpWidget(
          MaterialApp(
            home: KeySetupScreen(
              userId: 'uid_no_prf',
              keyManager: manager,
              idTokenProvider: () async => 'tok',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('passkey_unavailable_text')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('setup_passkey_button')), findsNothing);

        final checkboxFinder = find.byKey(
          const Key('recovery_key_saved_checkbox'),
        );
        await tester.ensureVisible(checkboxFinder);
        await tester.pumpAndSettle();
        await tester.tap(checkboxFinder);
        await tester.pumpAndSettle();

        final completeFinder = find.byKey(
          const Key('complete_key_setup_button'),
        );
        await tester.ensureVisible(completeFinder);
        await tester.pumpAndSettle();
        await tester.tap(completeFinder);
        await tester.pumpAndSettle();

        expect(manager.status, UserKeyStatus.unlocked);
        expect(manager.activeProfile?.hasPasskeyWrap, isFalse);
      },
    );
  });

  group('KeyUnlockScreen', () {
    late InMemoryKeyStoreService keyStore;
    late InMemoryUserKeyRemoteStore remoteStore;
    late _MockPasskeyPrfService passkeyPrf;
    late KeyManagerService manager;
    late String validRecoveryKey;
    late SecretKey passkeyWrappingKey;

    setUp(() async {
      keyStore = InMemoryKeyStoreService();
      remoteStore = InMemoryUserKeyRemoteStore();
      passkeyPrf = _MockPasskeyPrfService();
      manager = KeyManagerService(
        keyStore: keyStore,
        passkeyPrf: passkeyPrf,
        remoteStore: remoteStore,
      );

      final draft = await manager.createSetupDraft('uid_unlock');
      validRecoveryKey = draft.formattedRecoveryKey;
      passkeyWrappingKey = await PetalCrypto.generateRandomKey();
      await manager.completeSetup(
        draft: draft,
        passkeyOutcome: PasskeyPrfRegistrationOutcome(
          status: PasskeyPrfStatus.succeeded,
          credentialId: 'cred_unlock_1',
          prfSalt: 'salt_unlock_1',
          rpId: 'petal-count-dev.web.app',
          wrappingKey: passkeyWrappingKey,
        ),
      );
      manager.lock();
      await keyStore.clearCloudKeys();
      await manager.syncForUser('uid_unlock');
    });

    tearDown(() {
      keyStore.dispose();
      manager.dispose();
    });

    testWidgets('unlocks in 1 tap with Passkey when configured', (
      tester,
    ) async {
      passkeyPrf.authOutcome = PasskeyPrfAuthOutcome(
        status: PasskeyPrfStatus.succeeded,
        credentialId: 'cred_unlock_1',
        wrappingKey: passkeyWrappingKey,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: KeyUnlockScreen(
            userId: 'uid_unlock',
            userEmail: 'alice@example.com',
            keyManager: manager,
            idTokenProvider: () async => 'tok_unlock',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('unlock_with_passkey_button')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('unlock_with_passkey_button')));
      await tester.pumpAndSettle();

      expect(manager.status, UserKeyStatus.unlocked);
    });

    testWidgets(
      'switches to Recovery Key fallback, shows validation errors, and unlocks on valid key',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: KeyUnlockScreen(
              userId: 'uid_unlock',
              keyManager: manager,
              idTokenProvider: () async => 'tok_unlock',
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('use_recovery_key_instead_button')),
        );
        await tester.pumpAndSettle();

        // Enter malformed Recovery Key -> shows checksum/length error
        await tester.enterText(
          find.byKey(const Key('recovery_key_input')),
          'ABCD-EFGH',
        );
        await tester.tap(
          find.byKey(const Key('unlock_with_recovery_key_button')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('key_unlock_error_text')), findsOneWidget);
        expect(manager.status, UserKeyStatus.needsUnlock);

        // Enter valid Recovery Key -> unlocks!
        await tester.enterText(
          find.byKey(const Key('recovery_key_input')),
          validRecoveryKey,
        );
        await tester.tap(
          find.byKey(const Key('unlock_with_recovery_key_button')),
        );
        await tester.pumpAndSettle();
        expect(manager.status, UserKeyStatus.unlocked);
      },
    );
  });

  group('AuthGate E2EE routing', () {
    testWidgets(
      'routes signed-in user through KeySetupScreen then advances to app once unlocked',
      (tester) async {
        final db = InMemoryDatabaseService();
        final keyStore = InMemoryKeyStoreService();
        final remoteStore = InMemoryUserKeyRemoteStore();
        final passkeyPrf = _MockPasskeyPrfService(supported: false);
        final keyManager = KeyManagerService(
          keyStore: keyStore,
          passkeyPrf: passkeyPrf,
          remoteStore: remoteStore,
        );
        addTearDown(() {
          keyStore.dispose();
          keyManager.dispose();
          Services.keyManager = NoOpKeyManagerService();
        });

        await Services.init(
          dbService: db,
          keyStoreService: keyStore,
          passkeyPrfService: passkeyPrf,
          keyManagerService: keyManager,
        );

        await tester.pumpWidget(
          MaterialApp(home: AuthGate(keyManager: keyManager)),
        );
        await tester.pumpAndSettle();

        // Signed-in user without e2eeReady lands on KeySetupScreen
        expect(find.byType(KeySetupScreen), findsOneWidget);

        // Complete setup via checkbox + Complete button
        final checkboxFinder = find.byKey(
          const Key('recovery_key_saved_checkbox'),
        );
        await tester.ensureVisible(checkboxFinder);
        await tester.pumpAndSettle();
        await tester.tap(checkboxFinder);
        await tester.pumpAndSettle();

        final completeFinder = find.byKey(
          const Key('complete_key_setup_button'),
        );
        await tester.ensureVisible(completeFinder);
        await tester.pumpAndSettle();
        await tester.tap(completeFinder);
        await tester.pumpAndSettle();

        expect(find.byType(KeySetupScreen), findsNothing);
        expect(keyManager.status, UserKeyStatus.unlocked);
      },
    );

    testWidgets('shows fail-closed retry/sign-out screen on key sync error', (
      tester,
    ) async {
      final db = InMemoryDatabaseService();
      final keyStore = InMemoryKeyStoreService();
      final remoteStore = InMemoryUserKeyRemoteStore()
        ..nextReadError = Exception('network error');
      final keyManager = KeyManagerService(
        keyStore: keyStore,
        passkeyPrf: const UnsupportedPasskeyPrfService(),
        remoteStore: remoteStore,
      );
      addTearDown(() {
        keyStore.dispose();
        keyManager.dispose();
        Services.keyManager = NoOpKeyManagerService();
      });

      await Services.init(
        dbService: db,
        keyStoreService: keyStore,
        keyManagerService: keyManager,
      );

      await tester.pumpWidget(
        MaterialApp(home: AuthGate(keyManager: keyManager)),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('key_sync_retry_button')), findsOneWidget);
      expect(find.byKey(const Key('key_sync_sign_out_button')), findsOneWidget);

      // Retry succeeds and advances to KeySetupScreen
      await tester.tap(find.byKey(const Key('key_sync_retry_button')));
      await tester.pumpAndSettle();
      expect(find.byType(KeySetupScreen), findsOneWidget);
    });
  });
}
