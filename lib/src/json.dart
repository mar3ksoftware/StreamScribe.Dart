// JSON projection of models (mirrors ScribeJson in .NET): member
// names become property names in declaration order; when-gated
// members are omitted when false; optional members are omitted when
// equal to the type default and default when absent; unknown/missing
// properties are lenient (JSON is self-describing). Unions are
// {"tag": "<CaseName>", "value": {...}}; bytes are base64; enums are
// numbers; guid/datetime/timespan/datetimeoffset/char are strings;
// non-finite floats and converter members throw [ScribeFormatError].
// Dart values: datetime is a UTC [DateTime], datetimeoffset a
// [ScribeDateTimeOffset] (clock-tick semantics), decimal a
// [ScribeDecimal], guid a [ScribeGuid], timespan int ticks.

import 'dart:convert';
import 'dart:typed_data' hide Endian;

import 'decimal.dart';
import 'errors.dart';
import 'guid.dart';
import 'layout.dart';
import 'primitives.dart';
import 'times.dart';
import 'types.dart';
import 'when.dart';

List<FieldDef> _sortedFields(ModelDef model) {
  final sorted = [...model.fields];
  sorted.sort((a, b) {
    if (a.order != b.order) return a.order - b.order;
    return (a.bitOffset ?? 0) - (b.bitOffset ?? 0);
  });
  return sorted;
}

String _shortName(String fullName) {
  final dot = fullName.lastIndexOf('.');
  return dot >= 0 ? fullName.substring(dot + 1) : fullName;
}

void _throwIfConverter(TypeOptions t, FieldDef? field, String label) {
  if (t.converter != null || field?.converterName != null || t.type == 'custom') {
    throw ScribeFormatError(
        "Member '$label' uses a converter, which JSON serialization does not support.");
  }
}

ScribeFormatError _nullMember(String label) =>
    ScribeFormatError("Member '$label' is null.");

bool _isDefaultValue(Object? value, TypeOptions t) {
  final fallback = defaultValueFor(t);
  if (value == null) return fallback == null;
  // defaultValueFor returns null only for custom (handled earlier).
  if (t.type == 'bytes') {
    final bytes =
        value is Uint8List ? value : Uint8List.fromList((value as List).cast<int>());
    return bytes.isEmpty;
  }
  if (t.type == 'array') return value is List && value.isEmpty;
  if (t.type == 'datetime') {
    return value is DateTime &&
        fallback is DateTime &&
        value.millisecondsSinceEpoch == fallback.millisecondsSinceEpoch;
  }
  if (t.type == 'datetimeoffset') {
    return value is ScribeDateTimeOffset &&
        fallback is ScribeDateTimeOffset &&
        value.ticks == fallback.ticks &&
        value.offsetMinutes == fallback.offsetMinutes;
  }
  if (value is BigInt && fallback is BigInt) return value == fallback;
  if (value is ScribeDecimal && fallback is ScribeDecimal) {
    return value == fallback;
  }
  if (value is ScribeGuid && fallback is ScribeGuid) return value == fallback;
  return value == fallback;
}

// ---------------------------------------------------------------------------
// Scalar conversions to/from JSON shapes
// ---------------------------------------------------------------------------

