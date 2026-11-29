import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:petal_count/logic/logic.dart';
import 'package:petal_count/widgets/timeline/observation_details_card.dart';
import 'package:petal_count/widgets/timeline/timeline_summary_chip.dart';

void main() {
  group('ObservationDetailsCard Unit & Widget Tests', () {
    testWidgets('renders single observation header and VDRS code badge', (
      WidgetTester tester,
    ) async {
      final obs = Observation(
        id: 'obs-1',
        userId: 'user-1',
        timestamp: DateTime(2026, 8, 3, 14, 30),
        sensation: Sensation.wet,
        stretch: Stretch.stretchy,
        colors: [MucusColor.clear],
        consistencies: [Consistency.lubricative],
        bleeding: Bleeding.none,
        bleedingColor: '',
        painLevel: 0,
        painTypes: [],
        comment: 'Very lubricative',
        isVdrsExplicit: true,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ObservationDetailsCard(
              observation: obs,
              index: 0,
              totalCount: 1,
            ),
          ),
        ),
      );

      expect(find.text('Observation • 2:30 PM'), findsOneWidget);
      expect(find.text('10WLK'), findsOneWidget);
      expect(find.text('"Very lubricative"'), findsOneWidget);
      expect(find.byType(TimelineSummaryChip), findsOneWidget);
      expect(
        find.text('Wet • Stretchy (1 inch or more) • Clear • Lubricative'),
        findsOneWidget,
      );
    });

    testWidgets('renders numbered header for multi-observation days', (
      WidgetTester tester,
    ) async {
      final obs = Observation(
        id: 'obs-2',
        userId: 'user-1',
        timestamp: DateTime(2026, 8, 3, 9, 15),
        sensation: Sensation.dry,
        stretch: Stretch.none,
        colors: [],
        consistencies: [],
        bleeding: Bleeding.moderate,
        bleedingColor: 'R',
        painLevel: 4,
        painTypes: ['Cramping'],
        comment: '',
        isVdrsExplicit: true,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ObservationDetailsCard(
              observation: obs,
              index: 1,
              totalCount: 3,
            ),
          ),
        ),
      );

      expect(find.text('Observation #2 • 9:15 AM'), findsOneWidget);
      expect(find.text('Moderate (Red)'), findsOneWidget);
      expect(find.text('Pain: 4/10 (Cramping)'), findsOneWidget);
      expect(find.byType(TimelineSummaryChip), findsNWidgets(2));
    });

    testWidgets('renders bleeding color brown correctly', (
      WidgetTester tester,
    ) async {
      final obs = Observation(
        id: 'obs-3',
        userId: 'user-1',
        timestamp: DateTime(2026, 8, 3, 18, 0),
        sensation: Sensation.dry,
        stretch: Stretch.none,
        colors: [],
        consistencies: [],
        bleeding: Bleeding.veryLight,
        bleedingColor: 'B',
        painLevel: 0,
        painTypes: [],
        comment: 'Spotting noted',
        isVdrsExplicit: true,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ObservationDetailsCard(
              observation: obs,
              index: 0,
              totalCount: 1,
            ),
          ),
        ),
      );

      expect(find.text('Very Light (Brown)'), findsOneWidget);
      expect(find.text('"Spotting noted"'), findsOneWidget);
    });

    testWidgets('renders frequency summary chip when frequency is specified', (
      WidgetTester tester,
    ) async {
      final obs = Observation(
        id: 'obs-freq',
        userId: 'user-1',
        timestamp: DateTime(2026, 8, 3, 10, 0),
        sensation: Sensation.dry,
        stretch: Stretch.none,
        colors: [],
        consistencies: [],
        bleeding: Bleeding.none,
        frequency: Frequency.allDay,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ObservationDetailsCard(
              observation: obs,
              index: 0,
              totalCount: 1,
            ),
          ),
        ),
      );

      expect(find.byType(TimelineSummaryChip), findsNWidgets(2));
      expect(find.text('Dry'), findsOneWidget);
      expect(find.byIcon(Icons.repeat), findsOneWidget);
      expect(find.text('All Day (AD)'), findsOneWidget);
    });

    testWidgets('renders intercourse intimacy chip when intercourse is true', (
      WidgetTester tester,
    ) async {
      final obs = Observation(
        id: 'obs-intercourse',
        userId: 'user-1',
        timestamp: DateTime(2026, 8, 3, 21, 0),
        sensation: Sensation.dry,
        stretch: Stretch.none,
        colors: [],
        consistencies: [],
        bleeding: Bleeding.none,
        intercourse: true,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ObservationDetailsCard(
              observation: obs,
              index: 0,
              totalCount: 1,
            ),
          ),
        ),
      );

      expect(find.byType(TimelineSummaryChip), findsOneWidget);
      expect(find.byIcon(Icons.favorite), findsOneWidget);
      expect(find.text('Intercourse (I)'), findsOneWidget);
    });

    testWidgets(
      'renders pain chip when painLevel is 0 but painTypes contains entries',
      (WidgetTester tester) async {
        final obs = Observation(
          id: 'obs-pain',
          userId: 'user-1',
          timestamp: DateTime(2026, 8, 3, 11, 0),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: [],
          consistencies: [],
          bleeding: Bleeding.none,
          painLevel: 0,
          painTypes: ['Bloating'],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ObservationDetailsCard(
                observation: obs,
                index: 0,
                totalCount: 1,
              ),
            ),
          ),
        );

        expect(find.byType(TimelineSummaryChip), findsOneWidget);
        expect(find.byIcon(Icons.bolt), findsOneWidget);
        expect(find.text('Pain: 0/10 (Bloating)'), findsOneWidget);
      },
    );

    testWidgets('omits VDRS code badge when vdrsCode is empty', (
      WidgetTester tester,
    ) async {
      final obs = Observation(
        id: 'obs-empty-vdrs',
        userId: 'user-1',
        timestamp: DateTime(2026, 8, 3, 12, 0),
        sensation: Sensation.dry,
        stretch: Stretch.none,
        colors: [],
        consistencies: [],
        bleeding: Bleeding.none,
        frequency: Frequency.none,
        intercourse: false,
        isVdrsExplicit: false,
      );

      expect(obs.vdrsCode, isEmpty);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ObservationDetailsCard(
              observation: obs,
              index: 0,
              totalCount: 1,
            ),
          ),
        ),
      );

      expect(find.text('Observation • 12:00 PM'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(Row).first,
          matching: find.byType(Container),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(Row).first,
          matching: find.byType(Text),
        ),
        findsOneWidget,
      );
      expect(find.byType(TimelineSummaryChip), findsNothing);
    });

    testWidgets(
      'renders pain chip without parenthesis when painLevel > 0 and painTypes is empty',
      (WidgetTester tester) async {
        final obs = Observation(
          id: 'obs-pain-notypes',
          userId: 'user-1',
          timestamp: DateTime(2026, 8, 3, 11, 0),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: [],
          consistencies: [],
          bleeding: Bleeding.none,
          painLevel: 5,
          painTypes: [],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ObservationDetailsCard(
                observation: obs,
                index: 0,
                totalCount: 1,
              ),
            ),
          ),
        );

        expect(find.byType(TimelineSummaryChip), findsOneWidget);
        expect(find.byIcon(Icons.bolt), findsOneWidget);
        expect(find.text('Pain: 5/10'), findsOneWidget);
      },
    );

    testWidgets(
      'renders bleeding chip without color suffix when bleedingColor is empty',
      (WidgetTester tester) async {
        final obs = Observation(
          id: 'obs-bleeding-nocolor',
          userId: 'user-1',
          timestamp: DateTime(2026, 8, 3, 8, 0),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: [],
          consistencies: [],
          bleeding: Bleeding.light,
          bleedingColor: '',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ObservationDetailsCard(
                observation: obs,
                index: 0,
                totalCount: 1,
              ),
            ),
          ),
        );

        expect(find.byType(TimelineSummaryChip), findsOneWidget);
        expect(find.byIcon(Icons.water_drop), findsOneWidget);
        expect(find.text('Light'), findsOneWidget);
      },
    );

    testWidgets('omits comment note container when comment is empty', (
      WidgetTester tester,
    ) async {
      final obs = Observation(
        id: 'obs-no-comment',
        userId: 'user-1',
        timestamp: DateTime(2026, 8, 3, 15, 0),
        sensation: Sensation.dry,
        stretch: Stretch.none,
        colors: [],
        consistencies: [],
        bleeding: Bleeding.none,
        comment: '',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ObservationDetailsCard(
              observation: obs,
              index: 0,
              totalCount: 1,
            ),
          ),
        ),
      );

      expect(find.byIcon(Icons.notes), findsNothing);
    });

    testWidgets(
      'omits redundant legacy Intercourse comment when intercourse is true',
      (WidgetTester tester) async {
        final obs = Observation(
          id: 'obs-legacy-intercourse',
          userId: 'user-1',
          timestamp: DateTime(2026, 8, 3, 22, 20),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: [],
          consistencies: [],
          bleeding: Bleeding.none,
          intercourse: true,
          comment: 'Intercourse',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ObservationDetailsCard(
                observation: obs,
                index: 0,
                totalCount: 1,
              ),
            ),
          ),
        );

        expect(find.text('Intercourse (I)'), findsOneWidget);
        expect(find.byIcon(Icons.notes), findsNothing);
        expect(find.text('"Intercourse"'), findsNothing);
      },
    );

    testWidgets(
      'strips legacy Intercourse prefix from comment when intercourse is true',
      (WidgetTester tester) async {
        final obs = Observation(
          id: 'obs-legacy-intercourse-note',
          userId: 'user-1',
          timestamp: DateTime(2026, 8, 3, 22, 20),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: [],
          consistencies: [],
          bleeding: Bleeding.none,
          intercourse: true,
          comment: 'Intercourse • User note',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ObservationDetailsCard(
                observation: obs,
                index: 0,
                totalCount: 1,
              ),
            ),
          ),
        );

        expect(find.text('Intercourse (I)'), findsOneWidget);
        expect(find.byIcon(Icons.notes), findsOneWidget);
        expect(find.text('"User note"'), findsOneWidget);
      },
    );

    testWidgets(
      'preserves literal Intercourse comment when intercourse is false',
      (WidgetTester tester) async {
        final obs = Observation(
          id: 'obs-non-intercourse-comment',
          userId: 'user-1',
          timestamp: DateTime(2026, 8, 3, 22, 20),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: [],
          consistencies: [],
          bleeding: Bleeding.none,
          intercourse: false,
          comment: 'Intercourse',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ObservationDetailsCard(
                observation: obs,
                index: 0,
                totalCount: 1,
              ),
            ),
          ),
        );

        expect(find.text('Intercourse (I)'), findsNothing);
        expect(find.byIcon(Icons.notes), findsOneWidget);
        expect(find.text('"Intercourse"'), findsOneWidget);
      },
    );

    testWidgets(
      'renders mucus chip without sensation prefix when sensation is dry but mucus is present',
      (WidgetTester tester) async {
        final obs = Observation(
          id: 'obs-dry-mucus',
          userId: 'user-1',
          timestamp: DateTime(2026, 8, 3, 16, 0),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: [MucusColor.cloudy],
          consistencies: [Consistency.pasty],
          bleeding: Bleeding.none,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ObservationDetailsCard(
                observation: obs,
                index: 0,
                totalCount: 1,
              ),
            ),
          ),
        );

        expect(find.byType(TimelineSummaryChip), findsOneWidget);
        expect(find.byIcon(Icons.invert_colors), findsOneWidget);
        expect(find.text('Cloudy • Pasty'), findsOneWidget);
      },
    );

    testWidgets(
      'renders mucus chip with sensation label alone when sensation is damp and no mucus characteristics present',
      (WidgetTester tester) async {
        final obs = Observation(
          id: 'obs-damp-only',
          userId: 'user-1',
          timestamp: DateTime(2026, 8, 3, 17, 0),
          sensation: Sensation.damp,
          stretch: Stretch.none,
          colors: [],
          consistencies: [],
          bleeding: Bleeding.none,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ObservationDetailsCard(
                observation: obs,
                index: 0,
                totalCount: 1,
              ),
            ),
          ),
        );

        expect(find.byType(TimelineSummaryChip), findsOneWidget);
        expect(find.byIcon(Icons.invert_colors), findsOneWidget);
        expect(find.text('Damp'), findsOneWidget);
      },
    );

    testWidgets(
      'renders pain chip formatting multiple pain types joined by comma',
      (WidgetTester tester) async {
        final obs = Observation(
          id: 'obs-pain-multiple',
          userId: 'user-1',
          timestamp: DateTime(2026, 8, 3, 19, 0),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: [],
          consistencies: [],
          bleeding: Bleeding.none,
          painLevel: 6,
          painTypes: ['Cramping', 'Backache'],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ObservationDetailsCard(
                observation: obs,
                index: 0,
                totalCount: 1,
              ),
            ),
          ),
        );

        expect(find.byType(TimelineSummaryChip), findsOneWidget);
        expect(find.byIcon(Icons.bolt), findsOneWidget);
        expect(find.text('Pain: 6/10 (Cramping, Backache)'), findsOneWidget);
      },
    );

    testWidgets(
      'omits timestamp in header when hasTime is false and renders Black blood color',
      (WidgetTester tester) async {
        final obs = Observation(
          id: 'obs-notime-black',
          userId: 'user-1',
          timestamp: DateTime(2026, 8, 3),
          hasTime: false,
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: const [],
          consistencies: const [],
          bleeding: Bleeding.light,
          bleedingColor: 'K',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ObservationDetailsCard(
                observation: obs,
                index: 0,
                totalCount: 1,
              ),
            ),
          ),
        );

        expect(find.text('Observation'), findsOneWidget);
        expect(find.textContaining('12:00 AM'), findsNothing);
        expect(find.text('Light (Black)'), findsOneWidget);
        expect(find.text('Dry'), findsNothing);
      },
    );

    testWidgets('renders Dry chip for explicit Dry (0) observation only', (
      WidgetTester tester,
    ) async {
      final dryObs = Observation(
        id: 'obs-dry',
        userId: 'user-1',
        timestamp: DateTime(2026, 8, 3, 9, 0),
        sensation: Sensation.dry,
        stretch: Stretch.none,
        colors: const [],
        consistencies: const [],
        bleeding: Bleeding.none,
        isVdrsExplicit: true,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ObservationDetailsCard(
              observation: dryObs,
              index: 0,
              totalCount: 1,
            ),
          ),
        ),
      );

      expect(find.text('0'), findsOneWidget);
      expect(find.text('Dry'), findsOneWidget);
      expect(find.byType(TimelineSummaryChip), findsOneWidget);
    });
  });
}
