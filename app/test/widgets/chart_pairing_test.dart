import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:petal_count/logic/logic.dart';
import 'package:petal_count/screens/security/chart_pairing_pending_screen.dart';
import 'package:petal_count/screens/settings/partner_pairing_card.dart';
import 'package:petal_count/widgets/chart_pairing_dialog.dart';

class _SpyPairingDbService extends InMemoryDatabaseService {
  PairingPayload? payloadToReturn;
  final List<PairingPayload> acceptedPayloads = [];
  final List<String> rotatedChartIds = [];
  Object? acceptError;
  Object? rotateError;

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
  }

  @override
  Future<void> rotateChartKey(String chartId) async {
    if (rotateError != null) throw rotateError!;
    rotatedChartIds.add(chartId);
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
}
