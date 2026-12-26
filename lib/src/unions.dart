// Polymorphic unions (WIRE-SPEC section 9): VarUInt32 tag + case
// payload. Serialize and deserialize through the union root, never a
// case type.

import 'dart:typed_data';

import 'errors.dart';
import 'model.dart';
import 'options.dart';
import 'reader.dart';
import 'typed.dart';
import 'types.dart';
import 'writer.dart';

/// Serializes a union value against a [UnionDef]. The value may be a
/// [UnionValue] or a `{tag, value}` map.
Uint8List serializeUnion(UnionDef union, Object value,
    [ScribeOptions? options]) {
  final writer = WireWriter();
  final tag = unionTagOf(value, 'union');
  final caseModel = union.cases[tag];
  if (caseModel == null) {
    throw ScribeFormatError("Unknown union tag $tag for union '${union.name}'.");
  }
  writer.writeVarUInt32(tag);
  writeModel(writer, caseModel, unionRowOf(value),
      CodecContext(options: resolveOptions(options), depth: 1));
  return writer.toBytes();
}

/// Deserializes a union value against a [UnionDef]; returns a
/// [UnionValue].
UnionValue deserializeUnion(UnionDef union, Uint8List bytes,
    [ScribeOptions? options]) {
  final reader =
      WireReader(bytes, options?.maxArrayLength ?? defaultMaxArrayLength);
  final tag = reader.readVarUInt32();
  final caseModel = union.cases[tag];
  if (caseModel == null) {
    throw ScribeFormatError("Unknown union tag $tag for union '${union.name}'.");
  }
  final value = readModel(reader, caseModel,
      CodecContext(options: resolveOptions(options), depth: 1));
  return UnionValue(tag: tag, value: value);
}
