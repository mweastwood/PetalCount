import 'package:collection/collection.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

part 'observation.freezed.dart';
part 'observation.g.dart';

enum Sensation {
  dry('0', 'Dry'),
  damp('2', 'Damp'),
  wet('2W', 'Wet'),
  shiny('4', 'Shiny');

  final String code;
  final String label;
  const Sensation(this.code, this.label);
}

enum Stretch {
  none('0', 'None'),
  sticky('6', 'Sticky (up to 1/4 inch)'),
  tacky('8', 'Tacky (1/2 to 3/4 inch)'),
  stretchy('10', 'Stretchy (1 inch or more)');

  final String code;
  final String label;
  const Stretch(this.code, this.label);
}

enum MucusColor {
  clear('K', 'Clear'),
  cloudy('C', 'Cloudy'),
  yellow('Y', 'Yellow'),
  red('R', 'Red'),
  brown('B', 'Brown');

  final String code;
  final String label;
  const MucusColor(this.code, this.label);
}

enum Consistency {
  gummy('G', 'Gummy'),
  pasty('P', 'Pasty'),
  lubricative('L', 'Lubricative');

  final String code;
  final String label;
  const Consistency(this.code, this.label);
}

enum Bleeding {
  none('', 'None'),
  heavy('H', 'Heavy'),
  moderate('M', 'Moderate'),
  light('L', 'Light'),
  veryLight('VL', 'Very Light'),
  spotting('VL', 'Spotting'),
  black('K', 'Black bleeding'),
  brown('B', 'Brown bleeding'),
  red('R', 'Red bleeding');

  final String code;
  final String label;
  const Bleeding(this.code, this.label);

  int get flowIntensity {
    switch (this) {
      case Bleeding.heavy:
        return 4;
      case Bleeding.moderate:
        return 3;
      case Bleeding.light:
        return 2;
      case Bleeding.veryLight:
      case Bleeding.spotting:
        return 1;
      case Bleeding.none:
      case Bleeding.black:
      case Bleeding.brown:
      case Bleeding.red:
        return 0;
    }
  }

  bool get isMenstrualFlow => flowIntensity >= 2;
}

enum Frequency {
  none('', 'None / Not Specified'),
  once('x1', 'Once (x1)'),
  twice('x2', 'Twice (x2)'),
  thrice('x3', 'Three times (x3)'),
  allDay('AD', 'All Day (AD)');

  final String code;
  final String label;
  const Frequency(this.code, this.label);
}

DateTime _parseTimestampFromJson(Object? timestampValue) {
  if (timestampValue is DateTime) {
    return timestampValue;
  } else if (timestampValue is String) {
    return DateTime.tryParse(timestampValue) ?? DateTime.now();
  } else if (timestampValue is num) {
    return DateTime.fromMillisecondsSinceEpoch(timestampValue.toInt());
  } else if (timestampValue is Map) {
    final seconds = timestampValue['seconds'] ?? timestampValue['_seconds'];
    final nanoseconds =
        timestampValue['nanoseconds'] ?? timestampValue['_nanoseconds'] ?? 0;
    if (seconds is num && nanoseconds is num) {
      return DateTime.fromMicrosecondsSinceEpoch(
        seconds.toInt() * 1000000 + (nanoseconds.toInt() ~/ 1000),
      );
    }
  } else if (timestampValue != null) {
    try {
      final dynamic dynamicTimestamp = timestampValue;
      final dynamic converted = dynamicTimestamp.toDate();
      if (converted is DateTime) {
        return converted;
      }
    } catch (_) {
      // Fall through to default when object does not provide a toDate() method.
    }
  }
  return DateTime.now();
}

Object _serializeTimestampToJson(DateTime dateTime) =>
    Observation.timestampSerializer(dateTime);

Sensation _parseSensationFromJson(Object? value) => Sensation.values.firstWhere(
  (element) => element.name == value,
  orElse: () => Sensation.dry,
);

Stretch _parseStretchFromJson(Object? value) => Stretch.values.firstWhere(
  (element) => element.name == value,
  orElse: () => Stretch.none,
);

List<MucusColor> _parseMucusColorsFromJson(Object? value) {
  if (value is! List) return const [];
  return value
      .map(
        (item) => MucusColor.values.firstWhereOrNull(
          (element) => element.name == item,
        ),
      )
      .whereType<MucusColor>()
      .toList();
}

