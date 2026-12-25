import 'package:async/async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:petal_count/logic/logic.dart';

void main() {
  late InMemoryDatabaseService db;

  setUp(() {
    db = InMemoryDatabaseService();
  });

  test('InMemoryDatabaseService initial state has a currentChartId', () {
    expect(db.currentChartId, 'mock_shared_chart');
    expect(db.currentUser, isNotNull);
  });

  test('unlinkChart sets currentChartId to null and clears cache', () async {
    expect(db.currentChartId, 'mock_shared_chart');

    await db.unlinkChart();

    expect(db.currentChartId, isNull);
  });

  test('unlinkChart triggers authStateChanges stream broadcast', () async {
    final authQueue = StreamQueue(db.authStateChanges.asBroadcastStream());
    expect(await authQueue.next, isNotNull);
    await pumpEventQueue();

    // Perform unlink which triggers auth controller event
    await db.unlinkChart();

    expect(await authQueue.next, isNotNull);
    expect(db.currentChartId, isNull);

    await authQueue.cancel();
  });

  test(
    'authStateChanges immediately provides currentUser with synchronized currentChartId',
    () async {
      final firstUser = await db.authStateChanges.first;
      expect(firstUser, isNotNull);
      expect(db.currentChartId, 'mock_shared_chart');
    },
  );

  test('streamAvailableCharts streams all charts linked to user', () async {
    final chartsList = await db.streamAvailableCharts().first;
    expect(chartsList.length, 1);
    expect(chartsList.first['id'], 'mock_shared_chart');
  });

  test('setActiveChart updates currentChartId', () async {
    await db.setActiveChart('another_mock_chart');
    expect(db.currentChartId, 'another_mock_chart');
  });

  test(
    'createChart creates a new chart, sets it active, and streams it',
    () async {
      final initialCharts = await db.streamAvailableCharts().first;
      expect(initialCharts.length, 1);

      await db.createChart();

      final updatedCharts = await db.streamAvailableCharts().first;
      expect(updatedCharts.length, 2);
      expect(db.currentChartId, startsWith('chart_'));
    },
  );

  test(
    'deleteChart permanently deletes a chart and clears user link',
    () async {
      final initialCharts = await db.streamAvailableCharts().first;
      expect(initialCharts.length, 1);
      final activeId = db.currentChartId;
      expect(activeId, isNotNull);

      await db.deleteChart(activeId!);

      final updatedCharts = await db.streamAvailableCharts().first;
      expect(updatedCharts, isEmpty);
      expect(db.currentChartId, isNull);
    },
  );

  test(
    'leaveChart removes user access to the chart and unlinks active profile',
    () async {
      final initialCharts = await db.streamAvailableCharts().first;
      expect(initialCharts.length, 1);
      final activeId = db.currentChartId;
      expect(activeId, isNotNull);

      // Add a collaborator so leaving is allowed
      await db.invitePartner('partner@example.com');

      await db.leaveChart(activeId!);

      final updatedCharts = await db.streamAvailableCharts().first;
      expect(updatedCharts, isEmpty);
      expect(db.currentChartId, isNull);
    },
  );

  test(
    'leaveChart throws Exception when user is the sole collaborator',
    () async {
      // Create a new chart which starts with only 1 user (the current user)
      await db.createChart();
      final activeId = db.currentChartId;
      expect(activeId, isNotNull);

      expect(
        db.leaveChart(activeId!),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('Cannot leave a chart when you are the sole collaborator'),
          ),
        ),
      );
    },
  );

  test(
    'createChart does not store null in emails when user has no email',
    () async {
      db.setMockCurrentUser(MockUser(uid: 'anon_uid', email: null));
      await db.createChart();

      final activeId = db.currentChartId;
      expect(activeId, isNotNull);

      final charts = await db.streamAvailableCharts().first;
      final chart = charts.firstWhere((c) => c['id'] == activeId);
      expect(chart['emails'], isEmpty);
    },
  );

  test(
    'leaveChart does not throw TypeError when emails contains null',
    () async {
      final activeId = db.currentChartId!;
      db.setMockChartCollaborators(
        activeId,
        ['husband_uid', 'partner_uid'],
        emails: ['husband@example.com', null, '', 'partner@example.com'],
      );

      await db.leaveChart(activeId);

      final updatedCharts = await db.streamAvailableCharts().first;
      expect(updatedCharts, isEmpty);
      expect(db.currentChartId, isNull);
    },
  );

  group('Automatic Cycle Detection', () {
    test(
      'auto-creates initial cycle when saving observation on an empty chart',
      () async {
        await db.createChart();

        final obsDate = DateTime(2026, 7, 1);
        await db.saveObservation(
          date: obsDate,
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: [],
          consistencies: [],
          bleeding: Bleeding.none,
          bleedingColor: '',
          painLevel: 0,
          painTypes: [],
          comment: 'Initial entry',
        );

        final cycles = await db.streamCycles().first;
        expect(cycles.length, 1);
        expect(cycles.first.startDate, obsDate);
        expect(cycles.first.dailyEntries.containsKey('2026-07-01'), true);
      },
    );

    test(
      'auto-detects a NEW cycle when menses is reported >= 10 days after cycle start',
      () async {
        await db.createChart();

        // Start cycle on June 1
        final june1 = DateTime(2026, 6, 1);
        await db.saveObservation(
          date: june1,
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: [],
          consistencies: [],
          bleeding: Bleeding.heavy,
          bleedingColor: 'R',
          painLevel: 0,
          painTypes: [],
          comment: 'Day 1 of June cycle',
        );

        var cycles = await db.streamCycles().first;
        expect(cycles.length, 1);
        expect(cycles.first.startDate, june1);

        // Log menses 27 days later on June 28
        final june28 = DateTime(2026, 6, 28);
        await db.saveObservation(
          date: june28,
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: [],
          consistencies: [],
          bleeding: Bleeding.heavy,
          bleedingColor: 'R',
          painLevel: 0,
          painTypes: [],
          comment: 'Period starts for next cycle',
        );

        cycles = await db.streamCycles().first;
        expect(cycles.length, 2);
        // Cycles sorted descending: newest first
        expect(cycles[0].startDate, june28);
        expect(cycles[1].startDate, june1);
        expect(cycles[0].dailyEntries.containsKey('2026-06-28'), true);
      },
    );

    test(
      'does NOT split cycle when menses is reported < 10 days from cycle start (e.g. Day 2 of period)',
      () async {
        await db.createChart();

        final june1 = DateTime(2026, 6, 1);
        await db.saveObservation(
          date: june1,
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: [],
          consistencies: [],
          bleeding: Bleeding.heavy,
          bleedingColor: 'R',
          painLevel: 0,
          painTypes: [],
          comment: 'Day 1',
        );

        final june2 = DateTime(2026, 6, 2);
        await db.saveObservation(
          date: june2,
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: [],
          consistencies: [],
          bleeding: Bleeding.moderate,
          bleedingColor: 'R',
          painLevel: 0,
          painTypes: [],
          comment: 'Day 2',
        );

        final cycles = await db.streamCycles().first;
        expect(cycles.length, 1);
        expect(cycles.first.startDate, june1);
        expect(cycles.first.dailyEntries.length, 2);
      },
    );

    test('routes non-menses observations to existing matching cycle', () async {
      await db.createChart();

      final june1 = DateTime(2026, 6, 1);
      await db.saveObservation(
        date: june1,
        sensation: Sensation.dry,
        stretch: Stretch.none,
        colors: [],
        consistencies: [],
        bleeding: Bleeding.heavy,
        bleedingColor: 'R',
        painLevel: 0,
        painTypes: [],
        comment: 'Day 1',
      );

      // Log stretchy mucus mid-cycle on June 14
      final june14 = DateTime(2026, 6, 14);
      await db.saveObservation(
        date: june14,
        sensation: Sensation.wet,
        stretch: Stretch.stretchy,
        colors: [MucusColor.clear],
        consistencies: [Consistency.lubricative],
        bleeding: Bleeding.none,
        bleedingColor: '',
        painLevel: 0,
        painTypes: [],
        comment: 'Peak mucus',
      );

      final cycles = await db.streamCycles().first;
      expect(cycles.length, 1);
      expect(cycles.first.dailyEntries.containsKey('2026-06-14'), true);
      expect(
        cycles.first.dailyEntries['2026-06-14']?.resolvedVdrsCode,
        contains('10'),
      );
    });

    test(
      'deleteObservation removes observation and recalculates cycle',
      () async {
        await db.createChart();

        final obsDate = DateTime(2026, 7, 10);
        await db.saveObservation(
          date: obsDate,
          sensation: Sensation.wet,
          stretch: Stretch.stretchy,
          colors: [MucusColor.clear],
          consistencies: [Consistency.lubricative],
          bleeding: Bleeding.none,
          bleedingColor: '',
          painLevel: 0,
          painTypes: [],
          comment: 'Peak entry',
        );

        var cycles = await db.streamCycles().first;
        expect(cycles.first.dailyEntries.containsKey('2026-07-10'), true);
        final obsId =
            cycles.first.dailyEntries['2026-07-10']!.observations.first.id;

        await db.deleteObservation(
          cycleId: cycles.first.id,
          date: obsDate,
          observationId: obsId,
        );

        cycles = await db.streamCycles().first;
        expect(cycles.first.dailyEntries.containsKey('2026-07-10'), false);
      },
    );

    test('deleteCycle deletes specific cycle from chart', () async {
      await db.createChart();

      final start1 = DateTime(2026, 1, 1);
      await db.startNewCycle(start1, ['6C']);

      final start2 = DateTime(2026, 2, 1);
      await db.startNewCycle(start2, ['6C']);

      var cycles = await db.streamCycles().first;
      expect(cycles.length, 2);

      await db.deleteCycle(cycles.first.id);

      cycles = await db.streamCycles().first;
      expect(cycles.length, 1);
      expect(cycles.first.startDate, start1);
    });

    test('mergeCycleWithPrevious merges entries into previous cycle', () async {
      await db.createChart();

      final start1 = DateTime(2026, 1, 1);
      await db.startNewCycle(start1, ['6C']);
      await db.saveObservation(
        date: start1,
        sensation: Sensation.dry,
        stretch: Stretch.none,
        colors: [],
        consistencies: [],
        bleeding: Bleeding.heavy,
        bleedingColor: 'R',
        painLevel: 0,
        painTypes: [],
        comment: 'Cycle 1 Entry',
      );

      final start2 = DateTime(2026, 2, 1);
      await db.startNewCycle(start2, ['6C']);
      await db.saveObservation(
        date: start2,
        sensation: Sensation.wet,
        stretch: Stretch.stretchy,
        colors: [MucusColor.clear],
        consistencies: [Consistency.lubricative],
        bleeding: Bleeding.none,
        bleedingColor: '',
        painLevel: 0,
        painTypes: [],
        comment: 'Cycle 2 Entry',
      );

      var cycles = await db.streamCycles().first;
      expect(cycles.length, 2);

      await db.mergeCycleWithPrevious(start2.dateKey);

      cycles = await db.streamCycles().first;
      expect(cycles.length, 1);
      expect(cycles.first.startDate, start1);
      expect(cycles.first.dailyEntries.containsKey('2026-01-01'), isTrue);
      expect(cycles.first.dailyEntries.containsKey('2026-02-01'), isTrue);
    });

    test(
      'updateManualPeakDate overrides and clears Peak Day and recalculates entries',
      () async {
        await db.createChart();

        final start = DateTime(2026, 6, 1);
        final d10 = DateTime(2026, 6, 10);
        final d11 = DateTime(2026, 6, 11);
        final d12 = DateTime(2026, 6, 12);
        await db.startNewCycle(start, ['6C']);

        await db.saveObservation(
          date: d10,
          sensation: Sensation.wet,
          stretch: Stretch.stretchy,
          colors: [MucusColor.clear],
          consistencies: [Consistency.lubricative],
          bleeding: Bleeding.none,
          bleedingColor: '',
          painLevel: 0,
          painTypes: [],
          comment: 'Peak mucus',
        );
        await db.saveObservation(
          date: d11,
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: [],
          consistencies: [],
          bleeding: Bleeding.none,
          bleedingColor: '',
          painLevel: 0,
          painTypes: [],
          comment: 'Dry 1',
        );
        await db.saveObservation(
          date: d12,
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: [],
          consistencies: [],
          bleeding: Bleeding.none,
          bleedingColor: '',
          painLevel: 0,
          painTypes: [],
          comment: 'Dry 2',
        );

        await db.updateManualPeakDate(start.dateKey, d11);
        var cycles = await db.streamCycles().first;
        expect(cycles.first.manualPeakDate, d11);
        expect(cycles.first.dailyEntries['2026-06-10']?.peakDayLabel, isNull);
        expect(cycles.first.dailyEntries['2026-06-11']?.peakDayLabel, 'P');
        expect(cycles.first.dailyEntries['2026-06-12']?.peakDayLabel, '1');

        await db.updateManualPeakDate(start.dateKey, null);
        cycles = await db.streamCycles().first;
        expect(cycles.first.manualPeakDate, isNull);
        expect(cycles.first.dailyEntries['2026-06-10']?.peakDayLabel, 'P');
        expect(cycles.first.dailyEntries['2026-06-11']?.peakDayLabel, '1');
      },
    );

    test(
      'saveObservation before all existing cycles creates a new cycle starting on observation date (fixes #245)',
      () async {
        await db.createChart();

        // Create an existing cycle starting on Sep 1
        final sep1 = DateTime(2026, 9, 1);
        await db.startNewCycle(sep1, ['6C']);

        // Save an observation for Aug 25 (before the cycle start)
        final aug25 = DateTime(2026, 8, 25);
        await db.saveObservation(
          date: aug25,
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: [],
          consistencies: [],
          bleeding: Bleeding.none,
          bleedingColor: '',
          painLevel: 0,
          painTypes: [],
          comment: 'Backfilled observation before first cycle',
        );

        final cycles = await db.streamCycles().first;
        expect(cycles.length, 2);
        // Newest first — the new pre-cycle should start on Aug 25
        final preCycle = cycles.firstWhere(
          (c) => c.startDate == aug25,
          orElse: () =>
              throw TestFailure('Expected a cycle with startDate 2026-08-25'),
        );
        expect(preCycle.dailyEntries.containsKey('2026-08-25'), isTrue);
        // Verify positive day index
        expect(preCycle.dayNumberFor(aug25), equals(1));
      },
    );

    test(
      'pre-cycle observation inherits BIP codes from earliest existing cycle',
      () async {
        await db.createChart();

        final sep1 = DateTime(2026, 9, 1);
        await db.startNewCycle(sep1, ['6C', '8Y']);

        final aug20 = DateTime(2026, 8, 20);
        await db.saveObservation(
          date: aug20,
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: [],
          consistencies: [],
          bleeding: Bleeding.none,
          bleedingColor: '',
          painLevel: 0,
          painTypes: [],
          comment: 'Pre-cycle observation',
        );

        final cycles = await db.streamCycles().first;
        final preCycle = cycles.firstWhere((c) => c.startDate == aug20);
        expect(preCycle.bipCodes, equals(['6C', '8Y']));
      },
    );

    test(
      'pre-cycle observation falls back to default 6C when earliest existing cycle has empty BIP codes',
      () async {
        await db.createChart();

        final sep1 = DateTime(2026, 9, 1);
        await db.startNewCycle(sep1, []);

        final aug20 = DateTime(2026, 8, 20);
        await db.saveObservation(
          date: aug20,
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: [],
          consistencies: [],
          bleeding: Bleeding.none,
          bleedingColor: '',
          painLevel: 0,
          painTypes: [],
          comment: 'Pre-cycle observation with empty bipCodes',
        );

        final cycles = await db.streamCycles().first;
        final preCycle = cycles.firstWhere((c) => c.startDate == aug20);
        expect(preCycle.bipCodes, equals(['6C']));
      },
    );

    test(
      'pre-cycle heavy bleeding observation creates cycle with positive day index',
      () async {
        await db.createChart();

        final sep1 = DateTime(2026, 9, 1);
        await db.startNewCycle(sep1, ['6C']);

        // Save heavy bleeding before first cycle (e.g., backfilling period)
        final aug28 = DateTime(2026, 8, 28);
        await db.saveObservation(
          date: aug28,
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: [],
          consistencies: [],
          bleeding: Bleeding.heavy,
          bleedingColor: 'R',
          painLevel: 0,
          painTypes: [],
          comment: 'Backfilled period bleeding',
        );

        final cycles = await db.streamCycles().first;
        // A new cycle should be created starting on aug28
        final preCycle = cycles.firstWhere(
          (c) => c.startDate == aug28,
          orElse: () =>
              throw TestFailure('Expected a cycle with startDate 2026-08-28'),
        );
        expect(preCycle.dailyEntries.containsKey('2026-08-28'), isTrue);
        expect(preCycle.dayNumberFor(aug28), equals(1));
      },
    );

    test(
      'multiple pre-cycle observations end up in the same newly created cycle',
      () async {
        await db.createChart();

        final oct1 = DateTime(2026, 10, 1);
        await db.startNewCycle(oct1, ['6C']);

        // Save two observations before the Oct 1 cycle
        final sep27 = DateTime(2026, 9, 27);
        final sep28 = DateTime(2026, 9, 28);

        await db.saveObservation(
          date: sep27,
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: [],
          consistencies: [],
          bleeding: Bleeding.none,
          bleedingColor: '',
          painLevel: 0,
          painTypes: [],
          comment: 'First pre-cycle obs',
        );

        await db.saveObservation(
          date: sep28,
          sensation: Sensation.damp,
          stretch: Stretch.none,
          colors: [],
          consistencies: [],
          bleeding: Bleeding.none,
          bleedingColor: '',
          painLevel: 0,
          painTypes: [],
          comment: 'Second pre-cycle obs',
        );

        final cycles = await db.streamCycles().first;
        // The first pre-cycle observation created a cycle starting Sep 27.
        // The second observation (Sep 28) should land in that same cycle
        // since Sep 27 <= Sep 28.
        final preCycle = cycles.firstWhere(
          (c) => c.startDate == sep27,
          orElse: () =>
              throw TestFailure('Expected a cycle with startDate 2026-09-27'),
        );
        expect(preCycle.dailyEntries.containsKey('2026-09-27'), isTrue);
        expect(preCycle.dailyEntries.containsKey('2026-09-28'), isTrue);
        expect(preCycle.dayNumberFor(sep28), equals(2));
      },
    );
  });

  group('Observation Persistence & Sorting', () {
    test(
      'saveObservation preserves user-selected date and time in Observation.timestamp',
      () async {
        await db.createChart();

        final explicitDate = DateTime(2026, 7, 1, 8, 30);
        await db.saveObservation(
          date: explicitDate,
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: [],
          consistencies: [],
          bleeding: Bleeding.none,
          bleedingColor: '',
          painLevel: 0,
          painTypes: [],
          comment: 'Morning observation',
        );

        final cycles = await db.streamCycles().first;
        final entry = cycles.first.dailyEntries['2026-07-01'];
        expect(entry, isNotNull);
        expect(entry!.observations.length, 1);
        expect(entry.observations.first.timestamp, equals(explicitDate));
      },
    );

    test(
      'saveObservation sorts multiple observations on the same day chronologically',
      () async {
        await db.createChart();

        final morningObs = DateTime(2026, 7, 1, 8, 30);
        final afternoonObs = DateTime(2026, 7, 1, 14, 0);

        // Save afternoon observation first
        await db.saveObservation(
          date: afternoonObs,
          sensation: Sensation.damp,
          stretch: Stretch.none,
          colors: [],
          consistencies: [],
          bleeding: Bleeding.none,
          bleedingColor: '',
          painLevel: 0,
          painTypes: [],
          comment: 'Afternoon observation',
        );

        // Then backfill morning observation
        await db.saveObservation(
          date: morningObs,
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: [],
          consistencies: [],
          bleeding: Bleeding.none,
          bleedingColor: '',
          painLevel: 0,
          painTypes: [],
          comment: 'Morning observation',
        );

        final cycles = await db.streamCycles().first;
        final entry = cycles.first.dailyEntries['2026-07-01'];
        expect(entry, isNotNull);
        expect(entry!.observations.length, 2);
        expect(entry.observations[0].timestamp, equals(morningObs));
        expect(entry.observations[1].timestamp, equals(afternoonObs));
      },
    );
  });

  group('Supplement Database Operations', () {
    test('streamSupplements yields empty list for initial chart', () async {
      final supps = await db.streamSupplements().first;
      expect(supps, isEmpty);
    });

    test('saveSupplement adds new supplement and updates stream', () async {
      const newSupp = SupplementItem(
        id: 'supp_custom_1',
        name: 'Iron Glycinate',
        quantity: '25 mg',
        morningDose: 1,
      );

      await db.saveSupplement(newSupp);

      final supps = await db.streamSupplements().first;
      expect(supps.length, 1);
      expect(supps.any((s) => s.id == 'supp_custom_1'), isTrue);
    });

    test(
      'deleteSupplement removes supplement and does not re-seed when empty',
      () async {
        const supp1 = SupplementItem(
          id: 'supp_1',
          name: 'Prenatal',
          quantity: '1 tablet',
          morningDose: 1,
        );
        const supp2 = SupplementItem(
          id: 'supp_2',
          name: 'CoQ10',
          quantity: '200 mg',
          morningDose: 1,
        );
        await db.saveSupplement(supp1);
        await db.saveSupplement(supp2);

        var supps = await db.streamSupplements().first;
        expect(supps.length, 2);

        // Delete one supplement
        await db.deleteSupplement('supp_1');
        supps = await db.streamSupplements().first;
        expect(supps.length, 1);
        expect(supps.any((s) => s.id == 'supp_1'), isFalse);

        // Delete remaining supplement to verify empty list stays empty
        await db.deleteSupplement('supp_2');
        supps = await db.streamSupplements().first;
        expect(supps, isEmpty);
      },
    );

    test(
      'logSupplementDose records and toggles dose adherence per date and time of day',
      () async {
        final date = DateTime(2026, 8, 27);
        final dateKey = date.dateKey;

        var logs = await db.streamDailySupplementLogs().first;
        expect(logs[dateKey], isNull);

        // Log morning dose taken
        await db.logSupplementDose(
          date: date,
          supplementId: 'prenatal',
          timeOfDay: SupplementTimeOfDay.morning,
          taken: true,
        );

        logs = await db.streamDailySupplementLogs().first;
        expect(logs[dateKey], isNotNull);
        expect(
          logs[dateKey]!.isTaken('prenatal', SupplementTimeOfDay.morning),
          isTrue,
        );
        expect(
          logs[dateKey]!.isTaken('prenatal', SupplementTimeOfDay.evening),
          isFalse,
        );

        // Log morning dose untaken (toggle off)
        await db.logSupplementDose(
          date: date,
          supplementId: 'prenatal',
          timeOfDay: SupplementTimeOfDay.morning,
          taken: false,
        );

        logs = await db.streamDailySupplementLogs().first;
        expect(
          logs[dateKey]!.isTaken('prenatal', SupplementTimeOfDay.morning),
          isFalse,
        );
      },
    );

    test(
      'streamSupplements and streamDailySupplementLogs update dynamically when active chart changes or unlinks',
      () async {
        const initialSupp = SupplementItem(
          id: 'supp_init',
          name: 'Prenatal',
          quantity: '1 tablet',
          morningDose: 1,
        );
        await db.saveSupplement(initialSupp);

        final suppQueue = StreamQueue(
          db.streamSupplements().asBroadcastStream(),
        );
        final logQueue = StreamQueue(
          db.streamDailySupplementLogs().asBroadcastStream(),
        );

        expect(await suppQueue.next, hasLength(1));
        expect(await logQueue.next, isEmpty);
        await pumpEventQueue();

        // Unlink chart
        await db.unlinkChart();
        expect(await suppQueue.next, isEmpty);
        expect(await logQueue.next, isEmpty);

        // Create new chart (starts with no preset supplements)
        await db.createChart();
        expect(await suppQueue.next, isEmpty);
        expect(await logQueue.next, isEmpty);

        // Log dose on new chart
        final testDate = DateTime(2026, 8, 30);
        await db.logSupplementDose(
          date: testDate,
          supplementId: 'prenatal',
          timeOfDay: SupplementTimeOfDay.morning,
          taken: true,
        );
        final latestLogs = await logQueue.next;
        expect(latestLogs[testDate.dateKey], isNotNull);

        await suppQueue.cancel();
        await logQueue.cancel();
      },
    );

    test(
      'deleteChart cascades and removes supplements and supplement logs',
      () async {
        final activeId = db.currentChartId!;

        // Add custom supplement and log dose
        const customSupp = SupplementItem(
          id: 'custom_iron',
          name: 'Iron Glycinate',
          quantity: '25 mg',
          morningDose: 1,
        );
        await db.saveSupplement(customSupp);

        final testDate = DateTime(2026, 9, 1);
        await db.logSupplementDose(
          date: testDate,
          supplementId: 'custom_iron',
          timeOfDay: SupplementTimeOfDay.morning,
          taken: true,
        );

        final suppQueue = StreamQueue(
          db.streamSupplements().asBroadcastStream(),
        );
        final logQueue = StreamQueue(
          db.streamDailySupplementLogs().asBroadcastStream(),
        );

        final currentSupps = await suppQueue.next;
        expect(currentSupps.any((s) => s.id == 'custom_iron'), isTrue);
        final currentLogs = await logQueue.next;
        expect(currentLogs[testDate.dateKey], isNotNull);

        // Delete chart
        await db.deleteChart(activeId);

        // Streams should emit empty states
        expect(await suppQueue.next, isEmpty);
        expect(await logQueue.next, isEmpty);

        // Accessing the deleted chart ID directly should yield empty state without orphaned entries
        await db.setActiveChart(activeId);
        expect(await db.streamSupplements().first, isEmpty);
        expect(await db.streamDailySupplementLogs().first, isEmpty);

        await suppQueue.cancel();
        await logQueue.cancel();
      },
    );

    test(
      'streamSupplements supports re-subscription and forwards errors correctly',
      () async {
        await db.saveSupplement(
          const SupplementItem(
            id: 'supp_1',
            name: 'Prenatal',
            quantity: '1 tablet',
            morningDose: 1,
          ),
        );
        final stream = db.streamSupplements();

        // 1. Initial subscription receives initial list of supplements
        final sub1 = stream.listen(null);
        await pumpEventQueue();
        await sub1.cancel();

        // 2. Re-subscription after cancellation
        final receivedLists = <List<SupplementItem>>[];
        Object? receivedError;
        final sub2 = stream.listen(
          (data) => receivedLists.add(data),
          onError: (Object err) {
            receivedError = err;
          },
        );
        await pumpEventQueue();

        // Should receive current items upon re-subscribing
        expect(receivedLists, hasLength(1));
        expect(receivedLists.first, hasLength(1));

        // 3. Error forwarding
        final testException = Exception('Test supplements error propagation');
        db.emitSupplementsError(testException);
        await pumpEventQueue();

        expect(receivedError, equals(testException));

        await sub2.cancel();
      },
    );

    test(
      'streamDailySupplementLogs supports re-subscription and forwards errors correctly',
      () async {
        final stream = db.streamDailySupplementLogs();

        // 1. Initial subscription receives initial logs map
        final sub1 = stream.listen(null);
        await pumpEventQueue();
        await sub1.cancel();

        // 2. Re-subscription after cancellation
        final receivedLogs = <Map<String, DailySupplementLog>>[];
        Object? receivedError;
        final sub2 = stream.listen(
          (data) => receivedLogs.add(data),
          onError: (Object err) {
            receivedError = err;
          },
        );
        await pumpEventQueue();

        // Should receive current logs upon re-subscribing
        expect(receivedLogs, hasLength(1));
        expect(receivedLogs.first, isEmpty);

        // 3. Error forwarding
        final testException = Exception('Test logs error propagation');
        db.emitDailySupplementLogsError(testException);
        await pumpEventQueue();

        expect(receivedError, equals(testException));

        await sub2.cancel();
      },
    );
  });

  group('DatabaseService Notification Preferences Cache', () {
    test(
      'latestNotificationPreferences returns current chart preferences synchronously',
      () async {
        final initialPrefs = db.latestNotificationPreferences;
        expect(initialPrefs, isNotNull);
        expect(initialPrefs!.fertilePatternAlerts, isTrue);
        expect(initialPrefs.partnerSupportReminders, isTrue);
        expect(initialPrefs.dailyLoggingReminder, isTrue);

        final byChartPrefs = db.getLatestNotificationPreferences(
          'mock_shared_chart',
        );
        expect(byChartPrefs, isNotNull);
        expect(byChartPrefs!.fertilePatternAlerts, isTrue);
      },
    );

    test(
      'updateNotificationPreferences synchronously updates cached preferences',
      () async {
        const chartId = 'mock_shared_chart';
        const updatedPrefs = NotificationPreferences(
          fertilePatternAlerts: false,
          partnerSupportReminders: false,
          dailyLoggingReminder: false,
          breastSelfExamReminder: false,
        );

        await db.updateNotificationPreferences(chartId, updatedPrefs);

        expect(db.getLatestNotificationPreferences(chartId), updatedPrefs);
        expect(db.latestNotificationPreferences, updatedPrefs);
      },
    );

    test(
      'updateChartReminderSettings synchronously updates cached preferences dailyLoggingReminder',
      () async {
        const chartId = 'mock_shared_chart';
        expect(
          db.getLatestNotificationPreferences(chartId)?.dailyLoggingReminder,
          isTrue,
        );

        await db.updateChartReminderSettings(chartId, false);

        expect(
          db.getLatestNotificationPreferences(chartId)?.dailyLoggingReminder,
          isFalse,
        );
        expect(db.latestNotificationPreferences?.dailyLoggingReminder, isFalse);
      },
    );

    test(
      'latestNotificationPreferences returns null after chart is deleted',
      () async {
        await db.deleteChart('mock_shared_chart');
        expect(db.currentChartId, isNull);
        expect(db.latestNotificationPreferences, isNull);
        expect(
          db.getLatestNotificationPreferences('mock_shared_chart'),
          isNull,
        );
      },
    );

    test(
      'latestNotificationPreferences returns null after leaving chart',
      () async {
        await db.invitePartner('partner@example.com');
        await db.leaveChart('mock_shared_chart');
        expect(db.currentChartId, isNull);
        expect(db.latestNotificationPreferences, isNull);
      },
    );

    test(
      'latestNotificationPreferences returns null when chart is unlinked',
      () async {
        await db.unlinkChart();
        expect(db.currentChartId, isNull);
        expect(db.latestNotificationPreferences, isNull);
      },
    );

    test(
      'getLatestNotificationPreferences returns null for non-existent chart',
      () {
        expect(
          db.getLatestNotificationPreferences('non_existent_chart_id'),
          isNull,
        );
      },
    );

    test(
      'setMockChartCollaborators updates chart userIds and emails and emits update',
      () async {
        db.setMockChartCollaborators(
          'mock_shared_chart',
          ['husband_uid'],
          emails: ['husband@example.com'],
        );

        final charts = await db.streamAvailableCharts().first;
        final chart = charts.firstWhere((c) => c['id'] == 'mock_shared_chart');
        expect(chart['userIds'], equals(['husband_uid']));
        expect(chart['emails'], equals(['husband@example.com']));
      },
    );

    test(
      'isolateSoleCollaboratorChart isolates mock_shared_chart to current user',
      () async {
        db.isolateSoleCollaboratorChart();

        final charts = await db.streamAvailableCharts().first;
        final chart = charts.firstWhere((c) => c['id'] == 'mock_shared_chart');
        expect(chart['userIds'], equals(['husband_uid']));
        expect(chart['emails'], equals(['husband@example.com']));
      },
    );
  });

  group('Invitation Operations', () {
    test(
      'declineInvitation gracefully completes without error when invitation is not found',
      () async {
        await expectLater(
          db.declineInvitation('non_existent_invite_id'),
          completes,
        );
      },
    );

    test(
      'declineInvitation successfully marks pending invitation as declined',
      () async {
        await db.invitePartner('husband@example.com');

        final pendingBefore = await db.getPendingInvitations();
        expect(pendingBefore.length, 1);
        expect(pendingBefore.first['invitationId'], 'husband@example.com');

        await db.declineInvitation('husband@example.com');

        final pendingAfter = await db.getPendingInvitations();
        expect(pendingAfter, isEmpty);
      },
    );
  });
}
