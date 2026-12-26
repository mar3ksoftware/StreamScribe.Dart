// Model definitions and the serialize/deserialize walk (WIRE-SPEC
// sections 1, 6, 8, 10, 12): fields in ascending order, bit groups,
// When-gated members, trailing Optionals, PadAfter, depth/length caps.

import 'dart:typed_data';

import 'bitfields.dart';
import 'errors.dart';
import 'options.dart';
import 'primitives.dart';
import 'reader.dart';
import 'stream.dart';
import 'typed.dart';
import 'types.dart';
import 'when.dart';
import 'writer.dart';

List<FieldDef> _sortFields(List<FieldDef> fields) {
  final sorted = [...fields];
  sorted.sort((a, b) {
    if (a.order != b.order) return a.order - b.order;
    return (a.bitOffset ?? 0) - (b.bitOffset ?? 0);
  });
  return sorted;
}

List<List<FieldDef>> _groupFields(List<FieldDef> fields) {
  final groups = <List<FieldDef>>[];
  for (final field in fields) {
    if (groups.isNotEmpty &&
        groups.last[0].order == field.order &&
        field.bitWidth != null) {
      groups.last.add(field);
    } else {
      groups.add([field]);
    }
  }
  return groups;
}

/// Validates a model definition (member order, bit groups, When
/// sources and type-specific requirements), sorts its fields, and
/// returns the definition to pass to [serialize]/[deserialize].
ModelDef defineModel(ModelDef def) {
  final fields = _sortFields(def.fields);
  final names = <String>{};
  for (final field in fields) {
    if (!names.add(field.name)) {
      throw ScribeFormatError(
          "Duplicate member name '${field.name}' in model '${def.name}'.");
    }
    _validateTypeReady(field, def.name);
    if (field.when != null) {
      final condition = getWhen(
          field,
          ModelDef(
              name: def.name,
              fields: fields,
              defaultEndian: def.defaultEndian,
              defaultLengthPrefix: def.defaultLengthPrefix));
      FieldDef? source;
      for (final f in fields) {
        if (f.name == condition.source) source = f;
      }
      if (source != null && source.order >= field.order) {
        throw ScribeFormatError(
            "When on member '${field.name}' refers to '${condition.source}', which must have a lower order.");
      }
    }
  }
  for (final group in _groupFields(fields)) {
    final order = group[0].order;
    if (group.length > 1) {
      for (final field in group) {
        if (field.bitWidth == null) {
          throw ScribeFormatError(
              "Order $order in model '${def.name}' mixes bit fields with whole members.");
        }
        validateBitField(field, def.name);
      }
      final endian = resolveEndian(group[0], def);
      for (final field in group) {
        if (resolveEndian(field, def) != endian) {
          throw ScribeFormatError(
              "Bit group at order $order in model '${def.name}' mixes endiannesses.");
        }
      }
    } else if (group[0].bitWidth != null) {
      validateBitField(group[0], def.name);
    }
  }
  final seenOrders = <int>{};
  for (final group in _groupFields(fields)) {
    if (group.length > 1 || group[0].bitWidth != null) continue;
    if (!seenOrders.add(group[0].order)) {
      throw ScribeFormatError(
          "Duplicate order ${group[0].order} in model '${def.name}'.");
    }
  }
  return ModelDef(
      name: def.name,
      fields: fields,
      defaultEndian: def.defaultEndian,
      defaultLengthPrefix: def.defaultLengthPrefix);
}

void _validateTypeReady(TypeOptions t, String label) {
  switch (t.type) {
    case 'model':
      if (t.model == null) {
        throw ScribeFormatError(
            "$label: type 'model' needs a model definition.");
      }
      break;
    case 'union':
      if (t.union == null) {
        throw ScribeFormatError(
            "$label: type 'union' needs a union definition.");
      }
      break;
    case 'enum':
      if (t.enumType == null) {
        throw ScribeFormatError("$label: type 'enum' needs an enumType.");
      }
      break;
    case 'array':
      if (t.element == null) {
        throw ScribeFormatError(
            "$label: type 'array' needs an element type.");
      }
      _validateTypeReady(t.element!, '$label[]');
      break;
    case 'custom':
      if (t.converter == null &&
          !(t is FieldDef && t.converterName != null)) {
        throw ScribeFormatError("$label: type 'custom' needs a converter.");
      }
      break;
    default:
      break;
  }
}

void _writeField(WireWriter writer, FieldDef field,
    Map<String, Object?> value, ModelDef model, CodecContext ctx) {
  if (field.when != null && !evaluateWhen(getWhen(field, model), value)) {
    return;
  }
  final env = TypedEnv(
      endian: resolveEndian(field, model),
      prefix: resolvePrefix(field, model));
  // A MutableStream also implements the writer surface used here via
  // delegation in stream.dart; model writing always goes through a
  // WireWriter (see writeObject).
  writeTyped(writer, field, value[field.name], env, ctx, value, field, _hooks);
  if ((field.padAfter ?? 0) > 0) writer.writePadding(field.padAfter!);
}

