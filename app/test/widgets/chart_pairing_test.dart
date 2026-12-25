import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:petal_count/logic/logic.dart';
import 'package:petal_count/main.dart';
import 'package:petal_count/screens/dashboard_screen.dart';
import 'package:petal_count/screens/security/chart_pairing_pending_screen.dart';
import 'package:petal_count/screens/settings/partner_pairing_card.dart';
import 'package:petal_count/widgets/chart_pairing_dialog.dart';

class _SpyPairingDbService extends InMemoryDatabaseService {
  PairingPayload? payloadToReturn;
  final List<PairingPayload> acceptedPayloads = [];
  final List<String> rotatedChartIds = [];
  Object? acceptError;
  Object? rotateError;
  Future<void> Function(PairingPayload payload)? onAcceptOverride;

  StreamController<User?>? customAuthController;
  StreamController<List<Map<String, dynamic>>>? customChartsController;
  User? customUser;
  String? customChartId;
  bool overrideChartId = false;

  @override
  User? get currentUser => customUser ?? super.currentUser;

  @override
  String? get currentChartId =>
      overrideChartId ? customChartId : super.currentChartId;

  @override
  Stream<User?> get authStateChanges =>
      customAuthController?.stream ?? super.authStateChanges;

  @override
  Stream<List<Map<String, dynamic>>> streamAvailableCharts() =>
      customChartsController?.stream ?? super.streamAvailableCharts();

  @override
  Future<PairingPayload> createChartPairingPayload(String chartId) async {
    return payloadToReturn ??
        PairingPayload(
          chartId: chartId,
          keyId: '11111111-1111-4111-8111-111111111111',
          chartKeyBytes: List.generate(32, (i) => i + 1),
        );
  }

  @override
  Future<void> acceptChartPairingPayload(PairingPayload payload) async {
    if (acceptError != null) throw acceptError!;
    acceptedPayloads.add(payload);
    if (onAcceptOverride != null) {
      await onAcceptOverride!(payload);
    }
  }

  @override
  Future<void> rotateChartKey(String chartId) async {
    if (rotateError != null) throw rotateError!;
    rotatedChartIds.add(chartId);
  }
}

class _AlwaysUnlockedKeyManager extends KeyManagerService {
  _AlwaysUnlockedKeyManager({required super.keyStore})
    : super(
        passkeyPrf: UnsupportedPasskeyPrfService(),
        remoteStore: InMemoryUserKeyRemoteStore(),
      );

  UserKeyStatus _overrideStatus = UserKeyStatus.unlocked;
  String? _overrideUid = 'user_1';

  @override
  bool get isEnforced => true;

  @override
  UserKeyStatus get status => _overrideStatus;

  @override
  String? get activeUserId => _overrideUid;

  @override
  Future<void> syncForUser(String uid) async {
    _overrideUid = uid;
    _overrideStatus = UserKeyStatus.unlocked;
    notifyListeners();
  }
}

