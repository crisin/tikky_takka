import 'dart:convert';

import '../domain/json_utils.dart';

/// The kinds of records a shared set exchanges.
///
/// Plain strings, not an enum: a record of a kind this version does not
/// know (a later version may share tracks) is skipped, never an error.
abstract final class SyncKind {
  /// The shared set itself: its name.
  static const set = 'set';
  static const person = 'person';

  /// A thing ("Sache", `Substance`).
  static const thing = 'thing';

  /// One place on the board of the set, see [sceneItemId].
  static const scene = 'scene';
  static const entry = 'entry';

  static const all = {set, person, thing, scene, entry};
}

/// Id of the scene record of [refId] (a person or a thing) in a set.
String sceneItemId(String refId, {required bool person}) =>
    '${person ? 'p' : 't'}:$refId';

/// The person or thing a scene record is about, or `null` when [id] is not
/// a scene record id.
({String refId, bool person})? parseSceneItemId(String id) {
  if (id.length < 3 || id[1] != ':') return null;
  return switch (id[0]) {
    'p' => (refId: id.substring(2), person: true),
    't' => (refId: id.substring(2), person: false),
    _ => null,
  };
}

/// The whole state of one thing of a shared set at one instant.
///
/// Devices never exchange changes, only states: the same record may arrive
/// any number of times and in any order (see `syncCompare`). A deleted
/// thing is a record too ([deleted]), not an absence.
final class SyncRecord {
  const SyncRecord({
    required this.kind,
    required this.id,
    required this.updatedAt,
    this.device = '',
    this.deleted = false,
    this.data = const {},
  });

  factory SyncRecord.fromJson(JsonMap json) => SyncRecord(
    kind: jsonString(json['kind'], ''),
    id: jsonString(json['id'], ''),
    updatedAt: jsonInt(json['updatedAt'], 0),
    device: jsonString(json['device'], ''),
    deleted: jsonBool(json['deleted'], false),
    data: jsonMap(json['data']),
  );

  /// Version of the record format.
  static const int version = 1;

  /// One of [SyncKind].
  final String kind;
  final String id;

  /// When this state was written (UTC milliseconds, clock of the writing
  /// device). The newer state wins.
  final int updatedAt;

  /// The device that wrote this state. Information only; it does not
  /// decide anything.
  final String device;
  final bool deleted;

  /// The content; empty when [deleted].
  final JsonMap data;

  /// Identity of the record inside its set.
  String get key => '$kind:$id';

  /// [data] with sorted keys: equal content gives the same string on
  /// every device.
  String get canonicalData => canonicalJson(data);

  JsonMap toJson() => {
    'v': version,
    'kind': kind,
    'id': id,
    'updatedAt': updatedAt,
    'device': device,
    'deleted': deleted,
    'data': data,
  };

  @override
  bool operator ==(Object other) =>
      other is SyncRecord &&
      other.kind == kind &&
      other.id == id &&
      other.updatedAt == updatedAt &&
      other.device == device &&
      other.deleted == deleted &&
      other.canonicalData == canonicalData;

  @override
  int get hashCode => Object.hash(kind, id, updatedAt, deleted);

  @override
  String toString() =>
      'SyncRecord($key @$updatedAt${deleted ? ' deleted' : ''})';
}

/// [value] as JSON with the keys of every object sorted.
String canonicalJson(Object? value) => jsonEncode(_sorted(value));

Object? _sorted(Object? value) {
  if (value is Map) {
    final keys = [for (final k in value.keys) '$k']..sort();
    return {for (final k in keys) k: _sorted(value[k])};
  }
  if (value is List) return [for (final v in value) _sorted(v)];
  return value;
}
