import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:petal_count/logic/logic.dart';
import 'package:petal_count/screens/settings/security_settings_card.dart';
import 'package:petal_count/widgets/app_lock_gate.dart';

class _FakeAppLockService implements AppLockService {
  AppLockAvailability availability;
  final List<AppLockAuthOutcome> outcomes;
  int authenticateCalls = 0;
  Completer<AppLockAuthOutcome>? pendingAuth;
  bool _isAuthenticating = false;

  _FakeAppLockService({
    this.availability = AppLockAvailability.available,
    List<AppLockAuthOutcome>? outcomes,
  }) : outcomes = List<AppLockAuthOutcome>.from(
         outcomes ?? [AppLockAuthOutcome.authenticated],
       );

  @override
  bool get isAuthenticating => _isAuthenticating;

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
    _isAuthenticating = true;
    try {
      if (pendingAuth != null) {
        final result = await pendingAuth!.future;
        pendingAuth = null;
        return result;
      }
      if (outcomes.isEmpty) return AppLockAuthOutcome.canceledOrFailed;
      return outcomes.removeAt(0);
    } finally {
      _isAuthenticating = false;
    }
  }

  @override
  Future<bool> authenticate({required String reason}) async {
    return (await authenticateWithOutcome(reason: reason)) ==
        AppLockAuthOutcome.authenticated;
  }
}

class _UncachedKeyStore extends InMemoryKeyStoreService {
  final Completer<bool> loadCompleter = Completer<bool>();
  bool _loaded = false;
  bool _value = false;

  @override
  bool? get cachedAppLockEnabled => _loaded ? _value : null;

  @override
  Future<bool> isAppLockEnabled() async {
    final result = await loadCompleter.future;
    _loaded = true;
    _value = result;
    return result;
  }
}

