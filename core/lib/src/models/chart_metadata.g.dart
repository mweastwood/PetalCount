// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'chart_metadata.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

_ChartMetadata _$ChartMetadataFromJson(Map json) => _ChartMetadata(
  chartName: _parseChartNameFromJson(json['chartName']),
  collaboratorLabels: json['collaboratorLabels'] == null
      ? const <String, String>{}
      : _parseCollaboratorLabelsFromJson(json['collaboratorLabels']),
);

Map<String, dynamic> _$ChartMetadataToJson(_ChartMetadata instance) =>
    <String, dynamic>{
      'chartName': instance.chartName,
      'collaboratorLabels': instance.collaboratorLabels,
    };
