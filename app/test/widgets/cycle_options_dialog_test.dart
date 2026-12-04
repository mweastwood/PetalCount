import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:golden_toolkit/golden_toolkit.dart';
import 'package:petal_count/logic/logic.dart';
import 'package:petal_count/widgets/cycle_options_dialog.dart';

void main() {
  setUpAll(() async {
    await Services.init();
  });

  final cycle1 = Cycle(
    id: 'cycle-1',
    startDate: DateTime(2026, 1, 1),
    endDate: DateTime(2026, 1, 31),
  );

  final cycle2 = Cycle(id: 'cycle-2', startDate: DateTime(2026, 2, 1));

  final cycles = [cycle1, cycle2];

  Widget buildTestWidget({
    required Cycle cycle,
    required List<Cycle> cycles,
    DateTime? targetDate,
    DateTime? todayOverride,
    bool openAsBottomSheet = false,
  }) {
    return MaterialApp(
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.pink),
      home: Scaffold(
        body: openAsBottomSheet
            ? Builder(
                builder: (context) => Center(
                  child: ElevatedButton(
                    onPressed: () => CycleOptionsDialog.show(
                      context,
                      cycle: cycle,
                      cycles: cycles,
                      targetDate: targetDate,
                      todayOverride: todayOverride,
                    ),
                    child: const Text('Open Options Dialog'),
                  ),
                ),
              )
            : Center(
                child: SingleChildScrollView(
                  child: CycleOptionsDialog(
                    cycle: cycle,
                    cycles: cycles,
                    targetDate: targetDate,
                    todayOverride: todayOverride,
                  ),
                ),
              ),
      ),
    );
  }

  group('CycleOptionsDialog Render Tests', () {
    testWidgets(
      'renders Set Manual Peak Day, Adjust Cycle Start Date, Start New Cycle on [Date], and Delete Cycle Boundary when appropriate',
      (WidgetTester tester) async {
        final targetDate = DateTime(2026, 2, 15);

        await tester.pumpWidget(
          buildTestWidget(
            cycle: cycle2,
            cycles: cycles,
            targetDate: targetDate,
          ),
        );
        await tester.pumpAndSettle();

        // Verify Dialog Title & Header Info
        expect(find.text('Cycle Options'), findsOneWidget);
        expect(
          find.text('Current cycle start: February 01, 2026'),
          findsOneWidget,
        );

        // Verify "Start New Cycle on Feb 15, 2026" option
        expect(find.text('Start New Cycle on Feb 15, 2026'), findsOneWidget);
        expect(
          find.text(
            'Splits cycle and starts a new cycle boundary on this date',
          ),
          findsOneWidget,
        );

        // Verify "Set Manual Peak Day" option (and Clear option hidden when unset)
        expect(find.text('Set Manual Peak Day'), findsOneWidget);
        expect(
          find.text('Override automatic Peak Day detection for this cycle'),
          findsOneWidget,
        );
        expect(find.text('Clear Manual Peak Day'), findsNothing);

        // Verify "Adjust Cycle Start Date" option
        expect(find.text('Adjust Cycle Start Date'), findsOneWidget);
        expect(
          find.text('Change the start date for this cycle'),
          findsOneWidget,
        );

        // Verify "Delete Cycle Boundary" option
        expect(find.text('Delete Cycle Boundary'), findsOneWidget);
        expect(
          find.text(
            'Merges observations from this cycle into the previous cycle',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'renders Change Manual Peak Day and Clear Manual Peak Day when manualPeakDate is set',
      (WidgetTester tester) async {
        final cycleWithManualPeak = cycle2.copyWith(
          manualPeakDate: DateTime(2026, 2, 14),
        );

        await tester.pumpWidget(
          buildTestWidget(
            cycle: cycleWithManualPeak,
            cycles: [cycle1, cycleWithManualPeak],
            targetDate: null,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Cycle Options'), findsOneWidget);
        expect(find.text('Change Manual Peak Day'), findsOneWidget);
        expect(
          find.text('Manual Peak: Feb 14, 2026 — tap to change'),
          findsOneWidget,
        );
        expect(find.text('Clear Manual Peak Day'), findsOneWidget);
        expect(
          find.text('Revert to automatic Creighton Peak Day detection'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'shows auto-detected Peak Day subtitle when no manual override is set',
      (WidgetTester tester) async {
        final peakDate = DateTime(2026, 2, 12);
        final cycleWithAutoPeak = cycle2.copyWith(
          dailyEntries: {
            peakDate.dateKey: DailyEntry.raw(date: peakDate, peakDayLabel: 'P'),
          },
        );

        await tester.pumpWidget(
          buildTestWidget(
            cycle: cycleWithAutoPeak,
            cycles: [cycle1, cycleWithAutoPeak],
            targetDate: null,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Set Manual Peak Day'), findsOneWidget);
        expect(
          find.text('Auto-detected: Feb 12, 2026 — tap to override'),
          findsOneWidget,
        );
        expect(find.text('Clear Manual Peak Day'), findsNothing);
      },
    );

    testWidgets(
      'hides Start New Cycle on [Date] option when targetDate is null',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          buildTestWidget(cycle: cycle2, cycles: cycles, targetDate: null),
        );
        await tester.pumpAndSettle();

        expect(find.text('Cycle Options'), findsOneWidget);
        expect(find.textContaining('Start New Cycle on'), findsNothing);
        expect(find.text('Set Manual Peak Day'), findsOneWidget);
        expect(find.text('Adjust Cycle Start Date'), findsOneWidget);
        expect(find.text('Delete Cycle Boundary'), findsOneWidget);
      },
    );

    testWidgets(
      'hides Delete Cycle Boundary option when cycle is the first cycle',
      (WidgetTester tester) async {
        final targetDate = DateTime(2026, 1, 15);

        await tester.pumpWidget(
          buildTestWidget(
            cycle: cycle1,
            cycles: cycles,
            targetDate: targetDate,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Cycle Options'), findsOneWidget);
        expect(find.text('Start New Cycle on Jan 15, 2026'), findsOneWidget);
        expect(find.text('Set Manual Peak Day'), findsOneWidget);
        expect(find.text('Adjust Cycle Start Date'), findsOneWidget);
        expect(find.text('Delete Cycle Boundary'), findsNothing);
      },
    );
  });

  group('CycleOptionsDialog Golden Tests', () {
    testGoldens('CycleOptionsDialog UI with all options displayed', (
      tester,
    ) async {
      final targetDate = DateTime(2026, 2, 15);

      await tester.pumpWidgetBuilder(
        buildTestWidget(cycle: cycle2, cycles: cycles, targetDate: targetDate),
        surfaceSize: const Size(400, 600),
      );
      await tester.pumpAndSettle();

      await screenMatchesGolden(tester, 'cycle_options_dialog_all_options');
    });

    testGoldens('CycleOptionsDialog UI for first cycle without target date', (
      tester,
    ) async {
      await tester.pumpWidgetBuilder(
        buildTestWidget(cycle: cycle1, cycles: cycles, targetDate: null),
        surfaceSize: const Size(400, 500),
      );
      await tester.pumpAndSettle();

      await screenMatchesGolden(tester, 'cycle_options_dialog_first_cycle');
    });
  });

  group('CycleOptionsDialog Interactive Tests', () {
    testWidgets(
      'tapping Start New Cycle on [Date] calls startNewCycle and shows SnackBar',
      (WidgetTester tester) async {
        final targetDate = DateTime(2026, 2, 15);

        await tester.pumpWidget(
          buildTestWidget(
            cycle: cycle2,
            cycles: cycles,
            targetDate: targetDate,
            openAsBottomSheet: true,
          ),
        );
        await tester.pumpAndSettle();

        // Tap button to open bottom sheet dialog
        await tester.tap(find.text('Open Options Dialog'));
        await tester.pumpAndSettle();

        // Verify bottom sheet is displayed
        expect(find.text('Cycle Options'), findsOneWidget);

        // Tap "Start New Cycle on Feb 15, 2026"
        await tester.tap(find.text('Start New Cycle on Feb 15, 2026'));
        await tester.pumpAndSettle();

        // Verify bottom sheet is closed and SnackBar is shown
        expect(find.text('Cycle Options'), findsNothing);
        expect(find.text('New cycle started on Feb 15, 2026'), findsOneWidget);
      },
    );

    testWidgets(
      'tapping Set Manual Peak Day persists manualPeakDate, recalculates cycle, and Clear reverts to auto-detection',
      (WidgetTester tester) async {
        await Services.db.createChart();
        final start = DateTime(2026, 3, 1);
        final d10 = DateTime(2026, 3, 10);
        final d11 = DateTime(2026, 3, 11);
        await Services.db.startNewCycle(start, const ['6C']);
        await Services.db.saveObservation(
          date: d10,
          sensation: Sensation.wet,
          stretch: Stretch.stretchy,
          colors: const [MucusColor.clear],
          consistencies: const [Consistency.lubricative],
          bleeding: Bleeding.none,
          bleedingColor: '',
          painLevel: 0,
          painTypes: const [],
          comment: 'Peak mucus',
        );
        await Services.db.saveObservation(
          date: d11,
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: const [],
          consistencies: const [],
          bleeding: Bleeding.none,
          bleedingColor: '',
          painLevel: 0,
          painTypes: const [],
          comment: 'Dry day',
        );

        var persistedCycles = await Services.db.streamCycles().first;
        var activeCycle = persistedCycles.first;
        expect(activeCycle.dailyEntries['2026-03-10']?.peakDayLabel, 'P');

        await tester.pumpWidget(
          buildTestWidget(
            cycle: activeCycle,
            cycles: persistedCycles,
            targetDate: d11,
            todayOverride: DateTime(2026, 3, 20),
            openAsBottomSheet: true,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Open Options Dialog'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Set Manual Peak Day'));
        await tester.pumpAndSettle();

        expect(find.byType(DatePickerDialog), findsOneWidget);
        expect(find.text('Select Peak Day'), findsOneWidget);

        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();

        expect(find.text('Cycle Options'), findsNothing);
        expect(find.text('Peak Day set to Mar 11, 2026'), findsOneWidget);

        // Verify persisted DB state updated and recalculated
        persistedCycles = await Services.db.streamCycles().first;
        activeCycle = persistedCycles.first;
        expect(activeCycle.manualPeakDate, d11);
        expect(activeCycle.dailyEntries['2026-03-10']?.peakDayLabel, isNull);
        expect(activeCycle.dailyEntries['2026-03-11']?.peakDayLabel, 'P');
        expect(
          activeCycle.dailyEntries['2026-03-11']?.stampType,
          StampType.greenBaby,
        );

        // Clear the previous SnackBar before testing Clear Manual Peak Day
        ScaffoldMessenger.of(
          tester.element(find.byType(Scaffold)),
        ).clearSnackBars();
        await tester.pumpAndSettle();

        // Now open dialog with persisted manualPeakDate and clear it
        await tester.pumpWidget(
          buildTestWidget(
            cycle: activeCycle,
            cycles: persistedCycles,
            targetDate: null,
            todayOverride: DateTime(2026, 3, 20),
            openAsBottomSheet: true,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Open Options Dialog'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Clear Manual Peak Day'));
        await tester.pumpAndSettle();

        expect(find.text('Cycle Options'), findsNothing);
        expect(
          find.text('Manual Peak Day cleared; reverted to automatic detection'),
          findsOneWidget,
        );

        // Verify persisted DB state cleared and auto-detection restored
        persistedCycles = await Services.db.streamCycles().first;
        activeCycle = persistedCycles.first;
        expect(activeCycle.manualPeakDate, isNull);
        expect(activeCycle.dailyEntries['2026-03-10']?.peakDayLabel, 'P');
        expect(activeCycle.dailyEntries['2026-03-11']?.peakDayLabel, '1');
      },
    );

    testWidgets(
      'cancelling Set Manual Peak Day DatePicker does not update DB or show SnackBar',
      (WidgetTester tester) async {
        await Services.db.createChart();
        final start = DateTime(2026, 4, 1);
        await Services.db.startNewCycle(start, const ['6C']);
        final persistedCycles = await Services.db.streamCycles().first;

        await tester.pumpWidget(
          buildTestWidget(
            cycle: persistedCycles.first,
            cycles: persistedCycles,
            targetDate: DateTime(2026, 4, 10),
            todayOverride: DateTime(2026, 4, 20),
            openAsBottomSheet: true,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Open Options Dialog'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Set Manual Peak Day'));
        await tester.pumpAndSettle();

        expect(find.byType(DatePickerDialog), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        expect(find.textContaining('Peak Day set to'), findsNothing);
        final afterCancel = (await Services.db.streamCycles().first).first;
        expect(afterCancel.manualPeakDate, isNull);
      },
    );

    testWidgets(
      'bounds Peak Day DatePicker to cycle endDate for closed cycles and caps open cycles to today',
      (WidgetTester tester) async {
        final today = DateTime(2026, 2, 18);

        // 1. Open cycle (cycle2): lastDate capped at today, initialDate defaults to today
        await tester.pumpWidget(
          buildTestWidget(
            cycle: cycle2,
            cycles: cycles,
            targetDate: null,
            todayOverride: today,
            openAsBottomSheet: true,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Open Options Dialog'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Set Manual Peak Day'));
        await tester.pumpAndSettle();

        final openPicker = tester.widget<DatePickerDialog>(
          find.byType(DatePickerDialog),
        );
        expect(openPicker.firstDate, DateTime(2026, 2, 1));
        expect(openPicker.lastDate, today);
        expect(openPicker.initialDate, today);

        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        // 2. Closed cycle (cycle1): bounded strictly to [Jan 1, Jan 31]
        await tester.pumpWidget(
          buildTestWidget(
            cycle: cycle1,
            cycles: cycles,
            targetDate: null,
            todayOverride: today,
            openAsBottomSheet: true,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Open Options Dialog'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Set Manual Peak Day'));
        await tester.pumpAndSettle();

        final closedPicker = tester.widget<DatePickerDialog>(
          find.byType(DatePickerDialog),
        );
        expect(closedPicker.firstDate, DateTime(2026, 1, 1));
        expect(closedPicker.lastDate, DateTime(2026, 1, 31));
        expect(closedPicker.initialDate, DateTime(2026, 1, 31));

        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'shows error SnackBar cleanly when updateManualPeakDate throws ArgumentError due to concurrent boundary change',
      (WidgetTester tester) async {
        await Services.db.createChart();
        final start = DateTime(2026, 5, 1);
        await Services.db.startNewCycle(start, const ['6C']);
        final staleCycles = await Services.db.streamCycles().first;
        final staleCycle = staleCycles.first;

        // Open dialog with stale active cycle snapshot, targeting May 25
        await tester.pumpWidget(
          buildTestWidget(
            cycle: staleCycle,
            cycles: staleCycles,
            targetDate: DateTime(2026, 5, 25),
            todayOverride: DateTime(2026, 5, 28),
            openAsBottomSheet: true,
          ),
        );
        await tester.pumpAndSettle();

        // Concurrently split the cycle on May 15 so staleCycle now ends May 14
        await Services.db.startNewCycle(DateTime(2026, 5, 15), const ['6C']);

        await tester.tap(find.text('Open Options Dialog'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Set Manual Peak Day'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();

        expect(
          find.text("Selected Peak Day is outside this cycle's date range."),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'tapping Adjust Cycle Start Date opens DatePicker and updates date on confirmation',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          buildTestWidget(
            cycle: cycle2,
            cycles: cycles,
            targetDate: null,
            openAsBottomSheet: true,
          ),
        );
        await tester.pumpAndSettle();

        // Tap button to open bottom sheet dialog
        await tester.tap(find.text('Open Options Dialog'));
        await tester.pumpAndSettle();

        // Tap "Adjust Cycle Start Date"
        await tester.tap(find.text('Adjust Cycle Start Date'));
        await tester.pumpAndSettle();

        // Verify DatePicker dialog is shown
        expect(find.byType(DatePickerDialog), findsOneWidget);

        // Tap "OK" button in DatePicker
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();

        // Verify bottom sheet & DatePicker closed, SnackBar shown
        expect(find.text('Cycle Options'), findsNothing);
        expect(
          find.textContaining('Cycle start date updated to'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'tapping Delete Cycle Boundary shows confirmation dialog and cancels when Cancel is pressed',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          buildTestWidget(
            cycle: cycle2,
            cycles: cycles,
            targetDate: null,
            openAsBottomSheet: true,
          ),
        );
        await tester.pumpAndSettle();

        // Tap button to open bottom sheet dialog
        await tester.tap(find.text('Open Options Dialog'));
        await tester.pumpAndSettle();

        // Tap "Delete Cycle Boundary"
        await tester.tap(find.text('Delete Cycle Boundary'));
        await tester.pumpAndSettle();

        // Verify AlertDialog for boundary deletion is displayed
        expect(find.text('Delete Cycle Boundary?'), findsOneWidget);
        expect(
          find.text(
            'This will merge the cycle starting on February 01, 2026 into the previous cycle. All observations will be preserved.',
          ),
          findsOneWidget,
        );

        // Tap "Cancel" button in AlertDialog
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        // Verify AlertDialog is dismissed and merge SnackBar is NOT shown
        expect(find.text('Delete Cycle Boundary?'), findsNothing);
        expect(find.text('Cycle merged into previous cycle'), findsNothing);
      },
    );

    testWidgets(
      'tapping Delete Cycle Boundary shows confirmation dialog and merges cycle when Delete Boundary is pressed',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          buildTestWidget(
            cycle: cycle2,
            cycles: cycles,
            targetDate: null,
            openAsBottomSheet: true,
          ),
        );
        await tester.pumpAndSettle();

        // Tap button to open bottom sheet dialog
        await tester.tap(find.text('Open Options Dialog'));
        await tester.pumpAndSettle();

        // Tap "Delete Cycle Boundary"
        await tester.tap(find.text('Delete Cycle Boundary'));
        await tester.pumpAndSettle();

        // Verify AlertDialog for boundary deletion is displayed
        expect(find.text('Delete Cycle Boundary?'), findsOneWidget);

        // Tap "Delete Boundary" button in AlertDialog
        await tester.tap(find.widgetWithText(FilledButton, 'Delete Boundary'));
        await tester.pumpAndSettle();

        // Verify AlertDialog dismissed and SnackBar shown
        expect(find.text('Delete Cycle Boundary?'), findsNothing);
        expect(find.text('Cycle merged into previous cycle'), findsOneWidget);
      },
    );
  });
}
