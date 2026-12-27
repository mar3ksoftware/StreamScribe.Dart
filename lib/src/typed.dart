// Typed-value codec: strings/blobs framing, collections, nested models,
// unions and custom converters (WIRE-SPEC sections 4-5, 7, 9, 11). Nested
// model traversal is delegated back to the model engine via [ModelHooks].

import 'dart:typed_data';

import 'converters.dart';
import 'errors.dart';
import 'primitives.dart';
import 'reader.dart';
import 'text.dart';
import 'types.dart';
import 'writer.dart';

/// Defaults a member inherits when it does not specify its own: byte
/// order and string/bytes/collection length prefix.
class TypedEnv {
  /// Creates a typed environment.
  const TypedEnv({required this.endian, required this.prefix});

  /// Effective byte order.
  final Endian endian;

  /// Effective length prefix.
  final LengthPrefixName prefix;
}

Uint8List _asBytes(Object? value, String label) {
  if (value == null) return Uint8List(0);
  if (value is Uint8List) return value;
  if (value is List) return Uint8List.fromList(value.cast<int>());
  throw ScribeFormatError(
      '$label expects a Uint8Array, got ${value.runtimeType}.');
}

/// Extracts the tag from a union value ([UnionValue] or a
/// `{tag, value}` map).
int unionTagOf(Object? value, String label) {
  if (value is UnionValue) return value.tag;
  if (value is Map && value['tag'] is int) return value['tag'] as int;
  throw ScribeFormatError('$label expects a union value { tag, value }.');
}

/// Extracts the payload row from a union value.
Map<String, Object?> unionRowOf(Object? value) {
  if (value is UnionValue) return value.value;
  if (value is Map) {
    final inner = value['value'];
    if (inner is Map) return inner.cast<String, Object?>();
    return <String, Object?>{};
  }
  return <String, Object?>{};
}

ScribeConverter? _converterOf(
    TypeOptions t, FieldDef? field, String label) {
  if (t.converter != null) return t.converter;
  if (field?.converterName != null) {
    return resolveNamedConverter(field!.converterName!, t.type, field.name);
  }
  return null;
}

/// Writes one typed value (scalar, string, bytes, array, model, union,
/// or custom-converted) according to its type options.
void writeTyped(WireWriter writer, TypeOptions t, Object? value,
    TypedEnv env, CodecContext ctx, Map<String, Object?>? owner,
    FieldDef? field, ModelHooks hooks) {
  final endian = t.endian ?? env.endian;
  final label = field != null ? "member '${field.name}'" : 'element';

  final converter = _converterOf(t, field, label);
  if (converter != null) {
    converter.write(writer, value, ConverterContext(endian: endian, options: ctx.options));
    return;
  }

  switch (t.type) {
    case 'string':
      final payload = encodeText(
          value == null ? '' : value.toString(),
          t.textEncoding ?? ScribeTextEncoding.utf8,
          endian);
      _writeFramedPayload(writer, payload, t, env, endian, owner, field, label);
      return;
    case 'bytes':
      _writeFramedPayload(
          writer, _asBytes(value, label), t, env, endian, owner, field, label);
      return;
    case 'array':
      final arr = value == null ? const <Object?>[] : value;
      if (arr is! List) {
        throw ScribeFormatError(
            '$label expects an array, got ${arr.runtimeType}.');
      }
      final element = t.element!;
      final effectivePrefix = t.lengthPrefix ?? env.prefix;
      if (field != null && (field.fixedLength ?? 0) > 0) {
        if (arr.length != field.fixedLength) {
          throw ScribeFormatError(
              '$label expects exactly ${field.fixedLength} elements but has ${arr.length}.');
        }
      } else if (field != null && field.countFrom != null) {
        final expected = _countOf(owner?[field.countFrom]);
        if (expected != arr.length) {
          throw ScribeFormatError(
              "$label CountFrom '${field.countFrom}' is $expected but the array has ${arr.length} element(s).");
        }
      } else {
        writer.writeLengthPrefix(arr.length, effectivePrefix, endian);
      }
      final elemEnv = TypedEnv(endian: endian, prefix: effectivePrefix);
      for (final item in arr) {
        writeTyped(writer, element, item, elemEnv, ctx, null, null, hooks);
      }
      return;
    case 'model':
      if (value is! Map) {
        throw ScribeFormatError('$label expects a nested model object.');
      }
      hooks.writeModel(writer, t.model!, value.cast<String, Object?>(),
          CodecContext(options: ctx.options, depth: ctx.depth + 1));
      return;
    case 'union':
      final tag = unionTagOf(value, label);
      final caseModel = t.union!.cases[tag];
      if (caseModel == null) {
        throw ScribeFormatError(
            "$label: unknown union tag $tag for union '${t.union!.name}'.");
      }
      writer.writeVarUInt32(tag);
      hooks.writeModel(writer, caseModel, unionRowOf(value),
          CodecContext(options: ctx.options, depth: ctx.depth + 1));
      return;
    case 'custom':
      throw ScribeFormatError("$label: type 'custom' needs a converter.");
    default:
      writePrimitive(writer, t, value, endian);
      return;
  }
}