Object? _writeScalarJson(TypeOptions t, Object? value, String label) {
  final scalar = underlyingOf(t);
  final v = value ?? defaultValueFor(t);
  if (v == null) throw _nullMember(label);

  switch (scalar) {
    case 'bool':
      if (v is! bool) {
        throw ScribeFormatError("Member '$label' must be a boolean.");
      }
      return v;
    case 'byte':
    case 'sbyte':
    case 'int16':
    case 'uint16':
    case 'int32':
    case 'uint32':
      if (v is BigInt) {
        if (v > BigInt.from(9223372036854775807) ||
            v < -(BigInt.one << 63)) {
          throw ScribeFormatError(
              "Member '$label' exceeds the safe integer range for JSON.");
        }
        return v.toInt();
      }
      if (v is num && v.isFinite) return v;
      throw ScribeFormatError("Member '$label' must be a finite number.");
    case 'int64':
    case 'uint64':
      final int b;
      if (v is int) {
        b = v;
      } else if (v is BigInt) {
        if (v > BigInt.from(9223372036854775807) ||
            v < -(BigInt.one << 63)) {
          throw ScribeFormatError(
              "Member '$label' exceeds the safe integer range for JSON.");
        }
        b = v.toInt();
      } else if (v is double && v == v.truncateToDouble() && v.isFinite) {
        b = v.toInt();
      } else {
        throw ScribeFormatError("Member '$label' must be an integer.");
      }
      return b;
    case 'float16':
    case 'float32':
    case 'float64':
      final double n;
      if (v is num) {
        n = v.toDouble();
      } else if (v is BigInt) {
        n = v.toDouble();
      } else {
        throw ScribeFormatError("Member '$label' must be a finite number.");
      }
      if (!n.isFinite) {
        throw ScribeFormatError(
            "Member '$label' has a non-finite floating-point value, which JSON cannot represent.");
      }
      return n;
    case 'char':
      final s = v is String
          ? v
          : String.fromCharCode((v is num ? v.toInt() : 0) & 0xffff);
      if (s.length != 1) {
        throw ScribeFormatError(
            "Member '$label' must be a single-character string.");
      }
      return s;
    case 'guid':
      return guidFromBytes(
          v is ScribeGuid ? v.bytes : guidToBytes(v.toString()));
    case 'datetime':
      final DateTime d;
      if (v is DateTime) {
        d = v;
      } else if (v is num) {
        d = DateTime.fromMillisecondsSinceEpoch(v.toInt(), isUtc: true);
      } else {
        throw ScribeFormatError("Member '$label' must be a DateTime.");
      }
      return formatDateTimeIsoUtc(d);
    case 'timespan':
      final ticks = v is BigInt
          ? v.toInt()
          : v is int
              ? v
              : v is num
                  ? v.toInt()
                  : null;
      if (ticks == null) {
        throw ScribeFormatError("Member '$label' must be an integer.");
      }
      return formatTimeSpanTicks(ticks);
    case 'datetimeoffset':
      if (v is! ScribeDateTimeOffset) {
        throw ScribeFormatError(
            "Member '$label' must be a ScribeDateTimeOffset value.");
      }
      return formatDateTimeOffsetJson(v);
    case 'decimal':
      final double n;
      if (v is ScribeDecimal) {
        n = double.tryParse(v.toString()) ?? double.nan;
      } else if (v is num) {
        n = v.toDouble();
      } else {
        n = double.tryParse(v.toString()) ?? double.nan;
      }
      if (!n.isFinite) {
        throw ScribeFormatError("Member '$label' must be a finite decimal.");
      }
      return n;
    default:
      throw ScribeFormatError(
          "Member '$label' has unsupported type '$scalar'.");
  }
}

Object? _readScalarJson(TypeOptions t, Object? json, String label) {
  final scalar = underlyingOf(t);
  switch (scalar) {
    case 'bool':
      if (json is! bool) {
        throw ScribeFormatError("Member '$label' must be a JSON boolean.");
      }
      return json;
    case 'int64':
    case 'uint64':
      if (json is int) {
        return scalar == 'uint64' && json < 0 ? BigInt.from(json) & ((BigInt.one << 64) - BigInt.one) : json;
      }
      if (json is double && json == json.truncateToDouble()) {
        return json.toInt();
      }
      throw ScribeFormatError("Member '$label' must be an integer.");
    case 'timespan':
      if (json is! String) {
        throw ScribeFormatError("Member '$label' must be a TimeSpan string.");
      }
      return parseTimeSpanText(json, label);
    case 'byte':
    case 'sbyte':
    case 'int16':
    case 'uint16':
    case 'int32':
    case 'uint32':
      if (json is int) return json;
      if (json is double && json == json.truncateToDouble()) {
        return json.toInt();
      }
      throw ScribeFormatError("Member '$label' must be an integer.");
    case 'float16':
    case 'float32':
    case 'float64':
      if (json is! num) {
        throw ScribeFormatError("Member '$label' must be a JSON number.");
      }
      return json.toDouble();
    case 'char':
      if (json is! String || json.length != 1) {
        throw ScribeFormatError(
            "Member '$label' must be a single-character string.");
      }
      return json;
    case 'guid':
      if (json is! String) {
        throw ScribeFormatError("Member '$label' must be a GUID string.");
      }
      return ScribeGuid(guidToBytes(json));
    case 'datetime':
      if (json is! String) {
        throw ScribeFormatError(
            "Member '$label' must be an ISO 8601 date-time string.");
      }
      final d = DateTime.tryParse(json);
      if (d == null) {
        throw ScribeFormatError(
            "Member '$label' must be an ISO 8601 date-time string.");
      }
      return d.toUtc();
    case 'datetimeoffset':
      if (json is! String) {
        throw ScribeFormatError(
            "Member '$label' must be an ISO 8601 date-time string.");
      }
      return parseDateTimeOffsetText(json, label);
    case 'decimal':
      if (json is! num || !json.isFinite) {
        throw ScribeFormatError(
            "Member '$label' must be a JSON number in decimal range.");
      }
      try {
        return parseDecimalJsonNumber(json);
      } on ScribeFormatError {
        throw ScribeFormatError(
            "Member '$label' must be a JSON number in decimal range.");
      }
    default:
      throw ScribeFormatError(
          "Member '$label' has unsupported type '$scalar'.");
  }
}