void main() {
  late _SpyPairingDbService db;
  late PairingPayload samplePayload;
  late String sampleCode;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    AppRouteManager.clearPendingPairingPayload();
    db = _SpyPairingDbService();
    await Services.init(dbService: db);
    samplePayload = PairingPayload(
      chartId: 'chart_pair_1',
      keyId: '22222222-2222-4222-8222-222222222222',
      chartKeyBytes: List.generate(32, (i) => 255 - i),
    );
    sampleCode = PairingPayloadCodec.encode(samplePayload);
    db.payloadToReturn = samplePayload;
  });

  tearDown(() {
    AppRouteManager.clearPendingPairingPayload();
  });

  group('ChartPairingDialog Sharer View', () {
    testWidgets(
      'renders QR SVG, pairing code, and copies code & #pair= fragment link',
      (tester) async {
        String? lastClipboardText;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                lastClipboardText =
                    (call.arguments as Map<dynamic, dynamic>)['text']
                        as String?;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () => ChartPairingDialog.showShare(
                    context,
                    chartId: 'chart_pair_1',
                  ),
                  child: const Text('Open Share'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open Share'));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('pairing_qr_code')), findsOneWidget);
        expect(find.byKey(const Key('pairing_code_display')), findsOneWidget);
        expect(find.text(sampleCode), findsOneWidget);

        final copyCodeFinder = find.byKey(
          const Key('copy_pairing_code_button'),
        );
        await tester.ensureVisible(copyCodeFinder);
        await tester.tap(copyCodeFinder);
        await tester.pump();
        expect(lastClipboardText, equals(sampleCode));

        final copyLinkFinder = find.byKey(
          const Key('copy_pairing_link_button'),
        );
        await tester.ensureVisible(copyLinkFinder);
        await tester.tap(copyLinkFinder);
        await tester.pump();
        expect(lastClipboardText, contains('#pair='));
        expect(
          PairingPayloadCodec.decode(lastClipboardText!),
          equals(samplePayload),
        );
      },
    );
  });

  group('ChartPairingPendingScreen & Receiver Flow', () {
    testWidgets(
      'pasting valid pairing code unlocks chart and rejects mismatched chartId',
      (tester) async {
        var pairedCallbackCount = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: ChartPairingPendingScreen(
              chartId: 'chart_pair_1',
              onPaired: () => pairedCallbackCount++,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Wrong chart payload rejected before hitting database.
        final wrongChartCode = PairingPayloadCodec.encode(
          PairingPayload(
            chartId: 'different_chart',
            keyId: samplePayload.keyId,
            chartKeyBytes: samplePayload.chartKeyBytes,
          ),
        );
        await tester.enterText(
          find.byKey(const Key('pairing_code_input')),
          wrongChartCode,
        );
        final submitFinder = find.byKey(
          const Key('submit_pairing_code_button'),
        );
        await tester.ensureVisible(submitFinder);
        await tester.tap(submitFinder);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('pairing_error_text')), findsOneWidget);
        expect(find.textContaining('different chart'), findsOneWidget);
        expect(db.acceptedPayloads, isEmpty);

        // Valid pairing code succeeds.
        await tester.enterText(
          find.byKey(const Key('pairing_code_input')),
          sampleCode,
        );
        await tester.ensureVisible(submitFinder);
        await tester.tap(submitFinder);
        await tester.pumpAndSettle();

        expect(db.acceptedPayloads, equals([samplePayload]));
        expect(pairedCallbackCount, equals(1));
      },
    );

    testWidgets(
      'auto-populates from AppRouteManager.pendingPairingPayload and clears it on success',
      (tester) async {
        AppRouteManager.pendingPairingPayload.value = samplePayload;
        var paired = false;

        await tester.pumpWidget(
          MaterialApp(
            home: ChartPairingPendingScreen(
              chartId: 'chart_pair_1',
              isRecovery: true,
              onPaired: () => paired = true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Recover Chart Access'), findsOneWidget);
        expect(
          find.byKey(const Key('pairing_link_detected_banner')),
          findsOneWidget,
        );

        final submitFinder = find.byKey(
          const Key('submit_pairing_code_button'),
        );
        await tester.ensureVisible(submitFinder);
        await tester.tap(submitFinder);
        await tester.pumpAndSettle();

        expect(paired, isTrue);
        expect(db.acceptedPayloads, equals([samplePayload]));
        expect(AppRouteManager.pendingPairingPayload.value, isNull);
      },
    );

    testWidgets('QR scanner callback populates and submits pairing payload', (
      tester,
    ) async {
      var paired = false;
      await tester.pumpWidget(
        MaterialApp(
          home: ChartPairingPendingScreen(
            chartId: 'chart_pair_1',
            qrScanner: (_) async => sampleCode,
            onPaired: () => paired = true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('scan_pairing_qr_button')));
      await tester.pumpAndSettle();

      expect(paired, isTrue);
      expect(db.acceptedPayloads, equals([samplePayload]));
    });
  });

  group('PartnerPairingCard', () {
    testWidgets(
      'renders key rotation pending banner and invokes rotateChartKey after confirmation',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: PartnerPairingCard(
                  chartId: 'chart_pair_1',
                  hasOtherCollaborators: false,
                  keyRotationPending: true,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('key_rotation_pending_banner')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('rotate_chart_key_button')));
        await tester.pumpAndSettle();

        expect(find.text('Rotate Chart Encryption Key?'), findsOneWidget);
        await tester.tap(
          find.byKey(const Key('confirm_rotate_chart_key_button')),
        );
        await tester.pumpAndSettle();

        expect(db.rotatedChartIds, equals(['chart_pair_1']));
      },
    );
  });

  group('AuthGate & _ActiveChartPairingGate Lifecycle', () {
    testWidgets(
      'transitions unpaired -> Dashboard without disposed-controller error, handles remote rotation recovery, and fails closed on error/missing chart',
      (tester) async {
        final authCtrl = StreamController<User?>.broadcast();
        final chartsCtrl =
            StreamController<List<Map<String, dynamic>>>.broadcast();
        addTearDown(() async {
          await authCtrl.close();
          await chartsCtrl.close();
        });

        final user = MockUser(uid: 'user_1', email: 'bob@example.com');
        db.customAuthController = authCtrl;
        db.customChartsController = chartsCtrl;
        db.customUser = user;
        db.overrideChartId = true;
        db.customChartId = 'chart_pair_1';

        // Simulate real Firestore: chart snapshot flips needsPairing=false
        // BEFORE acceptChartPairingPayload finishes awaiting post-commit writes!
        final postCommitCompleter = Completer<void>();
        db.onAcceptOverride = (_) async {
          chartsCtrl.add([
            {
              'id': 'chart_pair_1',
              'isEncrypted': true,
              'encryptionVersion': 1,
              'needsPairing': false,
              'decryptionError': false,
            },
          ]);
          await postCommitCompleter.future;
        };

        final keyManager = _AlwaysUnlockedKeyManager(
          keyStore: InMemoryKeyStoreService(),
        );
        addTearDown(keyManager.dispose);

        await tester.pumpWidget(
          MaterialApp(home: AuthGate(keyManager: keyManager)),
        );
        authCtrl.add(user);
        await tester.pump();

        // Emit unpaired encrypted chart -> renders ChartPairingPendingScreen.
        chartsCtrl.add([
          {
            'id': 'chart_pair_1',
            'isEncrypted': true,
            'encryptionVersion': 1,
            'needsPairing': true,
            'decryptionError': false,
          },
        ]);
        await tester.pumpAndSettle();
        expect(find.byType(ChartPairingPendingScreen), findsOneWidget);

        // Submit pairing code; snapshot swaps to Dashboard BEFORE Future completes!
        AppRouteManager.pendingPairingPayload.value = samplePayload;
        await tester.pumpAndSettle();
        final submitFinder = find.byKey(
          const Key('submit_pairing_code_button'),
        );
        await tester.ensureVisible(submitFinder);
        await tester.tap(submitFinder);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Gate already swapped out ChartPairingPendingScreen for DashboardScreen.
        expect(find.byType(DashboardScreen), findsOneWidget);
        expect(find.byType(ChartPairingPendingScreen), findsNothing);

        // Now resolve acceptChartPairingPayload: must NOT throw disposed-controller FlutterError!
        postCommitCompleter.complete();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(AppRouteManager.pendingPairingPayload.value, isNull);

        // Remote key rotation triggers decryptionError -> kicks back to Recovery screen.
        chartsCtrl.add([
          {
            'id': 'chart_pair_1',
            'isEncrypted': true,
            'encryptionVersion': 1,
            'needsPairing': false,
            'decryptionError': true,
          },
        ]);
        await tester.pumpAndSettle();
        expect(find.text('Recover Chart Access'), findsOneWidget);

        // Missing activeChart fails closed (never renders DashboardScreen).
        chartsCtrl.add(const []);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('active_chart_gate_missing_screen')),
          findsOneWidget,
        );
        expect(find.byType(DashboardScreen), findsNothing);

        // Stream error fails closed (never renders DashboardScreen).
        chartsCtrl.addError(Exception('transient Firestore error'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('active_chart_gate_error_screen')),
          findsOneWidget,
        );
        expect(find.byType(DashboardScreen), findsNothing);
      },
    );

    testWidgets(
      'AuthGate clears AppRouteManager.pendingPairingPayload on external auth drop and account switch without setState-during-build errors',
      (tester) async {
        final authCtrl = StreamController<User?>.broadcast();
        final chartsCtrl =
            StreamController<List<Map<String, dynamic>>>.broadcast();
        addTearDown(() async {
          await authCtrl.close();
          await chartsCtrl.close();
        });

        final user1 = MockUser(uid: 'user_1', email: 'a@example.com');
        final user2 = MockUser(uid: 'user_2', email: 'b@example.com');
        db.customAuthController = authCtrl;
        db.customChartsController = chartsCtrl;
        db.customUser = user1;
        db.overrideChartId = true;
        db.customChartId = null;

        final keyManager = _AlwaysUnlockedKeyManager(
          keyStore: InMemoryKeyStoreService(),
        );
        addTearDown(keyManager.dispose);

        await tester.pumpWidget(
          MaterialApp(home: AuthGate(keyManager: keyManager)),
        );
        authCtrl.add(user1);
        await tester.pump();
        // Emit chart list so ChartSelectionScreen mounts its ValueListenableBuilder
        // subscribed to AppRouteManager.pendingPairingPayload!
        chartsCtrl.add(const []);
        await tester.pumpAndSettle();

        // Set pending pairing payload while signed in as user_1 -> banner mounts.
        AppRouteManager.pendingPairingPayload.value = samplePayload;
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('pending_pairing_link_card')),
          findsOneWidget,
        );

        // Account switch to user_2 MUST clear pendingPairingPayload without throwing!
        db.customUser = user2;
        authCtrl.add(user2);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(AppRouteManager.pendingPairingPayload.value, isNull);

        // Mount ChartSelectionScreen for user_2, re-set payload, then drop auth -> MUST clear without throwing!
        chartsCtrl.add(const []);
        await tester.pumpAndSettle();
        AppRouteManager.pendingPairingPayload.value = samplePayload;
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('pending_pairing_link_card')),
          findsOneWidget,
        );

        db.customUser = null;
        authCtrl.add(null);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(AppRouteManager.pendingPairingPayload.value, isNull);
      },
    );

    testWidgets(
      'DashboardScreen displays pending #pair= banner when already signed in and clears it on Dismiss',
      (tester) async {
        AppRouteManager.pendingPairingPayload.value = samplePayload;

        await tester.pumpWidget(const MaterialApp(home: DashboardScreen()));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('dashboard_pending_pairing_banner')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('dashboard_dismiss_pairing_button')),
        );
        await tester.pumpAndSettle();

        expect(AppRouteManager.pendingPairingPayload.value, isNull);
        expect(
          find.byKey(const Key('dashboard_pending_pairing_banner')),
          findsNothing,
        );
      },
    );
  });
}