void main() {
  group('AppLockGate Widget Tests', () {
    testWidgets(
      'works inside MaterialApp.builder + AppLockBackButtonGuard, preserves pushed route & form state, and blocks Back & focus while locked',
      (WidgetTester tester) async {
        final keyStore = InMemoryKeyStoreService(initialAppLockEnabled: false);
        final appLock = _FakeAppLockService(
          outcomes: [
            AppLockAuthOutcome.canceledOrFailed,
            AppLockAuthOutcome.authenticated,
          ],
        );
        final lockShield = ValueNotifier<bool>(false);
        final pushedFieldFocus = FocusNode();
        addTearDown(() {
          lockShield.dispose();
          pushedFieldFocus.dispose();
        });

        await tester.pumpWidget(
          AppLockBackButtonGuard(
            isLocked: lockShield,
            child: MaterialApp(
              home: Builder(
                builder: (context) => Scaffold(
                  body: Column(
                    children: [
                      const TextField(key: Key('note_field')),
                      ElevatedButton(
                        onPressed: () {
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => Scaffold(
                                body: Column(
                                  children: [
                                    const Text('Pushed Route Content'),
                                    TextField(
                                      key: const Key('pushed_field'),
                                      focusNode: pushedFieldFocus,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                        child: const Text('Push'),
                      ),
                    ],
                  ),
                ),
              ),
              builder: (context, child) => AppLockGate(
                keyStore: keyStore,
                appLockService: appLock,
                onShieldChanged: (active) => lockShield.value = active,
                child: child!,
              ),
            ),
          ),
        );

        // Push a route and focus a TextField on it
        await tester.tap(find.text('Push'));
        await tester.pumpAndSettle();
        expect(find.text('Pushed Route Content'), findsOneWidget);
        await tester.tap(find.byKey(const Key('pushed_field')));
        await tester.enterText(find.byKey(const Key('pushed_field')), 'draft');
        expect(pushedFieldFocus.hasFocus, isTrue);

        // Enable App Lock externally, transition resumed -> inactive -> hidden -> paused
        await keyStore.setAppLockEnabled(true);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        expect(find.byKey(const Key('app_lock_overlay')), findsOneWidget);
        expect(pushedFieldFocus.hasFocus, isFalse);

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();

        // Return to foreground: paused -> hidden -> inactive -> resumed; first auth fails -> stays locked
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('app_lock_overlay')), findsOneWidget);

        // Pressing Android Back button while locked MUST NOT pop pushed route
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('app_lock_overlay')), findsOneWidget);

        // Tap Unlock -> succeeds and reveals intact pushed route & form draft
        await tester.tap(find.byKey(const Key('app_lock_unlock_button')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('app_lock_overlay')), findsNothing);
        expect(find.text('Pushed Route Content'), findsOneWidget);
        expect(find.text('draft'), findsOneWidget);
      },
    );

    testWidgets(
      'fails closed on transient availability/auth errors without disabling App Lock',
      (WidgetTester tester) async {
        final keyStore = InMemoryKeyStoreService(initialAppLockEnabled: true);
        final appLock = _FakeAppLockService(
          availability: AppLockAvailability.error,
        );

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

        // Must stay locked and MUST NOT disable App Lock!
        expect(find.byKey(const Key('app_lock_overlay')), findsOneWidget);
        expect(await keyStore.isAppLockEnabled(), isTrue);
        expect(find.textContaining('temporarily unavailable'), findsOneWidget);

        // Once error clears, tapping Unlock succeeds
        appLock.availability = AppLockAvailability.available;
        await tester.tap(find.byKey(const Key('app_lock_unlock_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('app_lock_overlay')), findsNothing);
      },
    );

    testWidgets(
      'stays locked if app is backgrounded while authenticate() is in flight and resolves true',
      (WidgetTester tester) async {
        final keyStore = InMemoryKeyStoreService(initialAppLockEnabled: true);
        final appLock = _FakeAppLockService();
        final completer = Completer<AppLockAuthOutcome>();
        appLock.pendingAuth = completer;

        await tester.pumpWidget(
          MaterialApp(
            home: AppLockGate(
              keyStore: keyStore,
              appLockService: appLock,
              child: const Scaffold(body: Text('Private Chart Content')),
            ),
          ),
        );
        await tester.pump();
        expect(appLock.authenticateCalls, 1);

        // User backgrounds the app while prompt is in flight
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();

        // Prompt resolves authenticated while app is paused -> MUST stay locked
        completer.complete(AppLockAuthOutcome.authenticated);
        await tester.pump();
        expect(find.byKey(const Key('app_lock_overlay')), findsOneWidget);

        // Returning to foreground prompts fresh unlock and succeeds
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(appLock.authenticateCalls, 2);
        expect(find.byKey(const Key('app_lock_overlay')), findsNothing);
      },
    );

    testWidgets(
      'does not conflict when SecuritySettingsCard runs confirmation prompt while App Lock is ON',
      (WidgetTester tester) async {
        final keyStore = InMemoryKeyStoreService(initialAppLockEnabled: true);
        final appLock = _FakeAppLockService(
          outcomes: [AppLockAuthOutcome.authenticated],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SecuritySettingsCard(
                keyStore: keyStore,
                appLockService: appLock,
              ),
            ),
            builder: (context, child) => AppLockGate(
              keyStore: keyStore,
              appLockService: appLock,
              child: child!,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('app_lock_overlay')), findsNothing);
        expect(appLock.authenticateCalls, 1);

        // Tap switch to turn App Lock OFF; simulate OS prompt emitting
        // inactive -> paused -> resumed while SecuritySettingsCard authenticates
        final settingsCompleter = Completer<AppLockAuthOutcome>();
        appLock.pendingAuth = settingsCompleter;

        await tester.tap(find.byKey(const Key('app_lock_switch')));
        await tester.pump();
        expect(appLock.authenticateCalls, 2);

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        // AppLockGate MUST NOT cover SecuritySettingsCard while _appLock.isAuthenticating
        expect(find.byKey(const Key('app_lock_overlay')), findsNothing);

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        settingsCompleter.complete(AppLockAuthOutcome.authenticated);
        await tester.pumpAndSettle();

        expect(appLock.authenticateCalls, 2);
        expect(await keyStore.isAppLockEnabled(), isFalse);
        expect(find.byKey(const Key('app_lock_overlay')), findsNothing);
      },
    );

    testWidgets(
      'handles uncached cold-start resolution (fail closed on error, unlock when disabled)',
      (WidgetTester tester) async {
        final uncachedStore = _UncachedKeyStore();
        final appLock = _FakeAppLockService();

        await tester.pumpWidget(
          MaterialApp(
            home: AppLockGate(
              keyStore: uncachedStore,
              appLockService: appLock,
              child: const Scaffold(body: Text('Private Chart Content')),
            ),
          ),
        );

        // Fail closed while preference is resolving
        expect(find.byKey(const Key('app_lock_overlay')), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);

        // Storage error -> remains locked with retry button (never infinite spinner)
        uncachedStore.loadCompleter.completeError(Exception('Keystore error'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('app_lock_overlay')), findsOneWidget);
        expect(find.byKey(const Key('app_lock_unlock_button')), findsOneWidget);
      },
    );

    testWidgets(
      'clears switcher shield on inactive -> resumed without locking, and auto-disables when unavailable',
      (WidgetTester tester) async {
        final keyStore = InMemoryKeyStoreService(initialAppLockEnabled: true);
        final appLock = _FakeAppLockService(
          outcomes: [AppLockAuthOutcome.authenticated],
        );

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
        expect(appLock.authenticateCalls, 1);

        // Transient inactive (e.g. notification shade) -> resumed clears shield without re-authenticating
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        expect(find.byKey(const Key('app_lock_overlay')), findsOneWidget);

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(find.byKey(const Key('app_lock_overlay')), findsNothing);
        expect(appLock.authenticateCalls, 1);

        // Hidden re-locks, and if OS credentials were removed (unavailable), auto-disables cleanly
        appLock.availability = AppLockAvailability.unavailable;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('app_lock_overlay')), findsNothing);
        expect(await keyStore.isAppLockEnabled(), isFalse);
      },
    );
  });
}