/// Parses a JSON number (int/double as decoded by dart:convert) into a
/// [ScribeDecimal] via its plain string form.
ScribeDecimal parseDecimalJsonNumber(num json) {
  if (json is int) return ScribeDecimal.parse(json.toString());
  var text = json.toString();
  if (text.contains('e') || text.contains('E')) {
    text = json.toStringAsFixed(20).replaceAll(RegExp(r'0+$'), '');
    if (text.endsWith('.')) text = text.substring(0, text.length - 1);
  }
  return ScribeDecimal.parse(text);
}

// ---------------------------------------------------------------------------
// Model walk (write)
// ---------------------------------------------------------------------------

Object? _writeValue(TypeOptions t, Object? value, String label) {
  _throwIfConverter(t, t is FieldDef ? t : null, label);
  final v = value ?? defaultValueFor(t);

  switch (t.type) {
    case 'string':
      if (v == null) throw _nullMember(label);
      return v.toString();
    case 'bytes':
      if (v == null) throw _nullMember(label);
      return bytesToBase64(
          v is Uint8List ? v : Uint8List.fromList((v as List).cast<int>()));
    case 'array':
      if (v == null) throw _nullMember(label);
      if (v is! List) {
        throw ScribeFormatError("Member '$label' must be an array.");
      }
      return [for (final item in v) _writeElement(t.element!, item, label)];
    case 'model':
      if (v is! Map) {
        throw ScribeFormatError(
            "Member '$label' is null. Nested model members must be non-null when serializing to JSON.");
      }
      return _writeModelObject(t.model!, v.cast<String, Object?>());
    case 'union':
      if (v == null) {
        throw ScribeFormatError(
            "Member '$label' is null. Nested model members must be non-null when serializing to JSON.");
      }
      return _writeUnionObject(t.union!, v, label);
    case 'custom':
      throw ScribeFormatError(
          "Member '$label' uses a converter, which JSON serialization does not support.");
    default:
      return _writeScalarJson(t, v, label);
  }
}

Object? _writeElement(TypeOptions t, Object? value, String label) {
  _throwIfConverter(t, null, label);
  switch (t.type) {
    case 'string':
      if (value == null) throw _nullMember(label);
      return value.toString();
    case 'bytes':
      if (value == null) throw _nullMember(label);
      return bytesToBase64(value is Uint8List
          ? value
          : Uint8List.fromList((value as List).cast<int>()));
    case 'model':
      if (value is! Map) throw _nullMember(label);
      return _writeModelObject(t.model!, value.cast<String, Object?>());
    case 'union':
      if (value == null) throw _nullMember(label);
      return _writeUnionObject(t.union!, value, label);
    case 'array':
      if (value == null) throw _nullMember(label);
      if (value is! List) {
        throw ScribeFormatError("Member '$label' must be an array.");
      }
      return [
        for (final item in value) _writeElement(t.element!, item, label)
      ];
    case 'custom':
      throw ScribeFormatError(
          "Member '$label' uses a converter, which JSON serialization does not support.");
    default:
      return _writeScalarJson(t, value, label);
  }
}