List<Consistency> _parseConsistenciesFromJson(Object? value) {
  if (value is! List) return const [];
  return value
      .map(
        (item) => Consistency.values.firstWhereOrNull(
          (element) => element.name == item,
        ),
      )
      .whereType<Consistency>()
      .toList();
}

Bleeding _parseBleedingFromJson(Object? value) => Bleeding.values.firstWhere(
  (element) => element.name == value,
  orElse: () => Bleeding.none,
);

Frequency _parseFrequencyFromJson(Object? value) => Frequency.values.firstWhere(
  (element) => element.name == value,
  orElse: () => Frequency.none,
);

bool _parseBooleanWithDefaultFalse(Object? rawValue) {
  if (rawValue is bool) return rawValue;
  if (rawValue is String) return rawValue.trim().toLowerCase() == 'true';
  if (rawValue is num) return rawValue != 0;
  return false;
}

bool _parseBooleanWithDefaultTrue(Object? rawValue) {
  if (rawValue == null) return true;
  if (rawValue is bool) return rawValue;
  if (rawValue is String) return rawValue.trim().toLowerCase() == 'true';
  if (rawValue is num) return rawValue != 0;
  return true;
}

double _parseDoubleWithDefaultZero(Object? rawValue) {
  if (rawValue is num) return rawValue.toDouble();
  if (rawValue is String) return double.tryParse(rawValue) ?? 0.0;
  return 0.0;
}

List<String> _parseStringListFromJson(Object? rawValue) {
  if (rawValue is! List) return const [];
  return rawValue.map((item) => item.toString()).toList();
}

String _parseStringWithDefaultEmpty(Object? rawValue) =>
    rawValue?.toString() ?? '';

@freezed
abstract class Observation with _$Observation {
  const Observation._();

  /// Customizable hook for serializing [timestamp] in [toJson] / [toMap].
  /// Defaults to ISO 8601 string in pure Dart, and can be overridden by
  /// platform adapters (e.g. `Timestamp.fromDate` in Flutter) when needed.
  static Object Function(DateTime dateTime) timestampSerializer = (dateTime) =>
      dateTime.toIso8601String();

  const factory Observation.raw({
    @Default('') @JsonKey(fromJson: _parseStringWithDefaultEmpty) String id,
    @JsonKey(
      fromJson: _parseTimestampFromJson,
      toJson: _serializeTimestampToJson,
    )
    required DateTime timestamp,
    @Default(true)
    @JsonKey(fromJson: _parseBooleanWithDefaultTrue)
    bool hasTime,
    @Default(Sensation.dry)
    @JsonKey(fromJson: _parseSensationFromJson)
    Sensation sensation,
    @Default(Stretch.none)
    @JsonKey(fromJson: _parseStretchFromJson)
    Stretch stretch,
    @Default(<MucusColor>[])
    @JsonKey(fromJson: _parseMucusColorsFromJson)
    List<MucusColor> colors,
    @Default(<Consistency>[])
    @JsonKey(fromJson: _parseConsistenciesFromJson)
    List<Consistency> consistencies,
    @Default(Bleeding.none)
    @JsonKey(fromJson: _parseBleedingFromJson)
    Bleeding bleeding,
    @Default('')
    @JsonKey(fromJson: _parseStringWithDefaultEmpty)
    String bleedingColor,
    @Default(Frequency.none)
    @JsonKey(fromJson: _parseFrequencyFromJson)
    Frequency frequency,
    @Default(false)
    @JsonKey(fromJson: _parseBooleanWithDefaultFalse)
    bool intercourse,
    @Default(0.0)
    @JsonKey(fromJson: _parseDoubleWithDefaultZero)
    double painLevel,
    @Default(<String>[])
    @JsonKey(fromJson: _parseStringListFromJson)
    List<String> painTypes,
    @Default('')
    @JsonKey(fromJson: _parseStringWithDefaultEmpty)
    String comment,
    @Default('') @JsonKey(fromJson: _parseStringWithDefaultEmpty) String userId,
    @JsonKey(includeIfNull: false) String? userRole,
    required bool isVdrsExplicit,
  }) = _Observation;

