import 'dart:typed_data';

import 'package:core/core.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:petal_count/logic/services/security/key_store_service.dart';

class _TrackingSecureStorage extends FlutterSecureStorage {
  final Map<String, String> _data;
  bool readAllCalled = false;
  Object? readError;

  _TrackingSecureStorage([Map<String, String>? initial])
    : _data = Map<String, String>.from(initial ?? {});

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (readError != null) throw readError!;
    return _data[key];
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      _data.remove(key);
    } else {
      _data[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    _data.remove(key);
  }

  @override
  Future<Map<String, String>> readAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    readAllCalled = true;
    return Map<String, String>.from(_data);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  void runSharedKeyStoreContractTests(
    String label,
    KeyStoreService Function() createStore,
  ) {
    group(label, () {
      late KeyStoreService store;

      setUp(() {
        store = createStore();
      });

      tearDown(() {
        store.dispose();
      });

      test(
        'saves, reads, and deletes UMK, ChartKey, and LocalDatabaseKey',
        () async {
          final umk = await PetalCrypto.generateRandomKey();
          final chartKey = await PetalCrypto.generateRandomKey();
          final localKey = await PetalCrypto.generateRandomKey();

          expect(await store.readUserMasterKey('uid-1'), isNull);
          expect(await store.readChartKey('chart-1'), isNull);
          expect(await store.readLocalDatabaseKey(), isNull);

          await store.saveUserMasterKey(userId: 'uid-1', key: umk);
          await store.saveChartKey(
            chartId: 'chart-1',
            keyId: 'ck-v1',
            key: chartKey,
          );
          await store.saveLocalDatabaseKey(localKey);

          final readUmk = await store.readUserMasterKey('uid-1');
          expect(readUmk, isNotNull);
          expect(
            await readUmk!.extractBytes(),
            equals(await umk.extractBytes()),
          );

          final readChartKey = await store.readChartKey('chart-1');
          expect(readChartKey, isNotNull);
          expect(readChartKey!.keyId, 'ck-v1');
          expect(
            await readChartKey.key.extractBytes(),
            equals(await chartKey.extractBytes()),
          );
          expect(
            readChartKey.toString(),
            isNot(
              contains(
                PetalCrypto.encodeBase64Url(await chartKey.extractBytes()),
              ),
            ),
          );

          final readLocal = await store.readLocalDatabaseKey();
          expect(readLocal, isNotNull);
          expect(
            await readLocal!.extractBytes(),
            equals(await localKey.extractBytes()),
          );

          await store.deleteUserMasterKey('uid-1');
          await store.deleteChartKey('chart-1');
          await store.deleteLocalDatabaseKey();
          expect(await store.readUserMasterKey('uid-1'), isNull);
          expect(await store.readChartKey('chart-1'), isNull);
          expect(await store.readLocalDatabaseKey(), isNull);
        },
      );

      test(
        'clearCloudKeys wipes UMKs and ChartKeys while preserving local DB key and App Lock pref',
        () async {
          final umk = await PetalCrypto.generateRandomKey();
          final chartKey = await PetalCrypto.generateRandomKey();
          final localKey = await PetalCrypto.generateRandomKey();

          await store.saveUserMasterKey(userId: 'uid-1', key: umk);
          await store.saveChartKey(
            chartId: 'chart-1',
            keyId: 'ck-v1',
            key: chartKey,
          );
          await store.saveLocalDatabaseKey(localKey);
          await store.setAppLockEnabled(true);

          await store.clearCloudKeys();

          expect(await store.readUserMasterKey('uid-1'), isNull);
          expect(await store.readChartKey('chart-1'), isNull);
          expect(await store.readLocalDatabaseKey(), isNotNull);
          expect(await store.isAppLockEnabled(), isTrue);
        },
      );

      test('tracks App Lock preference and broadcasts changes', () async {
        final events = <bool>[];
        final sub = store.appLockEnabledChanges.listen(events.add);

        expect(await store.isAppLockEnabled(), isFalse);
        expect(store.cachedAppLockEnabled, isFalse);

        await store.setAppLockEnabled(true);
        expect(store.cachedAppLockEnabled, isTrue);
        expect(await store.isAppLockEnabled(), isTrue);

        await store.clearAll();
        expect(store.cachedAppLockEnabled, isFalse);
        expect(await store.isAppLockEnabled(), isFalse);

        await Future<void>.delayed(Duration.zero);
        expect(events, [true, false]);
        await sub.cancel();
      });

      test('rejects invalid identifiers and non-32-byte keys', () async {
        final validKey = await PetalCrypto.generateRandomKey();
        final shortKey = SecretKey(Uint8List(16));

        for (final badId in [
          '',
          '   ',
          ' uid-1',
          'uid-1 ',
          'uid\n1',
          'uid\t1',
          '.',
          '..',
          'a/b',
          'a:b',
          'a\x00b',
        ]) {
          await expectLater(
            () => store.saveUserMasterKey(userId: badId, key: validKey),
            throwsArgumentError,
          );
          await expectLater(
            () =>
                store.saveChartKey(chartId: badId, keyId: 'k1', key: validKey),
            throwsArgumentError,
          );
          await expectLater(
            () =>
                store.saveChartKey(chartId: 'c1', keyId: badId, key: validKey),
            throwsArgumentError,
          );
        }

        await expectLater(
          () => store.saveUserMasterKey(userId: 'u1', key: shortKey),
          throwsArgumentError,
        );
        await expectLater(
          () => store.saveChartKey(chartId: 'c1', keyId: 'k1', key: shortKey),
          throwsArgumentError,
        );
        await expectLater(
          () => store.saveLocalDatabaseKey(shortKey),
          throwsArgumentError,
        );
      });
    });
  }

  runSharedKeyStoreContractTests(
    'InMemoryKeyStoreService',
    () => InMemoryKeyStoreService(),
  );

  runSharedKeyStoreContractTests('SecureKeyStoreService', () {
    FlutterSecureStorage.setMockInitialValues({});
    return SecureKeyStoreService();
  });

  group('SecureKeyStoreService corruption, isolation & error safety', () {
    test(
      'returns null on corrupt/non-map entries and clearAll preserves unrelated storage keys',
      () async {
        FlutterSecureStorage.setMockInitialValues({
          'petalcount.v1.umk.bad_base64': '%%%not-base64%%%',
          'petalcount.v1.umk.short_key': PetalCrypto.encodeBase64Url(
            Uint8List(8),
          ),
          'petalcount.v1.ck.bad_json': '{not-json',
          'petalcount.v1.ck.array_json': '[]',
          'petalcount.v1.ck.number_json': '123',
          'petalcount.v1.ck.blank_keyid':
              '{"keyId":"   ","key":"${PetalCrypto.encodeBase64Url(Uint8List(32))}"}',
          'petalcount.v1.ck.missing_key': '{"keyId":"k1"}',
          'petalcount.v1.ck.short_key':
              '{"keyId":"k1","key":"${PetalCrypto.encodeBase64Url(Uint8List(8))}"}',
          'other_plugin_key': 'keep_me',
        });

        const rawStorage = FlutterSecureStorage();
        final store = SecureKeyStoreService(storage: rawStorage);
        addTearDown(store.dispose);

        expect(await store.readUserMasterKey('bad_base64'), isNull);
        expect(await store.readUserMasterKey('short_key'), isNull);
        expect(await store.readChartKey('bad_json'), isNull);
        expect(await store.readChartKey('array_json'), isNull);
        expect(await store.readChartKey('number_json'), isNull);
        expect(await store.readChartKey('blank_keyid'), isNull);
        expect(await store.readChartKey('missing_key'), isNull);
        expect(await store.readChartKey('short_key'), isNull);

        await store.clearAll();
        expect(await rawStorage.read(key: 'other_plugin_key'), 'keep_me');
      },
    );

    test(
      'clearCloudKeys uses cloud key index without calling readAll on local_db_key, and isAppLockEnabled propagates storage errors',
      () async {
        final tracking = _TrackingSecureStorage();
        final store = SecureKeyStoreService(storage: tracking);
        addTearDown(store.dispose);

        final umk = await PetalCrypto.generateRandomKey();
        final chartKey1 = await PetalCrypto.generateRandomKey();
        final chartKey2 = await PetalCrypto.generateRandomKey();
        final localKey = await PetalCrypto.generateRandomKey();
        await Future.wait([
          store.saveUserMasterKey(userId: 'u1', key: umk),
          store.saveChartKey(chartId: 'c1', keyId: 'k1', key: chartKey1),
          store.saveChartKey(chartId: 'c2', keyId: 'k2', key: chartKey2),
        ]);
        await store.saveLocalDatabaseKey(localKey);

        await store.clearCloudKeys();
        expect(tracking.readAllCalled, isFalse);
        expect(await store.readUserMasterKey('u1'), isNull);
        expect(await store.readChartKey('c1'), isNull);
        expect(await store.readChartKey('c2'), isNull);
        expect(await store.readLocalDatabaseKey(), isNotNull);

        tracking.readError = UnsupportedError('Insecure web context');
        await expectLater(
          () => store.isAppLockEnabled(),
          throwsUnsupportedError,
        );
      },
    );
  });
}
