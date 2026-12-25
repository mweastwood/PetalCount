// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint, type=warning, deprecated_member_use, deprecated_member_use_from_same_package
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'chart_metadata.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// dart format off
T _$identity<T>(T value) => value;

/// @nodoc
mixin _$ChartMetadata {

@JsonKey(fromJson: _parseChartNameFromJson) String? get chartName;@JsonKey(fromJson: _parseCollaboratorLabelsFromJson) Map<String, String> get collaboratorLabels;
/// Create a copy of ChartMetadata
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ChartMetadataCopyWith<ChartMetadata> get copyWith => _$ChartMetadataCopyWithImpl<ChartMetadata>(this as ChartMetadata, _$identity);

  /// Serializes this ChartMetadata to a JSON map.
  Map<String, dynamic> toJson();


@override
bool operator ==(Object other) {
  final _this = this as ChartMetadata;
  return identical(this, other) || (other.runtimeType == runtimeType&&other is ChartMetadata&&(identical(other.chartName, _this.chartName) || other.chartName == _this.chartName)&&const DeepCollectionEquality().equals(other.collaboratorLabels, _this.collaboratorLabels));
}

@JsonKey(includeFromJson: false, includeToJson: false)
@override
int get hashCode {
  final _this = this as ChartMetadata;
  return Object.hash(runtimeType,_this.chartName,const DeepCollectionEquality().hash(_this.collaboratorLabels));
}

@override
String toString() {
  final _this = this as ChartMetadata;
  return 'ChartMetadata(chartName: ${_this.chartName}, collaboratorLabels: ${_this.collaboratorLabels})';
}


}

/// @nodoc
abstract mixin class $ChartMetadataCopyWith<$Res>  {
  factory $ChartMetadataCopyWith(ChartMetadata value, $Res Function(ChartMetadata) _then) = _$ChartMetadataCopyWithImpl;
@useResult
$Res call({
@JsonKey(fromJson: _parseChartNameFromJson) String? chartName,@JsonKey(fromJson: _parseCollaboratorLabelsFromJson) Map<String, String> collaboratorLabels
});




}
/// @nodoc
class _$ChartMetadataCopyWithImpl<$Res>
    implements $ChartMetadataCopyWith<$Res> {
  _$ChartMetadataCopyWithImpl(this._self, this._then);

  final ChartMetadata _self;
  final $Res Function(ChartMetadata) _then;

/// Create a copy of ChartMetadata
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') @override $Res call({Object? chartName = freezed,Object? collaboratorLabels = null,}) {
  return _then(ChartMetadata(
chartName: freezed == chartName ? _self.chartName : chartName // ignore: cast_nullable_to_non_nullable
as String?,collaboratorLabels: null == collaboratorLabels ? _self.collaboratorLabels : collaboratorLabels // ignore: cast_nullable_to_non_nullable
as Map<String, String>,
  ));
}

}


