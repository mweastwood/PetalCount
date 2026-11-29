import 'package:core/core.dart';
import 'package:test/test.dart';

class _FakeFirestoreTimestamp {
  final DateTime _date;
  const _FakeFirestoreTimestamp(this._date);
  DateTime toDate() => _date;
}

void main() {
  group('Observation Deserialization & Timestamp Parsing Tests', () {
    test('parses timestamp from Firestore-like Timestamp instance', () {
      final expectedDate = DateTime(2026, 8, 14, 12, 30, 45);
      final timestamp = _FakeFirestoreTimestamp(expectedDate);

      final map = {
        'id': 'obs_1',
        'timestamp': timestamp,
        'sensation': 'wet',
        'stretch': 'stretchy',
        'colors': ['clear'],
        'consistencies': ['lubricative'],
        'bleeding': 'none',
        'userId': 'user_123',
      };

      final obs = Observation.fromMap(map);
      expect(obs.id, 'obs_1');
      expect(obs.timestamp, expectedDate);
      expect(obs.sensation, Sensation.wet);
      expect(obs.stretch, Stretch.stretchy);
      expect(obs.colors, [MucusColor.clear]);
      expect(obs.consistencies, [Consistency.lubricative]);
    });

    test('parses timestamp from Firestore JSON map representation', () {
      final expectedDate = DateTime.fromMillisecondsSinceEpoch(1786708800000);
      final map = {
        'id': 'obs_map_ts',
        'timestamp': {'_seconds': 1786708800, '_nanoseconds': 0},
        'sensation': 'damp',
        'stretch': 'none',
        'bleeding': 'none',
        'userId': 'user_123',
      };

      final obs = Observation.fromMap(map);
      expect(obs.timestamp, expectedDate);
    });

    test('parses timestamp from ISO 8601 String', () {
      final expectedDate = DateTime(2026, 8, 14, 10, 15, 0);
      final map = {
        'id': 'obs_2',
        'timestamp': expectedDate.toIso8601String(),
        'sensation': 'dry',
        'stretch': 'none',
        'bleeding': 'heavy',
        'userId': 'user_123',
      };

      final obs = Observation.fromMap(map);
      expect(obs.timestamp, expectedDate);
      expect(obs.bleeding, Bleeding.heavy);
    });

    test('parses timestamp from epoch num / int in milliseconds', () {
      final expectedMillis = 1786708800000;
      final expectedDate = DateTime.fromMillisecondsSinceEpoch(expectedMillis);
      final map = {
        'id': 'obs_3',
        'timestamp': expectedMillis,
        'sensation': 'damp',
        'stretch': 'none',
        'bleeding': 'none',
        'userId': 'user_123',
      };

      final obs = Observation.fromMap(map);
      expect(obs.timestamp, expectedDate);
      expect(obs.sensation, Sensation.damp);
    });

    test('parses timestamp from native DateTime instance', () {
      final expectedDate = DateTime(2026, 8, 14, 15, 0, 0);
      final map = {
        'id': 'obs_4',
        'timestamp': expectedDate,
        'sensation': 'shiny',
        'stretch': 'sticky',
        'bleeding': 'none',
        'userId': 'user_123',
      };

      final obs = Observation.fromMap(map);
      expect(obs.timestamp, expectedDate);
      expect(obs.sensation, Sensation.shiny);
    });

    test(
      'gracefully handles null, invalid, or malformed timestamp with fallback',
      () {
        final map = {
          'id': 'obs_5',
          'timestamp': 'invalid-date-string',
          'sensation': 'dry',
          'stretch': 'none',
          'bleeding': 'none',
          'userId': 'user_123',
        };

        final obs = Observation.fromMap(map);

        expect(obs.timestamp, isA<DateTime>());
        expect(
          obs.timestamp.isAfter(DateTime(2020)),
          isTrue,
          reason: 'Fallback should be recent, not epoch',
        );

        final nullMap = {
          'id': 'obs_6',
          'timestamp': null,
          'sensation': 'dry',
          'stretch': 'none',
          'bleeding': 'none',
          'userId': 'user_123',
        };

        final obsNull = Observation.fromMap(nullMap);
        expect(obsNull.timestamp, isA<DateTime>());
        expect(
          obsNull.timestamp.isAfter(DateTime(2020)),
          isTrue,
          reason: 'Fallback should be recent, not epoch',
        );
      },
    );

    test(
      'preserves timestamp and properties through toMap and fromMap roundtrip',
      () {
        final originalDate = DateTime(2026, 8, 14, 18, 45, 0);
        final original = Observation(
          id: 'obs_roundtrip',
          timestamp: originalDate,
          sensation: Sensation.wet,
          stretch: Stretch.stretchy,
          colors: [MucusColor.clear, MucusColor.cloudy],
          consistencies: [Consistency.lubricative],
          bleeding: Bleeding.spotting,
          bleedingColor: 'B',
          frequency: Frequency.twice,
          intercourse: true,
          painLevel: 4.5,
          painTypes: ['Cramps', 'Lower Back Pain'],
          comment: 'Evening observation',
          userId: 'user_456',
          isVdrsExplicit: true,
        );

        final map = original.toMap();
        expect(map['timestamp'], originalDate.toIso8601String());
        expect(map['frequency'], 'twice');
        expect(map['intercourse'], true);

        final restored = Observation.fromMap(map);
        expect(restored.id, original.id);
        expect(restored.timestamp, original.timestamp);
        expect(restored.sensation, original.sensation);
        expect(restored.stretch, original.stretch);
        expect(restored.colors, original.colors);
        expect(restored.consistencies, original.consistencies);
        expect(restored.bleeding, original.bleeding);
        expect(restored.bleedingColor, original.bleedingColor);
        expect(restored.frequency, Frequency.twice);
        expect(restored.intercourse, true);
        expect(restored.painLevel, original.painLevel);
        expect(restored.painTypes, original.painTypes);
        expect(restored.comment, original.comment);
        expect(restored.userId, original.userId);
        expect(restored.isVdrsExplicit, original.isVdrsExplicit);
      },
    );

    test(
      'safely deserializes colors and consistencies when unknown or corrupt enum strings are present',
      () {
        final map = {
          'id': 'obs_unknown_enums',
          'timestamp': DateTime(2026, 8, 16, 10, 0, 0),
          'sensation': 'wet',
          'stretch': 'stretchy',
          'colors': ['clear', 'neonGreen', 'unknown_color', 'cloudy'],
          'consistencies': ['gummy', 'super_liquid', 'pasty', 'invalid_enum'],
          'frequency': 'invalid_freq',
          'bleeding': 'none',
          'userId': 'user_123',
        };

        final obs = Observation.fromMap(map);
        expect(obs.colors, [MucusColor.clear, MucusColor.cloudy]);
        expect(obs.consistencies, [Consistency.gummy, Consistency.pasty]);
        expect(obs.frequency, Frequency.none);
        expect(obs.intercourse, false);
      },
    );

    test(
      'handles empty and null lists for colors and consistencies gracefully',
      () {
        final mapWithNulls = {
          'id': 'obs_null_lists',
          'timestamp': DateTime(2026, 8, 16, 10, 0, 0),
          'sensation': 'dry',
          'stretch': 'none',
          'colors': null,
          'consistencies': null,
          'frequency': null,
          'intercourse': null,
          'bleeding': 'none',
          'userId': 'user_123',
        };

        final obsNull = Observation.fromMap(mapWithNulls);
        expect(obsNull.colors, isEmpty);
        expect(obsNull.consistencies, isEmpty);
        expect(obsNull.frequency, Frequency.none);
        expect(obsNull.intercourse, false);

        final mapWithEmpty = {
          'id': 'obs_empty_lists',
          'timestamp': DateTime(2026, 8, 16, 10, 0, 0),
          'sensation': 'dry',
          'stretch': 'none',
          'colors': [],
          'consistencies': [],
          'bleeding': 'none',
          'userId': 'user_123',
        };

        final obsEmpty = Observation.fromMap(mapWithEmpty);
        expect(obsEmpty.colors, isEmpty);
        expect(obsEmpty.consistencies, isEmpty);
      },
    );
  });

  group('Observation hasMucus & isPeakType Evaluation Tests', () {
    test('hasMucus is false when stretch is none and lists are empty', () {
      final obs = Observation(
        id: 'test_dry',
        timestamp: DateTime(2026, 8, 31),
        sensation: Sensation.dry,
        stretch: Stretch.none,
        colors: const [],
        consistencies: const [],
        bleeding: Bleeding.none,
        userId: 'user_1',
      );
      expect(obs.hasMucus, isFalse);
      expect(obs.isPeakType, isFalse);
    });

    test('hasMucus is true when stretch is not none', () {
      final obs = Observation(
        id: 'test_sticky',
        timestamp: DateTime(2026, 8, 31),
        sensation: Sensation.dry,
        stretch: Stretch.sticky,
        colors: const [],
        consistencies: const [],
        bleeding: Bleeding.none,
        userId: 'user_1',
      );
      expect(obs.hasMucus, isTrue);
    });

    test(
      'hasMucus is true when consistencies contains pasty or gummy with Stretch.none',
      () {
        final pastyObs = Observation(
          id: 'test_pasty',
          timestamp: DateTime(2026, 8, 31),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: const [],
          consistencies: const [Consistency.pasty],
          bleeding: Bleeding.none,
          userId: 'user_1',
        );
        expect(pastyObs.hasMucus, isTrue);
        expect(pastyObs.isPeakType, isFalse);

        final gummyObs = Observation(
          id: 'test_gummy',
          timestamp: DateTime(2026, 8, 31),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: const [],
          consistencies: const [Consistency.gummy],
          bleeding: Bleeding.none,
          userId: 'user_1',
        );
        expect(gummyObs.hasMucus, isTrue);
        expect(gummyObs.isPeakType, isFalse);
      },
    );

    test(
      'hasMucus is true and isPeakType evaluates properly when colors are present with Stretch.none',
      () {
        final clearObs = Observation(
          id: 'test_clear',
          timestamp: DateTime(2026, 8, 31),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: const [MucusColor.clear],
          consistencies: const [],
          bleeding: Bleeding.none,
          userId: 'user_1',
        );
        expect(clearObs.hasMucus, isTrue);
        expect(clearObs.isPeakType, isTrue);

        final cloudyObs = Observation(
          id: 'test_cloudy',
          timestamp: DateTime(2026, 8, 31),
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: const [MucusColor.cloudy],
          consistencies: const [],
          bleeding: Bleeding.none,
          userId: 'user_1',
        );
        expect(cloudyObs.hasMucus, isTrue);
        expect(cloudyObs.isPeakType, isFalse);
      },
    );
  });

  group('Observation userRole Serialization & Deserialization Tests', () {
    test('serializes userRole when non-null and omits when null', () {
      final obsWithRole = Observation(
        id: 'obs-role-1',
        timestamp: DateTime(2026, 9, 8, 14, 0),
        sensation: Sensation.shiny,
        stretch: Stretch.stretchy,
        colors: const [MucusColor.clear],
        consistencies: const [Consistency.lubricative],
        bleeding: Bleeding.none,
        userId: 'husband-prod-uid-123',
        userRole: 'husband',
      );
      final mapWithRole = obsWithRole.toMap();
      expect(mapWithRole['userRole'], equals('husband'));

      final obsWithoutRole = Observation(
        id: 'obs-role-2',
        timestamp: DateTime(2026, 9, 8, 14, 0),
        sensation: Sensation.dry,
        stretch: Stretch.none,
        colors: const [],
        consistencies: const [],
        bleeding: Bleeding.none,
        userId: 'wife-prod-uid-456',
      );
      final mapWithoutRole = obsWithoutRole.toMap();
      expect(mapWithoutRole.containsKey('userRole'), isFalse);
    });

    test(
      'deserializes userRole fromMap when present and defaults to null when missing',
      () {
        final mapWithRole = {
          'id': 'obs-role-3',
          'timestamp': DateTime(2026, 9, 8, 15, 0),
          'sensation': 'wet',
          'stretch': 'stretchy',
          'colors': ['clear'],
          'consistencies': ['lubricative'],
          'bleeding': 'none',
          'userId': 'user-123',
          'userRole': 'husband',
        };
        final obsFromRole = Observation.fromMap(mapWithRole);
        expect(obsFromRole.userRole, equals('husband'));

        final mapWithoutRole = {
          'id': 'obs-role-4',
          'timestamp': DateTime(2026, 9, 8, 15, 0),
          'sensation': 'dry',
          'stretch': 'none',
          'bleeding': 'none',
          'userId': 'user-456',
        };
        final obsFromLegacy = Observation.fromMap(mapWithoutRole);
        expect(obsFromLegacy.userRole, isNull);
      },
    );
  });

  group('Legacy Intercourse Comment Sanitization Tests', () {
    Observation makeObs({
      required String comment,
      required bool intercourse,
      String id = 'obs-1',
    }) {
      return Observation(
        id: id,
        timestamp: DateTime(2026, 8, 3, 21, 0),
        sensation: Sensation.dry,
        stretch: Stretch.none,
        colors: const [],
        consistencies: const [],
        bleeding: Bleeding.none,
        intercourse: intercourse,
        comment: comment,
        userId: 'user-1',
      );
    }

    test(
      'Observation.displayComment handles empty and whitespace comments',
      () {
        expect(makeObs(comment: '', intercourse: true).displayComment, '');
        expect(makeObs(comment: '   ', intercourse: true).displayComment, '');
        expect(makeObs(comment: '   ', intercourse: false).displayComment, '');
      },
    );

    test(
      'Observation.displayComment omits legacy Intercourse when intercourse is true',
      () {
        expect(
          makeObs(comment: 'Intercourse', intercourse: true).displayComment,
          '',
        );
        expect(
          makeObs(comment: '  Intercourse  ', intercourse: true).displayComment,
          '',
        );
      },
    );

    test(
      'Observation.displayComment preserves Intercourse when intercourse is false',
      () {
        expect(
          makeObs(comment: 'Intercourse', intercourse: false).displayComment,
          'Intercourse',
        );
        expect(
          makeObs(
            comment: 'Intercourse • User note',
            intercourse: false,
          ).displayComment,
          'Intercourse • User note',
        );
      },
    );

    test(
      'Observation.displayComment strips legacy Intercourse bullet prefix',
      () {
        expect(
          makeObs(
            comment: 'Intercourse • User note',
            intercourse: true,
          ).displayComment,
          'User note',
        );
        expect(
          makeObs(comment: 'Intercourse • ', intercourse: true).displayComment,
          '',
        );
        expect(
          makeObs(comment: 'Intercourse•   ', intercourse: true).displayComment,
          '',
        );
        expect(
          makeObs(
            comment: 'Regular user note',
            intercourse: true,
          ).displayComment,
          'Regular user note',
        );
      },
    );

    test(
      'DailyEntry.displayComments sanitizes single and semicolon-joined segments',
      () {
        final intercourseObs = makeObs(
          comment: 'Intercourse',
          intercourse: true,
        );
        final dryObs = makeObs(comment: 'Morning note', intercourse: false);

        final legacyOnlyEntry = DailyEntry(
          date: DateTime(2026, 8, 3),
          resolvedVdrsCode: '0 I',
          stampType: StampType.green,
          observations: [intercourseObs],
          painLevel: 0,
          painTypes: const [],
          comments: 'Intercourse',
        );
        expect(legacyOnlyEntry.displayComments, '');

        final mixedSegmentsEntry = DailyEntry(
          date: DateTime(2026, 8, 3),
          resolvedVdrsCode: '0 I',
          stampType: StampType.green,
          observations: [dryObs, intercourseObs],
          painLevel: 0,
          painTypes: const [],
          comments:
              'Intercourse; Morning note; Intercourse • Evening note; Intercourse • ',
        );
        expect(
          mixedSegmentsEntry.displayComments,
          'Morning note; Evening note',
        );

        final noIntercourseEntry = DailyEntry(
          date: DateTime(2026, 8, 3),
          resolvedVdrsCode: '0',
          stampType: StampType.green,
          observations: [dryObs],
          painLevel: 0,
          painTypes: const [],
          comments: 'Intercourse',
        );
        expect(noIntercourseEntry.displayComments, 'Intercourse');
      },
    );

    test(
      'CreightonLogic.resolveDailyEntry omits legacy Intercourse comments and strips prefixes',
      () {
        final date = DateTime(2026, 8, 3);
        final legacyOnly = CreightonLogic.resolveDailyEntry(
          date: date,
          observations: [makeObs(comment: 'Intercourse', intercourse: true)],
        );
        expect(legacyOnly.comments, '');
        expect(legacyOnly.displayComments, '');

        final combined = CreightonLogic.resolveDailyEntry(
          date: date,
          observations: [
            makeObs(id: 'obs-1', comment: 'Intercourse', intercourse: true),
            makeObs(
              id: 'obs-2',
              comment: 'Intercourse • Evening note',
              intercourse: true,
            ),
            makeObs(id: 'obs-3', comment: 'Intercourse • ', intercourse: true),
            makeObs(id: 'obs-4', comment: 'Morning note', intercourse: false),
          ],
        );
        expect(combined.comments, 'Evening note; Morning note');
        expect(combined.displayComments, 'Evening note; Morning note');
      },
    );
  });

  group('Observation hasTime & Neutral Symptom Deserialization Tests', () {
    test(
      'hasTime defaults to true when absent and preserves false roundtrip',
      () {
        final legacyMap = <String, dynamic>{
          'id': 'legacy-1',
          'timestamp': DateTime(2026, 9, 8, 12, 0).toIso8601String(),
          'sensation': 'dry',
          'stretch': 'none',
          'bleeding': 'none',
          'userId': 'u1',
        };
        final legacyObs = Observation.fromMap(legacyMap);
        expect(legacyObs.hasTime, isTrue);

        final datelessObs = Observation(
          id: 'notime-1',
          timestamp: DateTime(2026, 9, 7),
          hasTime: false,
          sensation: Sensation.dry,
          stretch: Stretch.none,
          colors: const [],
          consistencies: const [],
          bleeding: Bleeding.none,
          userId: 'u1',
        );
        final roundtrip = Observation.fromMap(datelessObs.toMap());
        expect(roundtrip.hasTime, isFalse);
      },
    );

    test(
      'fromMap defaults isVdrsExplicit to false for intercourse-only and pain-only maps',
      () {
        final intercourseObs = Observation.fromMap({
          'id': 'i-legacy',
          'timestamp': DateTime(2026, 9, 8).toIso8601String(),
          'sensation': 'dry',
          'stretch': 'none',
          'bleeding': 'none',
          'intercourse': true,
          'userId': 'u1',
        });
        expect(intercourseObs.isVdrsExplicit, isFalse);
        expect(intercourseObs.vdrsCode, 'I');

        final painObs = Observation.fromMap({
          'id': 'p-legacy',
          'timestamp': DateTime(2026, 9, 8).toIso8601String(),
          'sensation': 'dry',
          'stretch': 'none',
          'bleeding': 'none',
          'painLevel': 6,
          'painTypes': ['Backache'],
          'userId': 'u1',
        });
        expect(painObs.isVdrsExplicit, isFalse);
        expect(painObs.vdrsCode, '');
      },
    );

    test('DailyEntry nullable stampType roundtrips cleanly', () {
      final neutralEntry = DailyEntry(
        date: DateTime(2026, 9, 8),
        resolvedVdrsCode: 'I',
        stampType: null,
        observations: const [],
        painLevel: 0,
        painTypes: const [],
        comments: '',
      );
      final map = neutralEntry.toMap();
      expect(map.containsKey('stampType'), isFalse);
      final parsed = DailyEntry.fromMap(map);
      expect(parsed.stampType, isNull);
    });
  });
}
