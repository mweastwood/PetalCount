import 'package:core/core.dart';
import 'package:test/test.dart';

void main() {
  group('CycleCoordinator Domain Tests', () {
    test('generateObservationIdentifier generates unique monotonic IDs', () {
      final firstId = CycleCoordinator.generateObservationIdentifier();
      final secondId = CycleCoordinator.generateObservationIdentifier();
      expect(firstId, isNot(equals(secondId)));
    });

    test(
      'applyObservationToCycle and removeObservationFromCycle update and recalculate entries',
      () {
        final start = DateTime(2026, 6, 1);
        final initialCycle = Cycle(
          id: '2026-06-01',
          startDate: start,
          bipCodes: const ['6C'],
        );

        final obs1 = Observation(
          id: 'obs_1',
          timestamp: DateTime(2026, 6, 10, 9, 0),
          sensation: Sensation.damp,
          stretch: Stretch.stretchy,
          colors: const [MucusColor.clear],
          consistencies: const [],
          bleeding: Bleeding.none,
          userId: 'user_1',
        );

        final saveResult1 = CycleCoordinator.applyObservationToCycle(
          targetCycle: initialCycle,
          observation: obs1,
        );
        expect(saveResult1.resolvedDailyEntry.resolvedVdrsCode, '10K x1');
        expect(
          saveResult1.updatedCycle.dailyEntries.containsKey('2026-06-10'),
          isTrue,
        );

        // Remove observation -> entry removed when no observations remain on that date
        final afterRemoval = CycleCoordinator.removeObservationFromCycle(
          targetCycle: saveResult1.updatedCycle,
          date: DateTime(2026, 6, 10),
          observationIdentifier: 'obs_1',
        );
        expect(afterRemoval, isNotNull);
        expect(afterRemoval!.dailyEntries.containsKey('2026-06-10'), isFalse);
      },
    );

    test(
      'planStartNewCycle, planUpdateCycleStartDate, planMergeCycleWithPrevious, and planDeleteCycle',
      () {
        final start1 = DateTime(2026, 6, 1);
        final cycle1 = Cycle(id: '2026-06-01', startDate: start1);
        final obsJune1 = Observation(
          id: 'o1',
          timestamp: start1,
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: const [],
          consistencies: const [],
          bleeding: Bleeding.heavy,
          userId: 'u1',
        );
        final obsJune20 = Observation(
          id: 'o2',
          timestamp: DateTime(2026, 6, 20),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: const [],
          consistencies: const [],
          bleeding: Bleeding.none,
          userId: 'u1',
        );

        var currentCycle = CycleCoordinator.applyObservationToCycle(
          targetCycle: cycle1,
          observation: obsJune1,
        ).updatedCycle;
        currentCycle = CycleCoordinator.applyObservationToCycle(
          targetCycle: currentCycle,
          observation: obsJune20,
        ).updatedCycle;

        // 1. Start new cycle on June 15
        final startPlan = CycleCoordinator.planStartNewCycle(
          existingCycles: [currentCycle],
          startDate: DateTime(2026, 6, 15),
          basicInfertilePatternCodes: const ['6C'],
        );
        expect(startPlan.cyclesToUpsert.length, 2);
        expect(
          startPlan.cyclesToUpsert[0].dailyEntries.containsKey('2026-06-01'),
          isTrue,
        );
        expect(
          startPlan.cyclesToUpsert[1].dailyEntries.containsKey('2026-06-20'),
          isTrue,
        );

        // 2. Update second cycle start date from June 15 to June 18
        final updatePlan = CycleCoordinator.planUpdateCycleStartDate(
          existingCycles: startPlan.cyclesToUpsert,
          cycleIdentifier: '2026-06-15',
          newStartDate: DateTime(2026, 6, 18),
        );
        expect(updatePlan.cycleIdentifiersToDelete, ['2026-06-15']);
        expect(updatePlan.cyclesToUpsert.last.id, '2026-06-18');

        // 3. Merge second cycle back into previous
        final mergePlan = CycleCoordinator.planMergeCycleWithPrevious(
          existingCycles: updatePlan.cyclesToUpsert,
          cycleIdentifier: '2026-06-18',
        );
        expect(mergePlan.cycleIdentifiersToDelete, ['2026-06-18']);
        expect(mergePlan.cyclesToUpsert.length, 1);
        expect(
          mergePlan.cyclesToUpsert.first.dailyEntries.containsKey('2026-06-20'),
          isTrue,
        );

        // 4. Delete cycle
        final deletePlan = CycleCoordinator.planDeleteCycle(
          existingCycles: mergePlan.cyclesToUpsert,
          cycleIdentifier: '2026-06-01',
        );
        expect(deletePlan.cycleIdentifiersToDelete, ['2026-06-01']);
        expect(deletePlan.cyclesToUpsert, isEmpty);
      },
    );

    test(
      'recalculateCycleWithManualPeakDate sets, clears, validates bounds, and survives observation/BIP updates',
      () {
        final cycle = Cycle(
          id: '2026-06-01',
          startDate: DateTime(2026, 6, 1),
          endDate: DateTime(2026, 6, 28),
          bipCodes: const ['6C'],
        );

        final peakObs = Observation(
          id: 'obs_peak',
          timestamp: DateTime(2026, 6, 12, 9, 0),
          sensation: Sensation.wet,
          stretch: Stretch.stretchy,
          colors: const [MucusColor.clear],
          consistencies: const [Consistency.lubricative],
          bleeding: Bleeding.none,
          userId: 'u1',
        );
        final dryDay13 = Observation(
          id: 'obs_d13',
          timestamp: DateTime(2026, 6, 13, 9, 0),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: const [],
          consistencies: const [],
          bleeding: Bleeding.none,
          userId: 'u1',
        );
        final dryDay14 = Observation(
          id: 'obs_d14',
          timestamp: DateTime(2026, 6, 14, 9, 0),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: const [],
          consistencies: const [],
          bleeding: Bleeding.none,
          userId: 'u1',
        );

        var current = CycleCoordinator.applyObservationToCycle(
          targetCycle: cycle,
          observation: peakObs,
        ).updatedCycle;
        current = CycleCoordinator.applyObservationToCycle(
          targetCycle: current,
          observation: dryDay13,
        ).updatedCycle;
        current = CycleCoordinator.applyObservationToCycle(
          targetCycle: current,
          observation: dryDay14,
        ).updatedCycle;

        expect(current.dailyEntries['2026-06-12']?.peakDayLabel, 'P');

        // Manually override Peak Day to June 13 (dry day -> greenBaby fertile stamp)
        final withManual = CycleCoordinator.recalculateCycleWithManualPeakDate(
          targetCycle: current,
          manualPeakDate: DateTime(2026, 6, 13, 18, 45),
        );
        expect(withManual.manualPeakDate, DateTime(2026, 6, 13));
        expect(withManual.dailyEntries['2026-06-12']?.peakDayLabel, isNull);
        expect(withManual.dailyEntries['2026-06-13']?.peakDayLabel, 'P');
        expect(
          withManual.dailyEntries['2026-06-13']?.stampType,
          StampType.greenBaby,
        );
        expect(withManual.dailyEntries['2026-06-14']?.peakDayLabel, '1');

        // Adding another observation preserves manualPeakDate
        final dryDay15 = Observation(
          id: 'obs_d15',
          timestamp: DateTime(2026, 6, 15, 9, 0),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: const [],
          consistencies: const [],
          bleeding: Bleeding.none,
          userId: 'u1',
        );
        final afterAdd = CycleCoordinator.applyObservationToCycle(
          targetCycle: withManual,
          observation: dryDay15,
        ).updatedCycle;
        expect(afterAdd.manualPeakDate, DateTime(2026, 6, 13));
        expect(afterAdd.dailyEntries['2026-06-13']?.peakDayLabel, 'P');
        expect(afterAdd.dailyEntries['2026-06-15']?.peakDayLabel, '2');

        // Updating BIP codes preserves manualPeakDate
        final afterBip =
            CycleCoordinator.recalculateCycleWithBasicInfertilePattern(
              targetCycle: afterAdd,
              basicInfertilePatternCodes: const ['8C'],
            );
        expect(afterBip.manualPeakDate, DateTime(2026, 6, 13));
        expect(afterBip.dailyEntries['2026-06-13']?.peakDayLabel, 'P');

        // Removing an observation preserves manualPeakDate
        final afterRemove = CycleCoordinator.removeObservationFromCycle(
          targetCycle: afterBip,
          date: DateTime(2026, 6, 15),
          observationIdentifier: 'obs_d15',
        )!;
        expect(afterRemove.manualPeakDate, DateTime(2026, 6, 13));
        expect(afterRemove.dailyEntries['2026-06-13']?.peakDayLabel, 'P');

        // Updating cycle start date preserves in-bounds manualPeakDate
        final startUpdatePlan = CycleCoordinator.planUpdateCycleStartDate(
          existingCycles: [afterRemove],
          cycleIdentifier: '2026-06-01',
          newStartDate: DateTime(2026, 6, 2),
        );
        expect(
          startUpdatePlan.cyclesToUpsert.single.manualPeakDate,
          DateTime(2026, 6, 13),
        );

        // Moving cycle start date past manualPeakDate clears manualPeakDate
        final startPastPeakPlan = CycleCoordinator.planUpdateCycleStartDate(
          existingCycles: [afterRemove],
          cycleIdentifier: '2026-06-01',
          newStartDate: DateTime(2026, 6, 14),
        );
        expect(startPastPeakPlan.cyclesToUpsert.single.manualPeakDate, isNull);

        // Clearing manualPeakDate reverts to automatic detection (June 12)
        final cleared = CycleCoordinator.recalculateCycleWithManualPeakDate(
          targetCycle: afterRemove,
          manualPeakDate: null,
        );
        expect(cleared.manualPeakDate, isNull);
        expect(cleared.dailyEntries['2026-06-12']?.peakDayLabel, 'P');
        expect(cleared.dailyEntries['2026-06-13']?.peakDayLabel, '1');

        // Out-of-bounds manualPeakDate throws ArgumentError
        expect(
          () => CycleCoordinator.recalculateCycleWithManualPeakDate(
            targetCycle: current,
            manualPeakDate: DateTime(2026, 5, 31),
          ),
          throwsArgumentError,
        );
        expect(
          () => CycleCoordinator.recalculateCycleWithManualPeakDate(
            targetCycle: current,
            manualPeakDate: DateTime(2026, 6, 29),
          ),
          throwsArgumentError,
        );
      },
    );

    test(
      'planMergeCycleWithPrevious preserves manualPeakDate from either cycle and prefers the later cycle when both are set',
      () {
        final c1NoPeak = Cycle(
          id: '2026-06-01',
          startDate: DateTime(2026, 6, 1),
          endDate: DateTime(2026, 6, 14),
        );
        final c2WithPeak = Cycle(
          id: '2026-06-15',
          startDate: DateTime(2026, 6, 15),
          manualPeakDate: DateTime(2026, 6, 22),
        );

        // Only targetCycle has manualPeakDate -> propagated to merged cycle
        final mergeTargetOnly = CycleCoordinator.planMergeCycleWithPrevious(
          existingCycles: [c1NoPeak, c2WithPeak],
          cycleIdentifier: '2026-06-15',
        );
        expect(
          mergeTargetOnly.cyclesToUpsert.single.manualPeakDate,
          DateTime(2026, 6, 22),
        );

        // Only previousCycle has manualPeakDate -> preserved on merged cycle
        final c1WithPeak = c1NoPeak.copyWith(
          manualPeakDate: DateTime(2026, 6, 10),
        );
        final c2NoPeak = c2WithPeak.copyWith(manualPeakDate: null);
        final mergePrevOnly = CycleCoordinator.planMergeCycleWithPrevious(
          existingCycles: [c1WithPeak, c2NoPeak],
          cycleIdentifier: '2026-06-15',
        );
        expect(
          mergePrevOnly.cyclesToUpsert.single.manualPeakDate,
          DateTime(2026, 6, 10),
        );

        // Both cycles have manualPeakDate -> later cycle's Peak wins
        final mergeBoth = CycleCoordinator.planMergeCycleWithPrevious(
          existingCycles: [c1WithPeak, c2WithPeak],
          cycleIdentifier: '2026-06-15',
        );
        expect(
          mergeBoth.cyclesToUpsert.single.manualPeakDate,
          DateTime(2026, 6, 22),
        );

        // Moving subsequent cycle's start date before previous cycle's manualPeakDate clears previous override
        final moveNextBeforePrevPeak =
            CycleCoordinator.planUpdateCycleStartDate(
              existingCycles: [c1WithPeak, c2NoPeak],
              cycleIdentifier: '2026-06-15',
              newStartDate: DateTime(2026, 6, 9),
            );
        expect(moveNextBeforePrevPeak.cyclesToUpsert[0].manualPeakDate, isNull);
      },
    );

    test(
      'supports opaque UUID cycle IDs and preserves dailyEntries on replacement and startDate collisions',
      () {
        final obsJuly1 = Observation(
          id: 'obs-jul-1',
          timestamp: DateTime(2026, 7, 1, 9, 0),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: const [],
          consistencies: const [],
          bleeding: Bleeding.heavy,
          userId: 'u1',
        );
        final obsJuly5 = Observation(
          id: 'obs-jul-5',
          timestamp: DateTime(2026, 7, 5, 18, 0),
          sensation: Sensation.wet,
          stretch: Stretch.stretchy,
          colors: const [MucusColor.clear],
          consistencies: const [Consistency.lubricative],
          bleeding: Bleeding.none,
          userId: 'u1',
        );
        final obsAug2 = Observation(
          id: 'obs-aug-2',
          timestamp: DateTime(2026, 8, 2, 10, 0),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: const [],
          consistencies: const [],
          bleeding: Bleeding.moderate,
          userId: 'u1',
        );

        final startPlan = CycleCoordinator.planStartNewCycle(
          existingCycles: const [],
          startDate: DateTime(2026, 7, 1),
          basicInfertilePatternCodes: const ['6C'],
          cycleIdBuilder: (_) => 'uuid-cycle-1',
        );
        expect(startPlan.cyclesToUpsert.single.id, 'uuid-cycle-1');
        expect(startPlan.cycleIdentifiersToDelete, isEmpty);

        // Populate observations and manualPeakDate on uuid-cycle-1
        var cycle1 = CycleCoordinator.applyObservationToCycle(
          targetCycle: startPlan.cyclesToUpsert.single,
          observation: obsJuly1,
        ).updatedCycle;
        cycle1 = CycleCoordinator.applyObservationToCycle(
          targetCycle: cycle1,
          observation: obsJuly5,
        ).updatedCycle;
        cycle1 = CycleCoordinator.recalculateCycleWithManualPeakDate(
          targetCycle: cycle1,
          manualPeakDate: DateTime(2026, 7, 5),
        );

        // Starting another cycle on the exact same startDate replaces old UUID
        // cleanly WITHOUT losing any dailyEntries or manualPeakDate
        final duplicateStartPlan = CycleCoordinator.planStartNewCycle(
          existingCycles: [cycle1],
          startDate: DateTime(2026, 7, 1),
          basicInfertilePatternCodes: const ['8C'],
          cycleIdBuilder: (_) => 'uuid-cycle-1-replacement',
        );
        final replaced = duplicateStartPlan.cyclesToUpsert.single;
        expect(replaced.id, 'uuid-cycle-1-replacement');
        expect(duplicateStartPlan.cycleIdentifiersToDelete, ['uuid-cycle-1']);
        expect(
          replaced.dailyEntries.keys,
          containsAll(['2026-07-01', '2026-07-05']),
        );
        expect(replaced.manualPeakDate, DateTime(2026, 7, 5));

        // Updating startDate with preserveCycleIdentifier keeps the same UUID
        final moveStartPlan = CycleCoordinator.planUpdateCycleStartDate(
          existingCycles: [replaced],
          cycleIdentifier: 'uuid-cycle-1-replacement',
          newStartDate: DateTime(2026, 7, 3),
          preserveCycleIdentifier: true,
        );
        expect(
          moveStartPlan.cyclesToUpsert.single.id,
          'uuid-cycle-1-replacement',
        );
        expect(
          moveStartPlan.cyclesToUpsert.single.startDate,
          DateTime(2026, 7, 3),
        );
        expect(moveStartPlan.cycleIdentifiersToDelete, isEmpty);
        expect(
          moveStartPlan.cyclesToUpsert.single.dailyEntries.keys,
          contains('2026-07-05'),
        );

        // Add a second UUID cycle with its own observation
        final withSecondPlan = CycleCoordinator.planStartNewCycle(
          existingCycles: moveStartPlan.cyclesToUpsert,
          startDate: DateTime(2026, 8, 1),
          basicInfertilePatternCodes: const ['6C'],
          cycleIdBuilder: (_) => 'uuid-cycle-2',
        );
        final cycle1AfterSecond = withSecondPlan.cyclesToUpsert.firstWhere(
          (c) => c.id == 'uuid-cycle-1-replacement',
        );
        final cycle2Populated = CycleCoordinator.applyObservationToCycle(
          targetCycle: withSecondPlan.cyclesToUpsert.firstWhere(
            (c) => c.id == 'uuid-cycle-2',
          ),
          observation: obsAug2,
        ).updatedCycle;

        // Moving cycle2's startDate onto cycle1's startDate (preserveCycleIdentifier: true)
        // deletes cycle1 AND merges cycle1's dailyEntries so zero observations are lost
        final collidePlan = CycleCoordinator.planUpdateCycleStartDate(
          existingCycles: [cycle1AfterSecond, cycle2Populated],
          cycleIdentifier: 'uuid-cycle-2',
          newStartDate: DateTime(2026, 7, 3),
          preserveCycleIdentifier: true,
        );
        expect(collidePlan.cyclesToUpsert.single.id, 'uuid-cycle-2');
        expect(collidePlan.cycleIdentifiersToDelete, [
          'uuid-cycle-1-replacement',
        ]);
        expect(
          collidePlan.cyclesToUpsert.single.dailyEntries.keys,
          containsAll(['2026-07-05', '2026-08-02']),
        );

        // Also verify legacy date-keyed collision (preserveCycleIdentifier: false) preserves collided observations
        final legacyC1 = Cycle(
          id: '2026-09-01',
          startDate: DateTime(2026, 9, 1),
          dailyEntries: {
            '2026-09-04': CreightonLogic.resolveDailyEntry(
              date: DateTime(2026, 9, 4),
              observations: [
                Observation(
                  id: 'legacy-obs-1',
                  timestamp: DateTime(2026, 9, 4, 8, 0),
                  sensation: Sensation.damp,
                  stretch: Stretch.none,
                  colors: const [],
                  consistencies: const [],
                  bleeding: Bleeding.none,
                  userId: 'u1',
                ),
              ],
            ),
          },
        );
        final legacyC2 = Cycle(
          id: '2026-09-20',
          startDate: DateTime(2026, 9, 20),
          dailyEntries: {
            '2026-09-21': CreightonLogic.resolveDailyEntry(
              date: DateTime(2026, 9, 21),
              observations: [
                Observation(
                  id: 'legacy-obs-2',
                  timestamp: DateTime(2026, 9, 21, 9, 0),
                  sensation: Sensation.dry,
                  stretch: Stretch.none,
                  colors: const [],
                  consistencies: const [],
                  bleeding: Bleeding.light,
                  userId: 'u1',
                ),
              ],
            ),
          },
        );
        final legacyCollide = CycleCoordinator.planUpdateCycleStartDate(
          existingCycles: [legacyC1, legacyC2],
          cycleIdentifier: '2026-09-20',
          newStartDate: DateTime(2026, 9, 1),
          preserveCycleIdentifier: false,
        );
        expect(legacyCollide.cyclesToUpsert.single.id, '2026-09-01');
        expect(legacyCollide.cycleIdentifiersToDelete, ['2026-09-20']);
        expect(
          legacyCollide.cyclesToUpsert.single.dailyEntries.keys,
          containsAll(['2026-09-04', '2026-09-21']),
        );
      },
    );
  });
}
