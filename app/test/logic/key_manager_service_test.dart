import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:petal_count/logic/logic.dart';

class _StubPasskeyPrfService implements PasskeyPrfService {
  PasskeyPrfRegistrationOutcome? nextRegistrationOutcome;
  PasskeyPrfAuthOutcome? nextAuthOutcome;
  Completer<PasskeyPrfAuthOutcome>? pendingAuthCompleter;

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
    return nextRegistrationOutcome ??
        const PasskeyPrfRegistrationOutcome(
          status: PasskeyPrfStatus.prfUnsupported,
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
    if (pendingAuthCompleter != null) {
      return pendingAuthCompleter!.future;
    }
    return nextAuthOutcome ??
        const PasskeyPrfAuthOutcome(status: PasskeyPrfStatus.failed);
  }

  @override
  void dispose() {}
}

void main() {
  group('KeyManagerService', () {
    late InMemoryKeyStoreService keyStore;
    late InMemoryUserKeyRemoteStore remoteStore;
    late _StubPasskeyPrfService passkeyPrf;
    late KeyManagerService manager;

    setUp(() {
      keyStore = InMemoryKeyStoreService();
      remoteStore = InMemoryUserKeyRemoteStore();
      passkeyPrf = _StubPasskeyPrfService();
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

    test(
      'full onboarding with Passkey + Recovery Key, sign-out wipe, and unlock via both methods',
      () async {
        await manager.syncForUser('uid_1');
        expect(manager.status, UserKeyStatus.needsSetup);

        final draft = await manager.createSetupDraft('uid_1');
        expect(
          await RecoveryKeyCodec.isValid(draft.formattedRecoveryKey),
          true,
        );
        expect(draft.toString(), isNot(contains(draft.formattedRecoveryKey)));

        final prfWrappingKey = await PetalCrypto.generateRandomKey();
        final passkeyOutcome = PasskeyPrfRegistrationOutcome(
          status: PasskeyPrfStatus.succeeded,
          credentialId: 'cred_passkey_1',
          prfSalt: 'salt_abc',
          rpId: 'petal-count-dev.web.app',
          wrappingKey: prfWrappingKey,
        );

        await manager.completeSetup(
          draft: draft,
          passkeyOutcome: passkeyOutcome,
        );

        expect(manager.status, UserKeyStatus.unlocked);
        expect(manager.activeProfile?.e2eeReady, isTrue);
        expect(manager.activeProfile?.hasPasskeyWrap, isTrue);

        final originalUmkBytes = await draft.userMasterKey.extractBytes();
        final cachedUmk = await keyStore.readUserMasterKey('uid_1');
        expect(await cachedUmk!.extractBytes(), originalUmkBytes);

        // Simulate sign-out / new device (wipe local keystore & lock memory)
        manager.lock();
        await keyStore.clearCloudKeys();
        expect(manager.cachedUserMasterKey, isNull);

        await manager.syncForUser('uid_1');
        expect(manager.status, UserKeyStatus.needsUnlock);

        // Unlock via Passkey PRF
        passkeyPrf.nextAuthOutcome = PasskeyPrfAuthOutcome(
          status: PasskeyPrfStatus.succeeded,
          credentialId: 'cred_passkey_1',
          wrappingKey: prfWrappingKey,
        );
        final unlockOutcome = await manager.unlockWithPasskey(
          userId: 'uid_1',
          idToken: 'tok_1',
        );
        expect(unlockOutcome.isSucceeded, isTrue);
        expect(manager.status, UserKeyStatus.unlocked);
        expect(
          await manager.cachedUserMasterKey!.extractBytes(),
          originalUmkBytes,
        );

        // Simulate second new device -> unlock via Recovery Key
        manager.lock();
        await keyStore.clearCloudKeys();
        await manager.syncForUser('uid_1');
        expect(manager.status, UserKeyStatus.needsUnlock);

        // Typo caught by checksum before decryption
        final badChecksum =
            '${draft.formattedRecoveryKey.substring(0, draft.formattedRecoveryKey.length - 1)}'
            '${draft.formattedRecoveryKey.endsWith('A') ? 'B' : 'A'}';
        await expectLater(
          () => manager.unlockWithRecoveryKey(
            userId: 'uid_1',
            rawRecoveryKey: badChecksum,
          ),
          throwsFormatException,
        );

        // Valid format but wrong key rejected by AEAD
        final otherKey = await RecoveryKeyCodec.encode(
          await PetalCrypto.generateRandomKey(),
        );
        await expectLater(
          () => manager.unlockWithRecoveryKey(
            userId: 'uid_1',
            rawRecoveryKey: otherKey,
          ),
          throwsA(isA<PetalCryptoException>()),
        );

        // Correct Recovery Key succeeds
        await manager.unlockWithRecoveryKey(
          userId: 'uid_1',
          rawRecoveryKey: draft.formattedRecoveryKey,
        );
        expect(manager.status, UserKeyStatus.unlocked);
        expect(
          await manager.cachedUserMasterKey!.extractBytes(),
          originalUmkBytes,
        );
      },
    );

    test(
      'supports Recovery-Key-only onboarding followed by post-onboarding Passkey enrollment',
      () async {
        await manager.syncForUser('uid_2');
        final draft = await manager.createSetupDraft('uid_2');
        await manager.completeSetup(draft: draft);
        expect(manager.activeProfile?.hasPasskeyWrap, isFalse);

        final originalUmkBytes = await draft.userMasterKey.extractBytes();
        final newPasskeyKey = await PetalCrypto.generateRandomKey();
        passkeyPrf.nextRegistrationOutcome = PasskeyPrfRegistrationOutcome(
          status: PasskeyPrfStatus.succeeded,
          credentialId: 'cred_added_later',
          prfSalt: 'salt_later',
          rpId: 'petal-count-dev.web.app',
          wrappingKey: newPasskeyKey,
        );

        final enrollOutcome = await manager.enrollPasskeyForUnlockedUser(
          idToken: 'tok_2',
        );
        expect(enrollOutcome.isSucceeded, isTrue);
        expect(manager.activeProfile?.hasPasskeyWrap, isTrue);
        expect(
          manager.activeProfile?.umkPasskeyCredentialId,
          'cred_added_later',
        );

        // Unlock with newly enrolled passkey returns identical UMK
        manager.lock();
        await keyStore.clearCloudKeys();
        await manager.syncForUser('uid_2');
        passkeyPrf.nextAuthOutcome = PasskeyPrfAuthOutcome(
          status: PasskeyPrfStatus.succeeded,
          credentialId: 'cred_added_later',
          wrappingKey: newPasskeyKey,
        );
        final authRes = await manager.unlockWithPasskey(
          userId: 'uid_2',
          idToken: 'tok_2',
        );
        expect(authRes.isSucceeded, isTrue);
        expect(
          await manager.cachedUserMasterKey!.extractBytes(),
          originalUmkBytes,
        );
      },
    );

    test(
      'rejects concurrent second-device onboarding via E2eeAlreadyInitializedException',
      () async {
        final draftDeviceA = await manager.createSetupDraft('uid_race');
        final draftDeviceB = await manager.createSetupDraft('uid_race');

        await manager.completeSetup(draft: draftDeviceA);
        await expectLater(
          () => manager.completeSetup(draft: draftDeviceB),
          throwsA(isA<E2eeAlreadyInitializedException>()),
        );

        // Device A's Recovery Key still unlocks the persisted profile
        manager.lock();
        await keyStore.clearCloudKeys();
        await manager.syncForUser('uid_race');
        await manager.unlockWithRecoveryKey(
          userId: 'uid_race',
          rawRecoveryKey: draftDeviceA.formattedRecoveryKey,
        );
        expect(
          await manager.cachedUserMasterKey!.extractBytes(),
          await draftDeviceA.userMasterKey.extractBytes(),
        );
      },
    );

    test(
      'aborts unlockWithPasskey without leaking UMK to KeyStore if sign-out races mid-ceremony',
      () async {
        final draft = await manager.createSetupDraft('uid_signout_race');
        final passkeyKey = await PetalCrypto.generateRandomKey();
        await manager.completeSetup(
          draft: draft,
          passkeyOutcome: PasskeyPrfRegistrationOutcome(
            status: PasskeyPrfStatus.succeeded,
            credentialId: 'cred_race',
            prfSalt: 'salt_race',
            rpId: 'petal-count-dev.web.app',
            wrappingKey: passkeyKey,
          ),
        );
        manager.lock();
        await keyStore.clearCloudKeys();
        await manager.syncForUser('uid_signout_race');

        final completer = Completer<PasskeyPrfAuthOutcome>();
        passkeyPrf.pendingAuthCompleter = completer;

        final unlockFuture = manager.unlockWithPasskey(
          userId: 'uid_signout_race',
          idToken: 'tok_race',
        );

        // User signs out while platform passkey prompt is open
        manager.lock();
        await keyStore.clearCloudKeys();

        completer.complete(
          PasskeyPrfAuthOutcome(
            status: PasskeyPrfStatus.succeeded,
            credentialId: 'cred_race',
            wrappingKey: passkeyKey,
          ),
        );

        final outcome = await unlockFuture;
        expect(outcome.status, PasskeyPrfStatus.cancelled);
        expect(manager.cachedUserMasterKey, isNull);
        expect(manager.status, isNot(UserKeyStatus.unlocked));
        expect(await keyStore.readUserMasterKey('uid_signout_race'), isNull);
      },
    );

    test(
      'fails closed with UserKeyStatus.error on remote read failure and failed factory',
      () async {
        remoteStore.nextReadError = Exception('Firestore offline');
        await manager.syncForUser('uid_offline');
        expect(manager.status, UserKeyStatus.error);
        expect(manager.lastErrorMessage, isNotNull);
        expect(manager.cachedUserMasterKey, isNull);

        final failedMgr = KeyManagerService.failed(
          keyStore: keyStore,
          passkeyPrf: passkeyPrf,
          errorMessage: 'Init failed',
        );
        addTearDown(failedMgr.dispose);
        expect(failedMgr.isEnforced, isTrue);
        expect(failedMgr.status, UserKeyStatus.error);
      },
    );
  });

  group('RecoveryKitExportService', () {
    test('builds plain-text kit and valid PDF bytes with QR code', () async {
      final recoveryKey = await RecoveryKeyCodec.encode(
        await PetalCrypto.generateRandomKey(),
      );
      final text = RecoveryKitExportService.buildPlainTextRecoveryKit(
        formattedRecoveryKey: recoveryKey,
        accountEmail: 'alice@example.com',
        generatedAt: DateTime.utc(2026, 12, 25),
      );
      expect(text, contains(recoveryKey));
      expect(text, contains('alice@example.com'));
      expect(text, contains('2026-12-25'));

      final pdfBytes =
          await RecoveryKitExportService.generateRecoveryKitPdfBytes(
            formattedRecoveryKey: recoveryKey,
            accountEmail: 'alice@example.com',
            generatedAt: DateTime.utc(2026, 12, 25),
          );
      expect(pdfBytes.length, greaterThan(500));
      expect(String.fromCharCodes(pdfBytes.sublist(0, 5)), '%PDF-');
    });

    test(
      'deletes temporary plaintext Recovery Key files after share completes or throws',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'petalcount_recovery_kit_test_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final recoveryKey = await RecoveryKeyCodec.encode(
          await PetalCrypto.generateRandomKey(),
        );

        String? sharedTxtPath;
        await RecoveryKitExportService.exportPlainTextKit(
          formattedRecoveryKey: recoveryKey,
          tempDirectoryOverride: tempDir,
          shareHandlerOverride: (path, mime, subject) async {
            sharedTxtPath = path;
            expect(await File(path).exists(), isTrue);
            expect(await File(path).readAsString(), contains(recoveryKey));
          },
        );
        expect(sharedTxtPath, isNotNull);
        expect(await File(sharedTxtPath!).exists(), isFalse);

        // Even when sharing throws, the temp PDF file must still be deleted.
        String? sharedPdfPath;
        await expectLater(
          () => RecoveryKitExportService.exportPdfKit(
            formattedRecoveryKey: recoveryKey,
            tempDirectoryOverride: tempDir,
            shareHandlerOverride: (path, mime, subject) async {
              sharedPdfPath = path;
              expect(await File(path).exists(), isTrue);
              throw Exception('Share sheet dismissed');
            },
          ),
          throwsException,
        );
        expect(sharedPdfPath, isNotNull);
        expect(await File(sharedPdfPath!).exists(), isFalse);
      },
    );
  });
}