/// Writes a whole model value to a writer (depth-checked).
void writeModel(WireWriter writer, ModelDef model,
    Map<String, Object?> value, CodecContext ctx) {
  if (ctx.depth > ctx.options.maxDepth) {
    throw ScribeFormatError(
        "Model '${model.name}' exceeds the maximum nesting depth of ${ctx.options.maxDepth}.");
  }
  for (final group in _groupFields(_sortFields(model.fields))) {
    if (group.length > 1 || group[0].bitWidth != null) {
      writeBitGroup(writer, group, value, model);
    } else {
      _writeField(writer, group[0], value, model, ctx);
    }
  }
}

/// Serializes a value directly into an existing writer instead of
/// allocating bytes. Works with a plain [WireWriter] (append) or a
/// [MutableStream] (cursor-based).
void writeObject(Object writer, ModelDef model, Map<String, Object?> value,
    [ScribeOptions? options]) {
  final ctx = CodecContext(options: resolveOptions(options), depth: 0);
  if (writer is MutableStream) {
    // Route through a scratch writer positioned at the stream cursor:
    // converters observe bytesSoFar() relative to the model start,
    // matching the .NET WriteObject-into-stream behavior for the
    // common append-at-end case.
    final scratch = WireWriter();
    writeModel(scratch, model, value, ctx);
    writer.writeBytes(scratch.toBytes());
    return;
  }
  writeModel(writer as WireWriter, model, value, ctx);
}

/// Serializes a value against a model definition to wire bytes.
Uint8List serialize(ModelDef model, Map<String, Object?> value,
    [ScribeOptions? options]) {
  final writer = WireWriter();
  writeObject(writer, model, value, options);
  return writer.toBytes();
}

/// Exact wire size of a value under a model, in bytes. Note: unlike
/// the .NET counting pass this serializes into a scratch buffer and
/// measures it, so it allocates the payload once.
int serializedSize(ModelDef model, Map<String, Object?> value,
    [ScribeOptions? options]) {
  return serialize(model, value, options).length;
}

/// Reads a whole model value from a reader (depth-checked).
Map<String, Object?> readModel(
    WireReader reader, ModelDef model, CodecContext ctx) {
  if (ctx.depth > ctx.options.maxDepth) {
    throw ScribeFormatError(
        "Model '${model.name}' exceeds the maximum nesting depth of ${ctx.options.maxDepth}.");
  }
  final obj = <String, Object?>{};
  final groups = _groupFields(_sortFields(model.fields));
  outer:
  for (var gi = 0; gi < groups.length; gi++) {
    final group = groups[gi];
    if (group.length > 1 || group[0].bitWidth != null) {
      readBitGroup(reader, group, model, obj);
      continue;
    }
    final field = group[0];
    if (field.when != null && !evaluateWhen(getWhen(field, model), obj)) {
      obj[field.name] = defaultValueFor(field);
      continue;
    }
    if (field.optional && reader.atEnd) {
      // Trailing optionals are absent: fill defaults for this and all
      // later members.
      for (var gj = gi; gj < groups.length; gj++) {
        for (final rest in groups[gj]) {
          obj[rest.name] = defaultValueFor(rest);
        }
      }
      break outer;
    }
    final env = TypedEnv(
        endian: resolveEndian(field, model),
        prefix: resolvePrefix(field, model));
    obj[field.name] =
        readTyped(reader, field, env, ctx, obj, field, _hooks);
    if ((field.padAfter ?? 0) > 0) reader.skip(field.padAfter!);
  }
  return obj;
}

/// Deserializes wire bytes against a model definition.
Map<String, Object?> deserialize(ModelDef model, Uint8List bytes,
    [ScribeOptions? options]) {
  final reader =
      WireReader(bytes, options?.maxArrayLength ?? defaultMaxArrayLength);
  return readObject(reader, model, options);
}

/// Deserializes a value from an existing reader/stream at its current
/// cursor. Length caps are the reader's own; [options] carries the
/// depth/model limits for the walk.
Map<String, Object?> readObject(Object reader, ModelDef model,
    [ScribeOptions? options]) {
  final WireReader wireReader;
  if (reader is MutableStream) {
    wireReader = WireReader(reader.toBytes(), reader.maxArrayLength)
      ..position = reader.position;
    final value =
        readModel(wireReader, model, CodecContext(options: resolveOptions(options), depth: 0));
    reader.position = wireReader.position;
    return value;
  }
  wireReader = reader as WireReader;
  return readModel(wireReader, model,
      CodecContext(options: resolveOptions(options), depth: 0));
}

final ModelHooks _hooks = ModelHooks(
  writeModel: (dynamic writer, ModelDef model, Map<String, Object?> value,
          CodecContext ctx) =>
      writeModel(writer as WireWriter, model, value, ctx),
  readModel: (dynamic reader, ModelDef model, CodecContext ctx) =>
      readModel(reader as WireReader, model, ctx),
);