Map<String, Object?> _writeModelObject(
    ModelDef model, Map<String, Object?> value) {
  final out = <String, Object?>{};
  for (final field in _sortedFields(model)) {
    _throwIfConverter(field, field, '${model.name}.${field.name}');
    if (field.when != null &&
        !evaluateWhen(getWhen(field, model), value)) {
      continue;
    }
    final raw = value[field.name];
    if (field.optional && _isDefaultValue(raw, field)) continue;
    out[field.name] = _writeValue(field, raw, '${model.name}.${field.name}');
  }
  return out;
}

({int tag, Map<String, Object?> value}) _unionParts(Object value, String label) {
  if (value is UnionValue) return (tag: value.tag, value: value.value);
  if (value is Map && value['tag'] is int) {
    final inner = value['value'];
    return (
      tag: value['tag'] as int,
      value: inner is Map ? inner.cast<String, Object?>() : <String, Object?>{}
    );
  }
  throw ScribeFormatError("Member '$label' is null. Nested model members must be non-null when serializing to JSON.");
}

Map<String, Object?> _writeUnionObject(UnionDef union, Object value, String label) {
  final parts = _unionParts(value, label);
  final caseModel = union.cases[parts.tag];
  if (caseModel == null) {
    throw ScribeFormatError(
        "Member '$label' has unknown union tag ${parts.tag} for union '${union.name}'.");
  }
  return {
    'tag': _shortName(caseModel.name),
    'value': _writeModelObject(caseModel, parts.value),
  };
}

// ---------------------------------------------------------------------------
// Model walk (read)
// ---------------------------------------------------------------------------

bool _isReferenceType(TypeOptions t) =>
    t.type == 'string' ||
    t.type == 'bytes' ||
    t.type == 'array' ||
    t.type == 'model' ||
    t.type == 'union';

Object? _readValue(TypeOptions t, Object? json, String label) {
  _throwIfConverter(t, t is FieldDef ? t : null, label);
  if (json == null) {
    if (_isReferenceType(t)) return null;
    throw ScribeFormatError("Member '$label' must not be null.");
  }
  switch (t.type) {
    case 'string':
      if (json is! String) {
        throw ScribeFormatError("Member '$label' must be a string.");
      }
      return json;
    case 'bytes':
      if (json is! String) {
        throw ScribeFormatError("Member '$label' must be a base64 string.");
      }
      return base64ToBytes(json, label);
    case 'array':
      if (json is! List) {
        throw ScribeFormatError("Member '$label' must be a JSON array.");
      }
      return [for (final item in json) _readElement(t.element!, item, label)];
    case 'model':
      return _readModelObject(t.model!, _asJsonObject(json, label));
    case 'union':
      return _readUnionObject(t.union!, _asJsonObject(json, label), label);
    case 'custom':
      throw ScribeFormatError(
          "Member '$label' uses a converter, which JSON serialization does not support.");
    default:
      return _readScalarJson(t, json, label);
  }
}

Object? _readElement(TypeOptions t, Object? json, String label) {
  _throwIfConverter(t, null, label);
  if (json == null) {
    if (_isReferenceType(t)) return null;
    throw ScribeFormatError("Member '$label' must not be null.");
  }
  switch (t.type) {
    case 'string':
      if (json is! String) {
        throw ScribeFormatError("Member '$label' must be a string.");
      }
      return json;
    case 'bytes':
      if (json is! String) {
        throw ScribeFormatError("Member '$label' must be a base64 string.");
      }
      return base64ToBytes(json, label);
    case 'model':
      return _readModelObject(t.model!, _asJsonObject(json, label));
    case 'union':
      return _readUnionObject(t.union!, _asJsonObject(json, label), label);
    case 'array':
      if (json is! List) {
        throw ScribeFormatError("Member '$label' must be a JSON array.");
      }
      return [for (final item in json) _readElement(t.element!, item, label)];
    case 'custom':
      throw ScribeFormatError(
          "Member '$label' uses a converter, which JSON serialization does not support.");
    default:
      return _readScalarJson(t, json, label);
  }
}

Map<String, Object?> _asJsonObject(Object? json, String label) {
  if (json is! Map) {
    throw ScribeFormatError("Member '$label' must be a JSON object.");
  }
  return json.cast<String, Object?>();
}

