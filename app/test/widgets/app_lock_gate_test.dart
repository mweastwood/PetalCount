import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:petal_count/logic/logic.dart';
import 'package:petal_count/widgets/app_lock_gate.dart';

class _FakeAppLockService implements AppLockService {
  bool supported;
  final List<bool> authResults;
  int authenticateCalls = 0;
  Completer<bool>? pendingAuth;

  _FakeAppLockService({this.supported = true, List<bool>? authResults})
    : authResults = List<bool>.from(authResults ?? [true]);

  @override
  Future<bool> isSupported() async => supported;

  @override
  Future<bool> authenticate({required String reason}) async {
    authenticateCalls++;
    if (pendingAuth != null) {
      final result = await pendingAuth!.future;
      pendingAuth = null;
      return result;
    }
    if (authResults.isEmpty) return false;
    return authResults.removeAt(0);
  }
}

void main() {
  group('AppLockGate Widget Tests', () {
    testWidgets('shows child immediately when App Lock is disabled', (
      WidgetTester tester,
    ) async {
      final keyStore = InMemoryKeyStoreService(initialAppLockEnabled: false);
      final appLock = _FakeAppLockService();

      await tester.pumpWidget(
        MaterialApp(
          home: AppLockGate(
            keyStore: keyStore,
            appLockService: appLock,
            child: const Scaffold(body: Text('Private Chart Content')),
          ),
        ),
      );

      expect(find.text('Private Chart Content'), findsOneWidget);
      expect(find.byKey(const Key('app_lock_overlay')), findsNothing);
      expect(appLock.authenticateCalls, 0);
    });

    testWidgets(
      'locks on cold start when enabled, supports retry after cancel, and unlocks on success',
      (WidgetTester tester) async {
        final keyStore = InMemoryKeyStoreService(initialAppLockEnabled: true);
        final appLock = _FakeAppLockService(authResults: [false, true]);

        await tester.pumpWidget(
          MaterialApp(
            home: AppLockGate(
              keyStore: keyStore,
              appLockService: appLock,
              child: const Scaffold(body: Text('Private Chart Content')),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // First auto-prompt failed -> stays locked with retry message
        expect(appLock.authenticateCalls, 1);
        expect(find.byKey(const Key('app_lock_overlay')), findsOneWidget);
        expect(
          find.textContaining('Authentication was cancelled'),
          findsOneWidget,
        );

        // Tap Unlock -> succeeds and hides overlay
        await tester.tap(find.byKey(const Key('app_lock_unlock_button')));
        await tester.pumpAndSettle();

        expect(appLock.authenticateCalls, 2);
        expect(find.byKey(const Key('app_lock_overlay')), findsNothing);
        expect(find.text('Private Chart Content'), findsOneWidget);
      },
    );

    testWidgets(
      'obscures in app switcher, re-locks after backgrounding, and avoids biometric-prompt lifecycle loop',
      (WidgetTester tester) async {
        final keyStore = InMemoryKeyStoreService(initialAppLockEnabled: true);
        final appLock = _FakeAppLockService(authResults: [true]);

        await tester.pumpWidget(
          MaterialApp(
            home: AppLockGate(
              keyStore: keyStore,
              appLockService: appLock,
              child: const Scaffold(body: Text('Private Chart Content')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('app_lock_overlay')), findsNothing);

        // App goes inactive (e.g. app switcher) -> shield shown
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        expect(find.byKey(const Key('app_lock_overlay')), findsOneWidget);

        // App pauses in background -> locks
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();

        // Set up an in-flight biometric prompt that triggers inactive -> resumed
        final authCompleter = Completer<bool>();
        appLock.pendingAuth = authCompleter;

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(appLock.authenticateCalls, 2);

        // OS biometric modal triggers inactive -> resumed while authenticating;
        // must NOT trigger a duplicate authenticate() call or re-lock after auth
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(appLock.authenticateCalls, 2);

        authCompleter.complete(true);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('app_lock_overlay')), findsNothing);
        expect(find.text('Private Chart Content'), findsOneWidget);
      },
    );

    testWidgets(
      'auto-disables App Lock and unlocks if device auth is no longer supported',
      (WidgetTester tester) async {
        final keyStore = InMemoryKeyStoreService(initialAppLockEnabled: true);
        final appLock = _FakeAppLockService(supported: false);

        await tester.pumpWidget(
          MaterialApp(
            home: AppLockGate(
              keyStore: keyStore,
              appLockService: appLock,
              child: const Scaffold(body: Text('Private Chart Content')),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('app_lock_overlay')), findsNothing);
        expect(await keyStore.isAppLockEnabled(), isFalse);
        expect(appLock.authenticateCalls, 0);
      },
    );
  });
}