  factory Observation({
    required String id,
    required DateTime timestamp,
    bool hasTime = true,
    required Sensation sensation,
    required Stretch stretch,
    required List<MucusColor> colors,
    required List<Consistency> consistencies,
    required Bleeding bleeding,
    String bleedingColor = '',
    Frequency frequency = Frequency.none,
    bool intercourse = false,
    double painLevel = 0.0,
    List<String> painTypes = const [],
    String comment = '',
    required String userId,
    String? userRole,
    bool? isVdrsExplicit,
  }) {
    final hasExplicitVdrsFields =
        bleeding != Bleeding.none ||
        stretch != Stretch.none ||
        colors.isNotEmpty ||
        consistencies.isNotEmpty ||
        sensation != Sensation.dry ||
        frequency != Frequency.none;
    final isNonVdrsSymptomOnly =
        !hasExplicitVdrsFields &&
        (intercourse || painLevel > 0 || painTypes.isNotEmpty);
    final resolvedExplicit = isVdrsExplicit ?? !isNonVdrsSymptomOnly;
    return Observation.raw(
      id: id,
      timestamp: timestamp,
      hasTime: hasTime,
      sensation: sensation,
      stretch: stretch,
      colors: colors,
      consistencies: consistencies,
      bleeding: bleeding,
      bleedingColor: bleedingColor,
      frequency: frequency,
      intercourse: intercourse,
      painLevel: painLevel,
      painTypes: painTypes,
      comment: comment,
      userId: userId,
      userRole: userRole,
      isVdrsExplicit: resolvedExplicit,
    );
  }

  static final RegExp _legacyIntercoursePrefix = RegExp(r'^Intercourse\s*•\s*');

  /// Strips legacy auto-generated `'Intercourse'` comment prefixes when
  /// [hasIntercourse] is true, while preserving user-authored notes.
  static String sanitizeLegacyIntercourseComment(
    String comment, {
    required bool hasIntercourse,
  }) {
    final trimmed = comment.trim();
    if (!hasIntercourse || trimmed.isEmpty) {
      return trimmed;
    }
    if (trimmed == 'Intercourse') {
      return '';
    }
    return trimmed.replaceFirst(_legacyIntercoursePrefix, '').trim();
  }

  bool get hasMucus =>
      stretch != Stretch.none || consistencies.isNotEmpty || colors.isNotEmpty;
  bool get hasBleeding => bleeding != Bleeding.none;

  /// Human-readable color label for [bleedingColor] (`R`, `B`, `K`).
  String get bleedingColorLabel {
    switch (bleedingColor) {
      case 'R':
        return 'Red';
      case 'B':
        return 'Brown';
      case 'K':
        return 'Black';
      default:
        return '';
    }
  }

  /// Whether bleeding is red (explicit `'R'` or default empty color).
  /// Brown (`'B'`) and Black (`'K'`) premenstrual/tail-end bleeding return false.
  bool get isRedBleeding =>
      hasBleeding &&
      bleeding != Bleeding.brown &&
      bleeding != Bleeding.black &&
      (bleedingColor.isEmpty || bleedingColor == Bleeding.red.code);

  /// True red menstrual flow (Heavy, Moderate, or Light Red).
  /// Excludes Very Light / Spotting and Brown/Black bleeding per Creighton rules.
  bool get isMenstrualFlow => isRedBleeding && bleeding.isMenstrualFlow;

  /// Whether this observation represents Heavy or Moderate Red bleeding
  /// eligible to trigger a new cycle start.
  bool get isHeavyOrModerateRedBleeding =>
      isRedBleeding &&
      (bleeding == Bleeding.heavy || bleeding == Bleeding.moderate);

  /// Whether this observation explicitly records a sensation or mucus observation
  /// (as opposed to bleeding-only, pain-only, or intercourse-only logs).
  bool get hasSensationOrMucus =>
      hasMucus ||
      sensation != Sensation.dry ||
      frequency != Frequency.none ||
      (isVdrsExplicit && !hasBleeding);

  /// Whether this observation contributes fertility data (bleeding, sensation,
  /// or mucus) as opposed to VDRS-neutral pain-only or intercourse-only logs.
  bool get hasFertilityData => hasBleeding || hasSensationOrMucus;

  /// Comment formatted for display with legacy `'Intercourse'` prefixes stripped.
  String get displayComment =>
      sanitizeLegacyIntercourseComment(comment, hasIntercourse: intercourse);

  // Generates the standard VDRS code for this specific observation
  String get vdrsCode {
    if (!hasFertilityData && !intercourse && frequency == Frequency.none) {
      return '';
    }
    String code;
    if (hasBleeding) {
      final bleedingBaseCode = bleeding.code;
      final colorSuffix = (bleedingColor.isNotEmpty && bleedingColor != 'R')
          ? '-$bleedingColor'
          : '';
      final bleedingPart = '$bleedingBaseCode$colorSuffix';

      if (hasSensationOrMucus) {
        code = '$bleedingPart ${mucusPart()}';
      } else {
        code = bleedingPart;
      }
    } else if (hasSensationOrMucus) {
      code = mucusPart();
    } else {
      code = '';
    }

    if (frequency != Frequency.none) {
      code = code.isEmpty ? frequency.code : '$code ${frequency.code}';
    }

    if (intercourse) {
      code = code.isEmpty ? 'I' : '$code I';
    }

    return code;
  }

