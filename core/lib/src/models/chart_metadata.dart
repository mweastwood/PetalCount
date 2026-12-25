import 'package:freezed_annotation/freezed_annotation.dart';

part 'chart_metadata.freezed.dart';
part 'chart_metadata.g.dart';

String? _parseChartNameFromJson(Object? rawValue) {
  if (rawValue is! String) return null;
  final trimmed = rawValue.trim();
  return trimmed.isEmpty ? null : trimmed;
}

Map<String, String> _parseCollaboratorLabelsFromJson(Object? rawValue) {
  if (rawValue is! Map) return const <String, String>{};
  final labels = <String, String>{};
  rawValue.forEach((key, value) {
    if (key is! String || value is! String) return;
    final uid = key.trim();
    final label = value.trim();
    if (uid.isNotEmpty && label.isNotEmpty) {
      labels[uid] = label;
    }
  });
  return labels;
}

/// Encrypted chart metadata stored inside `charts/{chartId}.metadataCiphertext`
/// for E2EE charts (`encryptionVersion >= 1`), replacing plaintext `emails`.
@freezed
abstract class ChartMetadata with _$ChartMetadata {
  const ChartMetadata._();

  const factory ChartMetadata({
    @JsonKey(fromJson: _parseChartNameFromJson) String? chartName,
    @Default(<String, String>{})
    @JsonKey(fromJson: _parseCollaboratorLabelsFromJson)
    Map<String, String> collaboratorLabels,
  }) = _ChartMetadata;

  factory ChartMetadata.fromJson(Map<String, dynamic> json) =>
      _$ChartMetadataFromJson(json);

  factory ChartMetadata.fromMap(Map<String, dynamic>? map) {
    if (map == null) {
      return const ChartMetadata();
    }
    return ChartMetadata.fromJson(map);
  }

  Map<String, dynamic> toMap() => toJson();

  /// Returns non-empty collaborator display labels excluding the current user.
  ///
  /// Matches by [currentUserId] when provided, falling back to a case-insensitive
  /// [currentUserEmail] match when [currentUserId] is null or empty.
  List<String> partnerLabelsFor({
    String? currentUserId,
    String? currentUserEmail,
  }) {
    final normalizedUid = currentUserId?.trim() ?? '';
    final normalizedEmail = currentUserEmail?.trim().toLowerCase() ?? '';
    final result = <String>[];

    collaboratorLabels.forEach((uid, label) {
      final trimmedUid = uid.trim();
      final trimmedLabel = label.trim();
      if (trimmedLabel.isEmpty) return;

      if (normalizedUid.isNotEmpty) {
        if (trimmedUid == normalizedUid) return;
      } else if (normalizedEmail.isNotEmpty &&
          trimmedLabel.toLowerCase() == normalizedEmail) {
        return;
      }

      result.add(trimmedLabel);
    });

    return result;
  }
}
