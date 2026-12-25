import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:petal_count/logic/logic.dart';
import 'package:petal_count/screens/settings/security_settings_card.dart';

class _FakeAppLockService implements AppLockService {
  bool supported;
  final List<bool> authResults;
  int authenticateCalls = 0;

  _FakeAppLockService({this.supported = true, List<bool>? authResults})
    : authResults = List<bool>.from(authResults ?? [true]);

  @override
  Future<bool> isSupported() async => supported;

  @override
  Future<bool> authenticate({required String reason}) async {
    authenticateCalls++;
    if (authResults.isEmpty) return false;
    return authResults.removeAt(0);
  }
}

void main() {
  group('SecuritySettingsCard Widget Tests', () {
    testWidgets('disables switch when device does not support local auth', (
      WidgetTester tester,
    ) async {
      final keyStore = InMemoryKeyStoreService();
      final appLock = _FakeAppLockService(supported: false);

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
        supported: true,
        authResults: [false, true, false, true],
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
  });
}