  String mucusPart() {
    if (!hasMucus) {
      return sensation.code;
    }

    final containsLubricative = consistencies.contains(Consistency.lubricative);
    final containsPasty = consistencies.contains(Consistency.pasty);
    final containsGummy = consistencies.contains(Consistency.gummy);

    // If Gummy/Pasty was specified without an explicit stretch, default to Sticky ('6').
    final stretchCode =
        (stretch == Stretch.none && (containsPasty || containsGummy))
        ? Stretch.sticky.code
        : stretch.code;

    // Preserve user-selected colors (e.g. Y, B, R, C/K), defaulting to Cloudy ('C')
    // only when stretch/sticky consistency is present with no color selected.
    final colorString = colors.isEmpty
        ? (stretchCode != Stretch.none.code ? 'C' : '')
        : colors.map((color) => color.code).join('/');

    // If it contains Lubricative, form 10DL, 10SL, 10WL (Lubricative sensation upgrades to 10 Peak-type)
    if (containsLubricative) {
      String sensationAbbreviation = '';
      if (sensation == Sensation.damp) sensationAbbreviation = 'D';
      if (sensation == Sensation.shiny) sensationAbbreviation = 'S';
      if (sensation == Sensation.wet) sensationAbbreviation = 'W';

      final lubricativeCode = '10${sensationAbbreviation}L';

      final otherConsistencies = <String>[
        if (containsGummy) Consistency.gummy.code,
        if (containsPasty) Consistency.pasty.code,
      ].join('');

      return '$lubricativeCode$colorString$otherConsistencies';
    }

    final consistencyString = <String>[
      if (containsGummy) Consistency.gummy.code,
      if (containsPasty) Consistency.pasty.code,
    ].join('');
    return '$stretchCode$colorString$consistencyString';
  }

  // Check if this specific observation is Peak-type mucus
  bool get isPeakType {
    if (!hasMucus) return false;
    final hasClear = colors.contains(MucusColor.clear);
    final isStretchy = stretch == Stretch.stretchy;
    final hasLubricative = consistencies.contains(Consistency.lubricative);
    return hasClear || isStretchy || hasLubricative;
  }

  factory Observation.fromJson(Map<String, dynamic> json) =>
      _$ObservationFromJson(json);

  factory Observation.fromMap(Map<String, dynamic> map) {
    final normalizedMap = Map<String, dynamic>.from(map);
    if (normalizedMap['isVdrsExplicit'] is! bool) {
      final parsedSensation = _parseSensationFromJson(
        normalizedMap['sensation'],
      );
      final parsedStretch = _parseStretchFromJson(normalizedMap['stretch']);
      final parsedColors = _parseMucusColorsFromJson(normalizedMap['colors']);
      final parsedConsistencies = _parseConsistenciesFromJson(
        normalizedMap['consistencies'],
      );
      final parsedBleeding = _parseBleedingFromJson(normalizedMap['bleeding']);
      final parsedFrequency = _parseFrequencyFromJson(
        normalizedMap['frequency'],
      );
      final parsedIntercourse = _parseBooleanWithDefaultFalse(
        normalizedMap['intercourse'],
      );
      final parsedPainLevel = _parseDoubleWithDefaultZero(
        normalizedMap['painLevel'],
      );
      final parsedPainTypes = _parseStringListFromJson(
        normalizedMap['painTypes'],
      );
      final hasExplicitVdrsFields =
          parsedBleeding != Bleeding.none ||
          parsedStretch != Stretch.none ||
          parsedColors.isNotEmpty ||
          parsedConsistencies.isNotEmpty ||
          parsedSensation != Sensation.dry ||
          parsedFrequency != Frequency.none;
      final isNonVdrsSymptomOnly =
          !hasExplicitVdrsFields &&
          (parsedIntercourse ||
              parsedPainLevel > 0 ||
              parsedPainTypes.isNotEmpty);
      normalizedMap['isVdrsExplicit'] = !isNonVdrsSymptomOnly;
    }
    return Observation.fromJson(normalizedMap);
  }

  Map<String, dynamic> toMap() => toJson();
}