Map<String, Object?> _readModelObject(
    ModelDef model, Map<String, Object?> json) {
  final out = <String, Object?>{};
  for (final field in _sortedFields(model)) {
    _throwIfConverter(field, field, '${model.name}.${field.name}');
    out[field.name] = defaultValueFor(field);
  }
  for (final field in _sortedFields(model)) {
    if (!json.containsKey(field.name)) continue;
    out[field.name] =
        _readValue(field, json[field.name], '${model.name}.${field.name}');
  }
  return out;
}

UnionValue _readUnionObject(
    UnionDef union, Map<String, Object?> json, String label) {
  final tag = json['tag'];
  if (tag is! String) {
    throw ScribeFormatError('Union \'$label\' is missing its "tag" property.');
  }
  int? matchTag;
  ModelDef? caseModel;
  union.cases.forEach((key, model) {
    if (matchTag == null && _shortName(model.name) == tag) {
      matchTag = key;
      caseModel = model;
    }
  });
  if (caseModel == null || matchTag == null) {
    throw ScribeFormatError("Unknown union case '$tag' for '${union.name}'.");
  }
  if (!json.containsKey('value')) {
    throw ScribeFormatError('Union case \'$tag\' is missing its "value" property.');
  }
  return UnionValue(
      tag: matchTag!,
      value: _readModelObject(caseModel!, _asJsonObject(json['value'], label)));
}

// ---------------------------------------------------------------------------
// Base64 helpers and public API
// ---------------------------------------------------------------------------

/// Encodes bytes as base64.
String bytesToBase64(Uint8List bytes) => base64Encode(bytes);

/// Decodes a base64 string, throwing [ScribeFormatError] on malformed
/// input.
Uint8List base64ToBytes(String text, String label) {
  final clean = text.replaceAll(RegExp(r'[^A-Za-z0-9+/=]'), '');
  if (clean.length % 4 != 0 || !RegExp(r'^[A-Za-z0-9+/]*={0,2}$').hasMatch(clean)) {
    throw ScribeFormatError("Member '$label' must be a base64 string.");
  }
  try {
    return Uint8List.fromList(base64Decode(clean));
  } catch (_) {
    throw ScribeFormatError("Member '$label' must be a base64 string.");
  }
}

/// Options for [serializeJson].
class JsonSerializeOptions {
  /// Creates JSON serialize options.
  const JsonSerializeOptions({this.indented = false});

  /// Pretty-print with two-space indentation when true.
  final bool indented;
}

/// Serializes a model value to JSON text. [model] may be a
/// [ModelDef] or a [UnionDef] root.
String serializeJson(PlanLike model, Map<String, Object?> value,
    [JsonSerializeOptions? options]) {
  final Object? projected;
  if (model is UnionDef) {
    projected = _writeUnionObject(model, value, model.name);
  } else {
    projected = _writeModelObject(model as ModelDef, value);
  }
  return _encodeJson(projected, options);
}

/// Serializes a union value to JSON text.
String serializeJsonUnion(UnionDef union, Object value,
    [JsonSerializeOptions? options]) {
  final projected = _writeUnionObject(union, value, union.name);
  return _encodeJson(projected, options);
}

String _encodeJson(Object? projected, JsonSerializeOptions? options) {
  if (options?.indented ?? false) {
    return const JsonEncoder.withIndent('  ').convert(projected);
  }
  return const JsonEncoder().convert(projected);
}

/// Deserializes JSON text (or UTF-8 bytes) into a model value.
/// Literal `null` JSON yields null. Unknown properties are ignored;
/// missing properties keep type defaults.
Object? deserializeJson(PlanLike model, Object json) {
  final String text;
  if (json is String) {
    text = json;
  } else if (json is Uint8List) {
    text = utf8.decode(json);
  } else {
    throw ArgumentError('json must be a String or Uint8List.');
  }
  Object? parsed;
  try {
    parsed = jsonDecode(text);
  } catch (ex) {
    throw ScribeFormatError('Invalid JSON: $ex');
  }
  if (parsed == null) return null;
  if (model is UnionDef) {
    return _readUnionObject(model, _asJsonObject(parsed, model.name), model.name);
  }
  return _readModelObject(model as ModelDef, _asJsonObject(parsed, planName(model)));
}

/// Deserializes JSON text into a union value.
UnionValue deserializeJsonUnion(UnionDef union, Object json) {
  final result = deserializeJson(union, json);
  return result as UnionValue;
}