/// Adds pattern-matching-related methods to [ChartMetadata].
extension ChartMetadataPatterns on ChartMetadata {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>(TResult Function( _ChartMetadata value)?  $default,{required TResult orElse(),}){
final _that = this;
switch (_that) {
case _ChartMetadata() when $default != null:
return $default(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>(TResult Function( _ChartMetadata value)  $default,){
final _that = this;
switch (_that) {
case _ChartMetadata():
return $default(_that);case _:
  throw StateError('Unexpected subclass');

}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>(TResult? Function( _ChartMetadata value)?  $default,){
final _that = this;
switch (_that) {
case _ChartMetadata() when $default != null:
return $default(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>(TResult Function(@JsonKey(fromJson: _parseChartNameFromJson)  String? chartName, @JsonKey(fromJson: _parseCollaboratorLabelsFromJson)  Map<String, String> collaboratorLabels)?  $default,{required TResult orElse(),}) {final _that = this;
switch (_that) {
case _ChartMetadata() when $default != null:
return $default(_that.chartName,_that.collaboratorLabels);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>(TResult Function(@JsonKey(fromJson: _parseChartNameFromJson)  String? chartName, @JsonKey(fromJson: _parseCollaboratorLabelsFromJson)  Map<String, String> collaboratorLabels)  $default,) {final _that = this;
switch (_that) {
case _ChartMetadata():
return $default(_that.chartName,_that.collaboratorLabels);case _:
  throw StateError('Unexpected subclass');

}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>(TResult? Function(@JsonKey(fromJson: _parseChartNameFromJson)  String? chartName, @JsonKey(fromJson: _parseCollaboratorLabelsFromJson)  Map<String, String> collaboratorLabels)?  $default,) {final _that = this;
switch (_that) {
case _ChartMetadata() when $default != null:
return $default(_that.chartName,_that.collaboratorLabels);case _:
  return null;

}
}

}

/// @nodoc
@JsonSerializable()

class _ChartMetadata extends ChartMetadata {
  const _ChartMetadata({@JsonKey(fromJson: _parseChartNameFromJson) this.chartName, @JsonKey(fromJson: _parseCollaboratorLabelsFromJson)  Map<String, String> collaboratorLabels = const <String, String>{}}): _collaboratorLabels = collaboratorLabels,super._();
  factory _ChartMetadata.fromJson(Map<String, dynamic> json) => _$ChartMetadataFromJson(json);

@override@JsonKey(fromJson: _parseChartNameFromJson) final  String? chartName;
 final  Map<String, String> _collaboratorLabels;
@override@JsonKey(fromJson: _parseCollaboratorLabelsFromJson) Map<String, String> get collaboratorLabels {
  if (_collaboratorLabels is EqualUnmodifiableMapView) return _collaboratorLabels;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableMapView(_collaboratorLabels);
}


/// Create a copy of ChartMetadata
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
_$ChartMetadataCopyWith<_ChartMetadata> get copyWith => __$ChartMetadataCopyWithImpl<_ChartMetadata>(this, _$identity);

@override
Map<String, dynamic> toJson() {
  return _$ChartMetadataToJson(this, );
}

@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is _ChartMetadata&&(identical(other.chartName, chartName) || other.chartName == chartName)&&const DeepCollectionEquality().equals(other.collaboratorLabels, _collaboratorLabels));
}

@JsonKey(includeFromJson: false, includeToJson: false)
@override
int get hashCode {
    return Object.hash(runtimeType,chartName,const DeepCollectionEquality().hash(_collaboratorLabels));
}

@override
String toString() {
    return 'ChartMetadata(chartName: $chartName, collaboratorLabels: $collaboratorLabels)';
}


}

/// @nodoc
abstract mixin class _$ChartMetadataCopyWith<$Res> implements $ChartMetadataCopyWith<$Res> {
  factory _$ChartMetadataCopyWith(_ChartMetadata value, $Res Function(_ChartMetadata) _then) = __$ChartMetadataCopyWithImpl;
@override @useResult
$Res call({
@JsonKey(fromJson: _parseChartNameFromJson) String? chartName,@JsonKey(fromJson: _parseCollaboratorLabelsFromJson) Map<String, String> collaboratorLabels
});




}
/// @nodoc
class __$ChartMetadataCopyWithImpl<$Res>
    implements _$ChartMetadataCopyWith<$Res> {
  __$ChartMetadataCopyWithImpl(this._self, this._then);

  final _ChartMetadata _self;
  final $Res Function(_ChartMetadata) _then;

/// Create a copy of ChartMetadata
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? chartName = freezed,Object? collaboratorLabels = null,}) {
  return _then(_ChartMetadata(
chartName: freezed == chartName ? _self.chartName : chartName // ignore: cast_nullable_to_non_nullable
as String?,collaboratorLabels: null == collaboratorLabels ? _self._collaboratorLabels : collaboratorLabels // ignore: cast_nullable_to_non_nullable
as Map<String, String>,
  ));
}


}

// dart format on
