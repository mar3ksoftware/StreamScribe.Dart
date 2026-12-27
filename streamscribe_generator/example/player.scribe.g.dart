// GENERATED CODE - DO NOT MODIFY BY HAND
//
// Expected output of `dart run build_runner build` for player.dart
// (checked in so the example compiles before the first build).
// ignore_for_file: unused_element

part of 'player.dart';

int _scribeInt(Object? v, String n) =>
    v is num ? v.toInt() : throw ScribeFormatError("field '$n': expected int, got $v");
double _scribeDouble(Object? v, String n) =>
    v is num ? v.toDouble() : throw ScribeFormatError("field '$n': expected double, got $v");
bool _scribeBool(Object? v, String n) =>
    v is bool ? v : throw ScribeFormatError("field '$n': expected bool, got $v");
String _scribeString(Object? v, String n) =>
    v is String ? v : throw ScribeFormatError("field '$n': expected String, got $v");
Uint8List _scribeBytes(Object? v, String n) => v is Uint8List
    ? v
    : v is List
        ? Uint8List.fromList(v.cast<int>())
        : throw ScribeFormatError("field '$n': expected bytes, got $v");
BigInt _scribeBigInt(Object? v, String n) => v is BigInt
    ? v
    : v is num
        ? BigInt.from(v.toInt())
        : throw ScribeFormatError("field '$n': expected BigInt, got $v");

EnumDef modeEnumDef() => EnumDef(name: 'Mode', underlying: 'int32', values: <String, int>{'slow': 0, 'fast': 1});

int modeEnumToValue(Mode v) => switch (v) {
  Mode.slow => 0,
  Mode.fast => 1,
};

Mode modeEnumFromValue(Object? v) {
  final __n = _scribeInt(v, 'Mode');
  switch (__n) {
    case 0: return Mode.slow;
    case 1: return Mode.fast;
    default: throw ScribeFormatError('unknown value $__n for enum \'Mode\'');
  }
}

ModelDef playerModelDef() => defineModel(
  ModelDef(name: 'Player', fields: <FieldDef>[FieldDef(name: 'id', order: 0, type: 'uint32'), FieldDef(name: 'name', order: 1, type: 'string'), FieldDef(name: 'score', order: 2, type: 'int32', format: IntFormat.varInt32), FieldDef(name: 'inventory', order: 3, type: 'array', element: TypeOptions(type: 'string')), FieldDef(name: 'mode', order: 4, type: 'enum', enumType: modeEnumDef()), FieldDef(name: 'homeTown', order: 5, type: 'string', when: 'mode == fast', optional: true), FieldDef(name: 'lastSeen', order: 6, type: 'datetime')]),
);

Map<String, Object?> playerToRow(Player v) => <String, Object?>{'id': v.id, 'name': v.name, 'score': v.score, 'inventory': (v.inventory as Iterable).map((__e) => __e).toList(), 'mode': modeEnumToValue(v.mode), 'homeTown': v.homeTown == null ? null : v.homeTown, 'lastSeen': v.lastSeen};

Player playerFromRow(Map<String, Object?> row) => Player(id: _scribeInt(row['id'], 'id'), name: _scribeString(row['name'], 'name'), score: _scribeInt(row['score'], 'score'), inventory: (row['inventory'] as List).map((__e) => _scribeString(__e, 'inventory')).toList(), mode: modeEnumFromValue(row['mode']), homeTown: row['homeTown'] == null ? null : _scribeString(row['homeTown'], 'homeTown'), lastSeen: (row['lastSeen'] as DateTime));

extension PlayerScribe on Player {
  Uint8List toScribeBytes([ScribeOptions? options]) =>
      serialize(playerModelDef(), playerToRow(this), options);
  Player copyWith({int? id, String? name, int? score, List<String>? inventory, Mode? mode, String? homeTown, DateTime? lastSeen}) =>
      Player(id: id ?? this.id, name: name ?? this.name, score: score ?? this.score, inventory: inventory ?? this.inventory, mode: mode ?? this.mode, homeTown: homeTown ?? this.homeTown, lastSeen: lastSeen ?? this.lastSeen);
}

Player playerFromScribeBytes(Uint8List bytes, [ScribeOptions? options]) =>
    playerFromRow(deserialize(playerModelDef(), bytes, options));
