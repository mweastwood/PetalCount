import 'package:core/core.dart';
import 'package:test/test.dart';

void main() {
  group('ChartMetadata', () {
    test('defaults to null chartName and empty collaboratorLabels', () {
      const metadata = ChartMetadata();
      expect(metadata.chartName, isNull);
      expect(metadata.collaboratorLabels, isEmpty);
      expect(ChartMetadata.fromMap(null), equals(metadata));
    });

    test('round-trips through toMap and fromMap', () {
      const original = ChartMetadata(
        chartName: 'Family Chart',
        collaboratorLabels: {
          'uid_1': 'alice@example.com',
          'uid_2': 'bob@example.com',
        },
      );

      final encoded = original.toMap();
      final decoded = ChartMetadata.fromMap(encoded);

      expect(decoded, equals(original));
      expect(decoded.chartName, equals('Family Chart'));
      expect(decoded.collaboratorLabels['uid_1'], equals('alice@example.com'));
      expect(decoded.collaboratorLabels['uid_2'], equals('bob@example.com'));
    });

    test('sanitizes whitespace and invalid map entries defensively', () {
      final decoded = ChartMetadata.fromMap({
        'chartName': '   ',
        'collaboratorLabels': {
          'uid_1': '  alice@example.com  ',
          '': 'ignored_empty_key',
          'uid_2': '   ',
          'uid_3': null,
          'uid_4': {'nested': 'object'},
          'uid_5': ['list_value'],
          'uid_6': 123,
        },
      });

      expect(decoded.chartName, isNull);
      expect(
        decoded.collaboratorLabels,
        equals({'uid_1': 'alice@example.com'}),
      );
    });

    test('handles non-map collaboratorLabels gracefully', () {
      final decoded = ChartMetadata.fromMap({
        'chartName': '  Our Chart  ',
        'collaboratorLabels': 'invalid',
      });

      expect(decoded.chartName, equals('Our Chart'));
      expect(decoded.collaboratorLabels, isEmpty);
    });

    test('partnerLabelsFor excludes current user by UID or fallback email', () {
      const metadata = ChartMetadata(
        collaboratorLabels: {
          'uid_1': 'alice@example.com',
          'uid_2': 'bob@example.com',
          'uid_3': 'Coach Carol',
        },
      );

      expect(
        metadata.partnerLabelsFor(currentUserId: 'uid_1'),
        equals(['bob@example.com', 'Coach Carol']),
      );

      expect(
        metadata.partnerLabelsFor(currentUserEmail: 'ALICE@EXAMPLE.COM'),
        equals(['bob@example.com', 'Coach Carol']),
      );

      expect(
        metadata.partnerLabelsFor(currentUserId: 'unknown_uid'),
        equals(['alice@example.com', 'bob@example.com', 'Coach Carol']),
      );
    });
  });
}
