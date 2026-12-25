import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:petal_count/logic/logic.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await Services.init();
  });

  group('AppRouteManager Unit & Widget Tests', () {
    testWidgets('handleUrlParameters parses /chart route', (tester) async {
      final routeManager = AppRouteManager(
        mockUri: Uri.parse('https://example.com/chart'),
      );

      ViewMode? updatedMode;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              return ElevatedButton(
                onPressed: () {
                  routeManager.handleUrlParameters(
                    context: context,
                    onViewModeChanged: (mode) {
                      updatedMode = mode;
                    },
                    currentViewMode: ViewMode.observations,
                  );
                },
                child: const Text('Test'),
              );
            },
          ),
        ),
      );

      await tester.tap(find.text('Test'));
      await tester.pumpAndSettle();

      expect(updatedMode, ViewMode.chart);
    });

    testWidgets('handleUrlParameters parses /observations route', (
      tester,
    ) async {
      final routeManager = AppRouteManager(
        mockUri: Uri.parse('https://example.com/observations'),
      );

      ViewMode? updatedMode;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              return ElevatedButton(
                onPressed: () {
                  routeManager.handleUrlParameters(
                    context: context,
                    onViewModeChanged: (mode) {
                      updatedMode = mode;
                    },
                    currentViewMode: ViewMode.chart,
                  );
                },
                child: const Text('Test'),
              );
            },
          ),
        ),
      );

      await tester.tap(find.text('Test'));
      await tester.pumpAndSettle();

      expect(updatedMode, ViewMode.observations);
    });

    testWidgets('handleUrlParameters opens SettingsScreen for /settings', (
      tester,
    ) async {
      final routeManager = AppRouteManager(
        mockUri: Uri.parse('https://example.com/settings'),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              return ElevatedButton(
                onPressed: () {
                  routeManager.handleUrlParameters(
                    context: context,
                    onViewModeChanged: (_) {},
                    currentViewMode: ViewMode.observations,
                  );
                },
                child: const Text('Test'),
              );
            },
          ),
        ),
      );

      await tester.tap(find.text('Test'));
      await tester.pumpAndSettle();

      expect(find.text('Settings & Configuration'), findsOneWidget);
    });

    testWidgets('handleUrlParameters opens ChartSelectionScreen for /charts', (
      tester,
    ) async {
      final routeManager = AppRouteManager(
        mockUri: Uri.parse('https://example.com/charts'),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              return ElevatedButton(
                onPressed: () {
                  routeManager.handleUrlParameters(
                    context: context,
                    onViewModeChanged: (_) {},
                    currentViewMode: ViewMode.observations,
                  );
                },
                child: const Text('Test'),
              );
            },
          ),
        ),
      );

      await tester.tap(find.text('Test'));
      await tester.pumpAndSettle();

      expect(find.text('Select Chart'), findsOneWidget);
    });

    testWidgets('handleUrlParameters parses /supplements route', (
      tester,
    ) async {
      final routeManager = AppRouteManager(
        mockUri: Uri.parse('https://example.com/supplements'),
      );

      ViewMode? updatedMode;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              return ElevatedButton(
                onPressed: () {
                  routeManager.handleUrlParameters(
                    context: context,
                    onViewModeChanged: (mode) {
                      updatedMode = mode;
                    },
                    currentViewMode: ViewMode.observations,
                  );
                },
                child: const Text('Test'),
              );
            },
          ),
        ),
      );

      await tester.tap(find.text('Test'));
      await tester.pumpAndSettle();

      expect(updatedMode, ViewMode.supplements);
    });

    test('updateUrlPath is a no-op on non-web platforms and does not throw', () {
      final routeManager = AppRouteManager();
      // On non-web platforms (kIsWeb == false), updateUrlPath safely no-ops
      for (final mode in ViewMode.values) {
        expect(
          () => routeManager.updateUrlPath(mode),
          returnsNormally,
          reason:
              'updateUrlPath($mode) should execute safely on non-web platforms',
        );
      }
    });

    test(
      'updateUrlPathRaw is a no-op on non-web platforms and does not throw',
      () {
        final routeManager = AppRouteManager();
        const testPaths = [
          '/observations',
          '/chart',
          '/settings',
          '/supplements',
          '/charts',
          '/custom-route',
        ];
        // On non-web platforms (kIsWeb == false), updateUrlPathRaw safely no-ops
        for (final path in testPaths) {
          expect(
            () => routeManager.updateUrlPathRaw(path),
            returnsNormally,
            reason:
                'updateUrlPathRaw($path) should execute safely on non-web platforms',
          );
        }
      },
    );

    test(
      'capturePendingPairingFromUri extracts #pair= fragment into memory and immediately scrubs URL fragment',
      () {
        AppRouteManager.clearPendingPairingPayload();
        final payload = PairingPayload(
          chartId: 'chart_fragment_1',
          keyId: '33333333-3333-4333-8333-333333333333',
          chartKeyBytes: List.generate(32, (i) => i + 10),
        );
        final uri = PairingPayloadCodec.toFragmentUrl(
          baseUri: Uri.https('petal-count-dev.web.app', '/'),
          payload: payload,
        );

        var clearedCount = 0;
        final captured = AppRouteManager.capturePendingPairingFromUri(
          uri: uri,
          onFragmentCleared: () => clearedCount++,
        );

        expect(captured, equals(payload));
        expect(AppRouteManager.pendingPairingPayload.value, equals(payload));
        expect(clearedCount, equals(1));

        AppRouteManager.clearPendingPairingPayload();
        expect(AppRouteManager.pendingPairingPayload.value, isNull);
      },
    );

    test(
      'capturePendingPairingFromUri scrubs malformed #pair= fragments and ignores ?pair= query parameters',
      () async {
        AppRouteManager.clearPendingPairingPayload();

        var clearedCount = 0;
        final malformed = AppRouteManager.capturePendingPairingFromUri(
          uri: Uri.parse(
            'https://petal-count-dev.web.app/#pair=not_a_valid_code',
          ),
          onFragmentCleared: () => clearedCount++,
        );
        expect(malformed, isNull);
        expect(AppRouteManager.pendingPairingPayload.value, isNull);
        expect(clearedCount, equals(1));

        // Query param ?pair= is never accepted.
        final queryOnly = AppRouteManager.capturePendingPairingFromUri(
          uri: Uri.parse(
            'https://petal-count-dev.web.app/?pair=petalpair1:abc',
          ),
          onFragmentCleared: () => clearedCount++,
        );
        expect(queryOnly, isNull);
        expect(clearedCount, equals(1));

        // Services.signOut clears pending pairing payload.
        AppRouteManager.pendingPairingPayload.value = PairingPayload(
          chartId: 'chart_signout',
          keyId: '44444444-4444-4444-8444-444444444444',
          chartKeyBytes: List.filled(32, 7),
        );
        await Services.signOut();
        expect(AppRouteManager.pendingPairingPayload.value, isNull);
      },
    );
  });
}
