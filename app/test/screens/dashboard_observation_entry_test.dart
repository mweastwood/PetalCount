import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:petal_count/logic/logic.dart';
import 'package:petal_count/screens/chart_screen.dart';
import 'package:petal_count/screens/dashboard_screen.dart';
import 'package:petal_count/widgets/add_observation_dialog.dart';
import 'package:petal_count/widgets/chart/chart_grid_stamp_cell.dart';
import 'package:petal_count/widgets/wizard/wizard.dart';

void main() {
  group('DashboardScreen Observation Entry Consistency', () {
    testWidgets(
      'empty-dashboard CTA opens 4-category picker and launches selected category with current time',
      (WidgetTester tester) async {
        final db = InMemoryDatabaseService();
        await db.createChart();
        await Services.init(dbService: db);

        final now = DateTime(2026, 8, 10, 14, 30);

        await tester.pumpWidget(
          MaterialApp(home: DashboardScreen(todayOverride: now)),
        );
        await tester.pumpAndSettle();

        expect(find.text('Log First Observation'), findsOneWidget);
        await tester.tap(find.text('Log First Observation'));
        await tester.pumpAndSettle();

        expect(find.byType(ObservationCategoryPickerSheet), findsOneWidget);
        await tester.tap(find.text('Log bleeding'));
        await tester.pumpAndSettle();

        expect(find.byType(AddObservationDialog), findsOneWidget);
        expect(find.text('Log Bleeding'), findsOneWidget);
        expect(find.text('2:30 PM'), findsOneWidget);
        expect(find.text('Add time'), findsNothing);
      },
    );

    testWidgets(
      'tapping an empty past day on Timeline opens 4-category picker and launches AddObservationDialog with Add time',
      (WidgetTester tester) async {
        final db = InMemoryDatabaseService();
        await db.createChart();
        await db.saveObservation(
          date: DateTime(2026, 8, 8, 9, 0),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: const [],
          consistencies: const [],
          bleeding: Bleeding.heavy,
          bleedingColor: 'R',
          painLevel: 0,
          painTypes: const [],
          comment: '',
        );
        await Services.init(dbService: db);

        final today = DateTime(2026, 8, 10, 15, 0);

        await tester.pumpWidget(
          MaterialApp(home: DashboardScreen(todayOverride: today)),
        );
        await tester.pumpAndSettle();

        // Day 2 (Aug 09, yesterday) is unlogged on the Timeline
        final yesterdayPlaceholder = find.text(
          'Day 2 • Tap to log observation',
        );
        expect(yesterdayPlaceholder, findsOneWidget);

        await tester.tap(yesterdayPlaceholder);
        await tester.pumpAndSettle();

        expect(find.byType(ObservationCategoryPickerSheet), findsOneWidget);
        await tester.tap(find.text('Log intercourse'));
        await tester.pumpAndSettle();

        expect(find.byType(AddObservationDialog), findsOneWidget);
        expect(find.text('Log Intercourse'), findsOneWidget);
        expect(find.text('Add time'), findsOneWidget);
        expect(find.textContaining('12:00 AM'), findsNothing);
      },
    );

    testWidgets(
      'switching to Chart tab and tapping an empty past ChartGridStampCell opens 4-category picker and launches AddObservationDialog with Add time',
      (WidgetTester tester) async {
        final db = InMemoryDatabaseService();
        await db.createChart();
        await db.saveObservation(
          date: DateTime(2026, 8, 8, 9, 0),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: const [],
          consistencies: const [],
          bleeding: Bleeding.heavy,
          bleedingColor: 'R',
          painLevel: 0,
          painTypes: const [],
          comment: '',
        );
        await Services.init(dbService: db);

        final today = DateTime(2026, 8, 10, 15, 0);

        await tester.pumpWidget(
          MaterialApp(home: DashboardScreen(todayOverride: today)),
        );
        await tester.pumpAndSettle();

        // Switch to Chart tab
        await tester.tap(find.text('Chart'));
        await tester.pumpAndSettle();
        expect(find.byType(ChartScreen), findsOneWidget);

        // Day 2 (Aug 09, yesterday) is an empty past ChartGridStampCell
        final emptyPastCell = find.byWidgetPredicate(
          (w) =>
              w is ChartGridStampCell &&
              w.entry == null &&
              w.dayDate.dateKey == '2026-08-09',
        );
        expect(emptyPastCell, findsOneWidget);

        await tester.tap(emptyPastCell);
        await tester.pumpAndSettle();

        expect(find.byType(ObservationCategoryPickerSheet), findsOneWidget);
        await tester.tap(find.text('Log mucus'));
        await tester.pumpAndSettle();

        expect(find.byType(AddObservationDialog), findsOneWidget);
        expect(find.text('Log Mucus Observation'), findsOneWidget);
        expect(find.text('Add time'), findsOneWidget);
        expect(find.textContaining('12:00 AM'), findsNothing);
      },
    );
  });
}
