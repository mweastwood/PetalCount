import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:petal_count/widgets/wizard/wizard.dart';

void main() {
  group('ObservationCategoryPickerSheet Tests', () {
    testWidgets('renders all 4 categories and returns selected category', (
      WidgetTester tester,
    ) async {
      final cases = <(String, ObservationCategory)>[
        ('Log mucus', ObservationCategory.mucus),
        ('Log bleeding', ObservationCategory.bleeding),
        ('Log pain', ObservationCategory.pain),
        ('Log intercourse', ObservationCategory.intercourse),
      ];

      for (final (label, expected) in cases) {
        ObservationCategory? picked;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () async {
                    picked = await ObservationCategoryPickerSheet.show(
                      context,
                      targetDate: DateTime(2026, 8, 5),
                    );
                  },
                  child: const Text('Open Picker'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open Picker'));
        await tester.pumpAndSettle();

        expect(find.text('Log Observation'), findsOneWidget);
        expect(find.text('Wednesday, Aug 05'), findsOneWidget);
        expect(find.text('Log mucus'), findsOneWidget);
        expect(find.text('Log bleeding'), findsOneWidget);
        expect(find.text('Log pain'), findsOneWidget);
        expect(find.text('Log intercourse'), findsOneWidget);

        await tester.tap(find.text(label));
        await tester.pumpAndSettle();

        expect(picked, expected);
      }
    });

    testWidgets('close button dismisses sheet with null result', (
      WidgetTester tester,
    ) async {
      ObservationCategory? picked = ObservationCategory.full;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  picked = await ObservationCategoryPickerSheet.show(context);
                },
                child: const Text('Open Picker'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Picker'));
      await tester.pumpAndSettle();

      expect(find.text('Choose what you would like to record'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();

      expect(picked, isNull);
    });
  });
}