int _countOf(Object? v) {
  if (v is int) return v;
  if (v is BigInt) return v.toInt();
  if (v is num) return v.toInt();
  return 0;
}

void _writeFramedPayload(WireWriter writer, Uint8List payload, TypeOptions t,
    TypedEnv env, Endian endian, Map<String, Object?>? owner,
    FieldDef? field, String label) {
  if (field != null && (field.fixedLength ?? 0) > 0) {
    writer.writeFixedBytes(payload, field.fixedLength!);
    return;
  }
  if (field != null && field.countFrom != null) {
    final expected = _countOf(owner?[field.countFrom]);
    if (expected != payload.length) {
      throw ScribeFormatError(
          "$label CountFrom '${field.countFrom}' is $expected but the payload has ${payload.length} byte(s).");
    }
    writer.writeBytes(payload);
    return;
  }
  final prefix = t.lengthPrefix ?? env.prefix;
  writer.writeLengthPrefix(payload.length, prefix, endian);
  writer.writeBytes(payload);
}

/// Reads one typed value written by [writeTyped].
Object? readTyped(WireReader reader, TypeOptions t, TypedEnv env,
    CodecContext ctx, Map<String, Object?>? owner, FieldDef? field,
    ModelHooks hooks) {
  final endian = t.endian ?? env.endian;
  final label = field != null ? "member '${field.name}'" : 'element';

  final converter = _converterOf(t, field, label);
  if (converter != null) {
    return converter.read(
        reader, ConverterContext(endian: endian, options: ctx.options));
  }

  switch (t.type) {
    case 'string':
      if (field != null && (field.fixedLength ?? 0) > 0) {
        reader.checkLength(field.fixedLength!);
        return decodeFixedText(reader.readFixedBytes(field.fixedLength!),
            t.textEncoding ?? ScribeTextEncoding.utf8, endian);
      }
      final count = _readCount(reader, t, env, endian, owner, field, label);
      return decodeText(reader.readBytesExact(count),
          t.textEncoding ?? ScribeTextEncoding.utf8, endian);
    case 'bytes':
      if (field != null && (field.fixedLength ?? 0) > 0) {
        reader.checkLength(field.fixedLength!);
        return reader.readFixedBytes(field.fixedLength!);
      }
      final count = _readCount(reader, t, env, endian, owner, field, label);
      return reader.readBytesExact(count);
    case 'array':
      final element = t.element!;
      final effectivePrefix = t.lengthPrefix ?? env.prefix;
      final int count;
      if (field != null && (field.fixedLength ?? 0) > 0) {
        count = reader.checkLength(field.fixedLength!);
      } else if (field != null && field.countFrom != null) {
        count = reader.checkLength(_countOf(owner?[field.countFrom]));
      } else {
        count = reader.readLengthPrefix(effectivePrefix, endian);
      }
      final elemEnv = TypedEnv(endian: endian, prefix: effectivePrefix);
      final out = <Object?>[];
      for (var i = 0; i < count; i++) {
        out.add(readTyped(reader, element, elemEnv, ctx, null, null, hooks));
      }
      return out;
    case 'model':
      return hooks.readModel(reader, t.model!,
          CodecContext(options: ctx.options, depth: ctx.depth + 1));
    case 'union':
      final tag = reader.readVarUInt32();
      final caseModel = t.union!.cases[tag];
      if (caseModel == null) {
        throw ScribeFormatError(
            "Unknown union tag $tag for union '${t.union!.name}'.");
      }
      final value = hooks.readModel(reader, caseModel,
          CodecContext(options: ctx.options, depth: ctx.depth + 1));
      return UnionValue(tag: tag, value: value);
    case 'custom':
      throw ScribeFormatError("$label: type 'custom' needs a converter.");
    default:
      return readPrimitive(reader, t, endian);
  }
}

int _readCount(WireReader reader, TypeOptions t, TypedEnv env, Endian endian,
    Map<String, Object?>? owner, FieldDef? field, String label) {
  if (field != null && field.countFrom != null) {
    final raw = owner?[field.countFrom];
    final count = _countOf(raw);
    if (count < 0) {
      throw ScribeFormatError(
          "$label CountFrom '${field.countFrom}' is not a valid count ($raw).");
    }
    return reader.checkLength(count);
  }
  final prefix = t.lengthPrefix ?? env.prefix;
  if (prefix == LengthPrefixName.none) {
    throw ScribeFormatError(
        '$label uses LengthPrefix.None without FixedLength/CountFrom; its length cannot be framed.');
  }
  return reader.readLengthPrefix(prefix, endian);
}
