import 'package:flutter_test/flutter_test.dart';
import 'package:petal_count/logic/logic.dart';

class _StubPasskeyPrfService implements PasskeyPrfService {
  PasskeyPrfRegistrationOutcome? nextRegistrationOutcome;
  PasskeyPrfAuthOutcome? nextAuthOutcome;

  @override
  Future<bool> isPasskeySupported() async => true;

  @override
  Future<PasskeyPrfRegistrationOutcome> registerAndDeriveWrappingKey({
    required String userId,
    required String idToken,
    String? rpId,
    String? displayName,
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
      'fails closed with UserKeyStatus.error on remote read failure',
      () async {
        remoteStore.nextReadError = Exception('Firestore offline');
        await manager.syncForUser('uid_offline');
        expect(manager.status, UserKeyStatus.error);
        expect(manager.lastErrorMessage, isNotNull);
        expect(manager.cachedUserMasterKey, isNull);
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
      // PDF magic header "%PDF-"
      expect(String.fromCharCodes(pdfBytes.sublist(0, 5)), '%PDF-');
    });
  });
}
