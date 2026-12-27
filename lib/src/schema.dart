// Schema export of a model's JSON projection and annotated model
// definitions (mirrors ScribeSchema in .NET): property names and
// language types, not byte layout. Optional and When-gated members
// are not required / become nullable.

import 'layout.dart';
import 'types.dart';

/// Short type name: the part after the last '.'.
String shortName(String fullName) {
  final dot = fullName.lastIndexOf('.');
  return dot >= 0 ? fullName.substring(dot + 1) : fullName;
}

String _jsonString(String value) =>
    '"${value.replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"';

List<FieldDef> _sortedFields(ModelDef model) {
  final sorted = [...model.fields];
  sorted.sort((a, b) {
    if (a.order != b.order) return a.order - b.order;
    return (a.bitOffset ?? 0) - (b.bitOffset ?? 0);
  });
  return sorted;
}

List<({int tag, ModelDef model})> _sortedCases(UnionDef union) {
  final cases = union.cases.entries
      .map((e) => (tag: e.key, model: e.value))
      .toList();
  cases.sort((a, b) => a.tag - b.tag);
  return cases;
}

ModelDef? _nestedModelOf(TypeOptions t) {
  if (t.type == 'model') return t.model;
  if (t.type == 'array') {
    return _nestedModelOf(t.element ?? const TypeOptions(type: 'int32'));
  }
  return null;
}

// ---------------------------------------------------------------------------
// JSON Schema (compact form, key order matching the .NET exporter).
// ---------------------------------------------------------------------------

List<int> _enumValues(EnumDef enumDef) {
  if (enumDef.values == null) return [];
  final values = enumDef.values!.values.toList()..sort();
  return values;
}

String _primitiveSchema(String type) {
  switch (type) {
    case 'bool':
      return '{"type":"boolean"}';
    case 'char':
      return '{"type":"string"}';
    case 'guid':
      return '{"type":"string","format":"uuid"}';
    case 'datetime':
    case 'datetimeoffset':
      return '{"type":"string","format":"date-time"}';
    case 'timespan':
      return '{"type":"string","format":"duration"}';
    case 'float16':
    case 'float32':
    case 'float64':
    case 'decimal':
      return '{"type":"number"}';
    case 'byte':
    case 'uint16':
    case 'uint32':
    case 'uint64':
      return '{"type":"integer","minimum":0}';
    default:
      return '{"type":"integer"}';
  }
}

String _enumSchema(EnumDef enumDef) {
  final values = _enumValues(enumDef);
  if (values.isEmpty) return '{"type":"integer"}';
  return '{"type":"integer","enum":[${values.join(',')}]}';
}

String _appendTypeSchema(TypeOptions t) {
  switch (t.type) {
    case 'string':
      return '{"type":"string"}';
    case 'bytes':
      return '{"type":"string","contentEncoding":"base64"}';
    case 'array':
      return '{"type":"array","items":${_appendTypeSchema(t.element ?? const TypeOptions(type: 'int32'))}}';
    case 'model':
      return '{"\$ref":"#/\$defs/${t.model != null ? shortName(t.model!.name) : ''}"}';
    case 'union':
      return '{"\$ref":"#/\$defs/${t.union != null ? shortName(t.union!.name) : ''}"}';
    case 'enum':
      return _enumSchema(t.enumType ?? const EnumDef(underlying: 'int32'));
    case 'custom':
      return '{}';
    default:
      return _primitiveSchema(t.type);
  }
}

String _objectSchema(ModelDef model) {
  final fields = _sortedFields(model);
  var out = '"type":"object","properties":{';
  var first = true;
  for (final field in fields) {
    if (!first) out += ',';
    first = false;
    out += '${_jsonString(field.name)}:${_appendTypeSchema(field)}';
  }
  out += '}';
  final required =
      fields.where((f) => !f.optional && f.when == null).map((f) => f.name);
  if (required.isNotEmpty) {
    out += ',"required":[${required.map(_jsonString).join(',')}]';
  }
  return out;
}

Map<String, PlanLike> _collectDefs(PlanLike root) {
  final defs = <String, PlanLike>{};
  late final void Function(ModelDef) visitModel;
  late final void Function(TypeOptions) visitType;
  late final void Function(ModelDef) visitCase;
  visitModel = (model) {
    for (final field in model.fields) {
      visitType(field);
    }
  };
  visitType = (t) {
    if (t.type == 'union' && t.union != null) {
      if (!defs.containsKey(t.union!.name)) defs[t.union!.name] = t.union!;
      for (final c in _sortedCases(t.union!)) {
        visitCase(c.model);
      }
      return;
    }
    final nested = _nestedModelOf(t);
    if (nested != null) visitCase(nested);
  };
  visitCase = (model) {
    if (!defs.containsKey(model.name)) {
      defs[model.name] = model;
      visitModel(model);
    }
  };

  if (root is UnionDef) {
    for (final c in _sortedCases(root)) {
      visitCase(c.model);
    }
  } else {
    visitModel(root as ModelDef);
  }
  return defs;
}

/// JSON Schema (draft 2020-12) of the model's JSON projection,
/// compact form.
String toJsonSchema(PlanLike model) {
  final defs = _collectDefs(model);
  var out = '{"\$schema":"https://json-schema.org/draft/2020-12/schema",'
      '"\$id":"https://streamscribe/${planName(model)}",'
      '"title":${_jsonString(shortName(planName(model)))},';
  if (model is UnionDef) {
    out += '"oneOf":[${_sortedCases(model).map((c) => '{"\$ref":"#/\$defs/${shortName(c.model.name)}"}').join(',')}]';
  } else {
    out += _objectSchema(model as ModelDef);
  }
  if (defs.isNotEmpty) {
    final ordered = defs.values.toList()
      ..sort((a, b) => planName(a).compareTo(planName(b)));
    out += ',"\$defs":{${ordered.map((m) => '${_jsonString(shortName(planName(m)))}:{${m is UnionDef ? '"type":"object","properties":{}' : _objectSchema(m as ModelDef)}}').join(',')}}';
  }
  out += '}';
  return out;
}

// ---------------------------------------------------------------------------
// TypeScript interfaces.
// ---------------------------------------------------------------------------

String _primitiveTsType(String type) {
  switch (type) {
    case 'bool':
      return 'boolean';
    case 'char':
    case 'guid':
    case 'datetime':
    case 'datetimeoffset':
    case 'timespan':
      return 'string';
    case 'int64':
    case 'uint64':
      return 'bigint';
    default:
      return 'number';
  }
}

String _tsTypeOf(TypeOptions t) {
  switch (t.type) {
    case 'string':
      return 'string';
    case 'bytes':
      return 'Uint8Array';
    case 'array':
      return '${_tsTypeOf(t.element ?? const TypeOptions(type: 'int32'))}[]';
    case 'model':
      return t.model != null ? shortName(t.model!.name) : 'unknown';
    case 'union':
      return t.union != null ? shortName(t.union!.name) : 'unknown';
    case 'enum':
      return t.enumType?.name != null ? shortName(t.enumType!.name!) : 'number';
    case 'custom':
      return 'unknown';
    default:
      return _primitiveTsType(t.type);
  }
}

List<PlanLike> _collectOrdered(PlanLike root) {
  final ordered = <PlanLike>[root];
  final seen = <String>{planName(root)};
  late final void Function(ModelDef) visitModel;
  late final void Function(TypeOptions) visitType;
  late final void Function(ModelDef) visitCase;
  visitModel = (model) {
    for (final field in _sortedFields(model)) {
      visitType(field);
    }
  };
  visitType = (t) {
    if (t.type == 'union' && t.union != null) {
      if (!seen.contains(t.union!.name)) {
        seen.add(t.union!.name);
        ordered.add(t.union!);
        for (final c in _sortedCases(t.union!)) {
          visitCase(c.model);
        }
      }
      return;
    }
    final nested = _nestedModelOf(t);
    if (nested != null) visitCase(nested);
  };
  visitCase = (model) {
    if (!seen.contains(model.name)) {
      seen.add(model.name);
      ordered.add(model);
      visitModel(model);
    }
  };

  if (root is UnionDef) {
    for (final c in _sortedCases(root)) {
      visitCase(c.model);
    }
  } else {
    visitModel(root as ModelDef);
  }
  return ordered;
}

List<({String name, EnumDef def})> _collectEnums(List<PlanLike> models) {
  final byName = <String, EnumDef>{};
  void visitType(TypeOptions t) {
    if (t.type == 'enum' &&
        t.enumType?.name != null &&
        !byName.containsKey(t.enumType!.name)) {
      byName[t.enumType!.name!] = t.enumType!;
    }
    if (t.type == 'array' && t.element != null) visitType(t.element!);
  }

  for (final model in models) {
    if (model is! UnionDef) {
      for (final field in (model as ModelDef).fields) {
        visitType(field);
      }
    }
  }
  final entries =
      byName.entries.map((e) => (name: e.key, def: e.value)).toList();
  entries.sort((a, b) => a.name.compareTo(b.name));
  return entries;
}

/// TypeScript source: one `export interface` per model, one
/// `export type` per union root and per named enum.
String toTypeScript(PlanLike model) {
  final ordered = _collectOrdered(model);
  final out = StringBuffer();
  for (final entry in ordered) {
    if (entry is UnionDef) {
      out.write(
          'export type ${shortName(entry.name)} = ${_sortedCases(entry).map((c) => shortName(c.model.name)).join(' | ')};\n');
      continue;
    }
    final entryModel = entry as ModelDef;
    out.write('export interface ${shortName(entryModel.name)} {\n');
    for (final field in _sortedFields(entryModel)) {
      final optionalMark = field.optional || field.when != null ? '?' : '';
      out.write('  ${field.name}$optionalMark: ${_tsTypeOf(field)};\n');
    }
    out.write('}\n');
  }
  for (final e in _collectEnums(ordered)) {
    final values = _enumValues(e.def);
    out.write(values.isNotEmpty
        ? 'export type ${shortName(e.name)} = ${values.join(' | ')};\n'
        : 'export type ${shortName(e.name)} = number;\n');
  }
  return out.toString();
}

// ---------------------------------------------------------------------------
// Python dataclasses, Go structs, Rust serde structs, Dart classes and
// Kotlin data classes (mirrors ScribeSchema.ToPython/ToGo/ToRust/
// ToDart/ToKotlin in .NET).
// ---------------------------------------------------------------------------

List<({String name, int value})> _enumPairs(EnumDef def) {
  if (def.values == null) return [];
  final pairs = def.values!.entries
      .map((e) => (name: e.key, value: e.value))
      .toList();
  pairs.sort((a, b) => a.value - b.value);
  return pairs;
}

bool _isOptionalField(FieldDef field) => field.optional || field.when != null;

enum _Lang { python, go, rust, dart, kotlin }

String _langPrimitive(_Lang lang, String type, [String? enumName]) {
  if (enumName != null) return enumName;
  switch (lang) {
    case _Lang.python:
      if (type == 'bool') return 'bool';
      if (type == 'float16' || type == 'float32' || type == 'float64' || type == 'decimal') return 'float';
      if (type == 'char' || type == 'guid' || type == 'datetime' || type == 'datetimeoffset' || type == 'timespan') return 'str';
      return 'int';
    case _Lang.go:
      if (type == 'bool') return 'bool';
      if (type == 'char' || type == 'guid' || type == 'datetime' || type == 'datetimeoffset' || type == 'timespan') return 'string';
      if (type == 'byte') return 'uint8';
      if (type == 'sbyte') return 'int8';
      if (type == 'int16') return 'int16';
      if (type == 'uint16') return 'uint16';
      if (type == 'uint32') return 'uint32';
      if (type == 'int64') return 'int64';
      if (type == 'uint64') return 'uint64';
      if (type == 'float16' || type == 'float32') return 'float32';
      if (type == 'float64' || type == 'decimal') return 'float64';
      return 'int32';
    case _Lang.rust:
      if (type == 'bool') return 'bool';
      if (type == 'char' || type == 'guid' || type == 'datetime' || type == 'datetimeoffset' || type == 'timespan') return 'String';
      if (type == 'byte') return 'u8';
      if (type == 'sbyte') return 'i8';
      if (type == 'int16') return 'i16';
      if (type == 'uint16') return 'u16';
      if (type == 'uint32') return 'u32';
      if (type == 'int64') return 'i64';
      if (type == 'uint64') return 'u64';
      if (type == 'float16' || type == 'float32') return 'f32';
      if (type == 'float64' || type == 'decimal') return 'f64';
      return 'i32';
    case _Lang.dart:
      if (type == 'bool') return 'bool';
      if (type == 'char' || type == 'guid' || type == 'datetime' || type == 'datetimeoffset' || type == 'timespan') return 'String';
      if (type == 'float16' || type == 'float32' || type == 'float64' || type == 'decimal') return 'double';
      return 'int';
    case _Lang.kotlin:
      if (type == 'bool') return 'Boolean';
      if (type == 'char' || type == 'guid' || type == 'datetime' || type == 'datetimeoffset' || type == 'timespan') return 'String';
      if (type == 'byte') return 'UByte';
      if (type == 'sbyte') return 'Byte';
      if (type == 'int16') return 'Short';
      if (type == 'uint16') return 'UShort';
      if (type == 'uint32') return 'UInt';
      if (type == 'int64') return 'Long';
      if (type == 'uint64') return 'ULong';
      if (type == 'float16' || type == 'float32') return 'Float';
      if (type == 'float64' || type == 'decimal') return 'Double';
      return 'Int';
  }
}

String _langType(_Lang lang, TypeOptions t) {
  switch (t.type) {
    case 'string':
      return lang == _Lang.python
          ? 'str'
          : lang == _Lang.go
              ? 'string'
              : 'String';
    case 'bytes':
      if (lang == _Lang.python) return 'bytes';
      if (lang == _Lang.go) return '[]byte';
      if (lang == _Lang.rust) return 'Vec<u8>';
      if (lang == _Lang.dart) return 'Uint8List';
      return 'ByteArray';
    case 'array':
      final el = _langType(lang, t.element ?? const TypeOptions(type: 'int32'));
      if (lang == _Lang.python) return 'list[$el]';
      if (lang == _Lang.go) return '[]$el';
      if (lang == _Lang.rust) return 'Vec<$el>';
      if (lang == _Lang.dart) return 'List<$el>';
      return 'List<$el>';
    case 'model':
      return t.model != null
          ? shortName(t.model!.name)
          : _langPrimitive(lang, 'int32');
    case 'union':
      return t.union != null
          ? shortName(t.union!.name)
          : _langPrimitive(lang, 'int32');
    case 'enum':
      return t.enumType?.name != null
          ? shortName(t.enumType!.name!)
          : _langPrimitive(lang, t.enumType?.underlying ?? 'int32');
    case 'custom':
      return _langPrimitive(lang, 'int32');
    default:
      return _langPrimitive(lang, t.type);
  }
}

String _dartFromJsonExpr(FieldDef field, String expr, bool optional) {
  final String core;
  if (field.type == 'string') {
    core = '$expr as String';
  } else if (field.type == 'bytes') {
    core = 'Uint8List.fromList(($expr as List<dynamic>).cast<int>())';
  } else if (field.type == 'array') {
    final el = field.element ?? const TypeOptions(type: 'int32');
    if (el.type == 'model' && el.model != null) {
      core =
          '($expr as List<dynamic>).map((e) => ${shortName(el.model!.name)}.fromJson(e as Map<String, dynamic>)).toList()';
    } else if (el.type == 'enum' && el.enumType?.name != null) {
      core =
          '($expr as List<dynamic>).map((e) => ${shortName(el.enumType!.name!)}.values.firstWhere((v) => v.value == e as int)).toList()';
    } else {
      core =
          '($expr as List<dynamic>).cast<${_langType(_Lang.dart, el)}>().toList()';
    }
  } else if (field.type == 'model' && field.model != null) {
    core =
        '${shortName(field.model!.name)}.fromJson($expr as Map<String, dynamic>)';
  } else if (field.type == 'enum' && field.enumType?.name != null) {
    core =
        '${shortName(field.enumType!.name!)}.values.firstWhere((v) => v.value == $expr as int)';
  } else if (field.type == 'float16' ||
      field.type == 'float32' ||
      field.type == 'float64' ||
      field.type == 'decimal') {
    core = '($expr as num).toDouble()';
  } else if (field.type == 'bool') {
    core = '$expr as bool';
  } else if (field.type == 'char' ||
      field.type == 'guid' ||
      field.type == 'datetime' ||
      field.type == 'datetimeoffset' ||
      field.type == 'timespan') {
    core = '$expr as String';
  } else {
    core = '$expr as int';
  }
  return optional ? '$expr == null ? null : $core' : core;
}

/// Python source: one @dataclass per model, one IntEnum per enum.
String toPython(PlanLike model) {
  final ordered = _collectOrdered(model);
  final enums = _collectEnums(ordered);
  final needsOptional = ordered.any(
      (e) => e is! UnionDef && _sortedFields(e as ModelDef).any(_isOptionalField));
  final needsUnion = ordered.any((e) => e is UnionDef);
  final out = StringBuffer();
  out.write(
      '# Generated by ScribeSchema.ToPython — describes the JSON projection, not the wire bytes.\n');
  out.write(
      '# Optional members (Optional / When) are Optional[...] with no default: pass None explicitly when constructing.\n');
  out.write('from __future__ import annotations\n\n');
  if (ordered.any((e) => e is! UnionDef)) {
    out.write('from dataclasses import dataclass\n');
  }
  if (enums.isNotEmpty) out.write('from enum import IntEnum\n');
  final typing = <String>[];
  if (needsOptional) typing.add('Optional');
  if (needsUnion) typing.add('Union');
  if (typing.isNotEmpty) out.write('from typing import ${typing.join(', ')}\n');
  out.write('\n');
  for (final entry in ordered) {
    if (entry is UnionDef) {
      out.write(
          '${shortName(entry.name)} = Union[${_sortedCases(entry).map((c) => shortName(c.model.name)).join(', ')}]\n\n');
      continue;
    }
    final entryModel = entry as ModelDef;
    out.write('@dataclass\n');
    out.write('class ${shortName(entryModel.name)}:\n');
    final fields = _sortedFields(entryModel);
    if (fields.isEmpty) out.write('    pass\n');
    for (final field in fields) {
      var ft = _langType(_Lang.python, field);
      if (_isOptionalField(field)) ft = 'Optional[$ft]';
      out.write('    ${field.name}: $ft\n');
    }
    out.write('\n');
  }
  for (final e in enums) {
    out.write('class ${shortName(e.name)}(IntEnum):\n');
    final pairs = _enumPairs(e.def);
    if (pairs.isEmpty) out.write('    pass\n');
    for (final p in pairs) {
      out.write('    ${p.name} = ${p.value}\n');
    }
    out.write('\n');
  }
  return out.toString();
}

/// Go source in package schema: one struct per model, typed constants
/// per enum.
String toGo(PlanLike model) {
  final ordered = _collectOrdered(model);
  final enums = _collectEnums(ordered);
  final out = StringBuffer();
  out.write(
      '// Code generated by ScribeSchema.ToGo — describes the JSON projection, not the wire bytes. DO NOT EDIT.\n');
  out.write('package schema\n\n');
  for (final entry in ordered) {
    if (entry is UnionDef) {
      out.write(
          '// ${shortName(entry.name)} is a union of: ${_sortedCases(entry).map((c) => shortName(c.model.name)).join(', ')}. On the wire it is discriminated by tag; there is no single Go type.\n');
      out.write('type ${shortName(entry.name)} interface{}\n\n');
      continue;
    }
    final entryModel = entry as ModelDef;
    out.write('type ${shortName(entryModel.name)} struct {\n');
    for (final field in _sortedFields(entryModel)) {
      final optional = _isOptionalField(field);
      var ft = _langType(_Lang.go, field);
      if (optional) ft = '*$ft';
      out.write('\t${field.name} $ft `json:"${field.name}${optional ? ',omitempty' : ''}"`\n');
    }
    out.write('}\n\n');
  }
  for (final e in enums) {
    final en = shortName(e.name);
    out.write('type $en ${_langPrimitive(_Lang.go, e.def.underlying)}\n');
    out.write('const (\n');
    for (final p in _enumPairs(e.def)) {
      out.write('\t$en${p.name} $en = ${p.value}\n');
    }
    out.write(')\n\n');
  }
  return out.toString();
}

/// Rust source: serde structs per model, repr enums per enum.
String toRust(PlanLike model) {
  final ordered = _collectOrdered(model);
  final enums = _collectEnums(ordered);
  final out = StringBuffer();
  out.write(
      '// Code generated by ScribeSchema.ToRust — describes the JSON projection, not the wire bytes. DO NOT EDIT.\n');
  out.write('use serde::{Deserialize, Serialize};\n\n');
  for (final entry in ordered) {
    if (entry is UnionDef) {
      out.write(
          '#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]\n');
      out.write('#[serde(untagged)]\n');
      out.write('pub enum ${shortName(entry.name)} {\n');
      for (final c in _sortedCases(entry)) {
        final cn = shortName(c.model.name);
        out.write('    $cn(Box<$cn>),\n');
      }
      out.write('}\n\n');
      continue;
    }
    final entryModel = entry as ModelDef;
    out.write('#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]\n');
    out.write('#[allow(non_snake_case)]\n');
    out.write('pub struct ${shortName(entryModel.name)} {\n');
    for (final field in _sortedFields(entryModel)) {
      var ft = _langType(_Lang.rust, field);
      if (_isOptionalField(field)) ft = 'Option<$ft>';
      out.write('    pub ${field.name}: $ft,\n');
    }
    out.write('}\n\n');
  }
  for (final e in enums) {
    out.write(
        '#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]\n');
    out.write('#[repr(${_langPrimitive(_Lang.rust, e.def.underlying)})]\n');
    out.write('pub enum ${shortName(e.name)} {\n');
    for (final p in _enumPairs(e.def)) {
      out.write('    ${p.name} = ${p.value},\n');
    }
    out.write('}\n\n');
  }
  return out.toString();
}

/// Dart source: one class with fromJson/toJson per model.
String toDart(PlanLike model) {
  final ordered = _collectOrdered(model);
  final enums = _collectEnums(ordered);
  final out = StringBuffer();
  out.write(
      '// Code generated by ScribeSchema.ToDart — describes the JSON projection, not the wire bytes. DO NOT EDIT.\n');
  final needsBytes = ordered.any((e) =>
      e is! UnionDef &&
      _sortedFields(e as ModelDef).any((f) => f.type == 'bytes'));
  if (needsBytes) out.write("import 'dart:typed_data';\n");
  out.write('\n');
  for (final entry in ordered) {
    if (entry is UnionDef) {
      out.write(
          '// ${shortName(entry.name)} is a union of: ${_sortedCases(entry).map((c) => shortName(c.model.name)).join(', ')}. On the wire it is discriminated by tag; there is no single Dart type.\n');
      out.write('typedef ${shortName(entry.name)} = Object;\n\n');
      continue;
    }
    final entryModel = entry as ModelDef;
    final name = shortName(entryModel.name);
    final fields = _sortedFields(entryModel);
    out.write('class $name {\n');
    for (final field in fields) {
      var ft = _langType(_Lang.dart, field);
      if (_isOptionalField(field)) ft += '?';
      out.write('  final $ft ${field.name};\n');
    }
    final params = fields
        .map((f) => '${_isOptionalField(f) ? '' : 'required '}this.${f.name}')
        .join(', ');
    out.write('  const $name({$params});\n\n');
    out.write('  factory $name.fromJson(Map<String, dynamic> json) =>\n');
    final args = fields
        .map((f) =>
            "${f.name}: ${_dartFromJsonExpr(f, "json['${f.name}']", _isOptionalField(f))}")
        .join(', ');
    out.write('      $name($args);\n\n');
    out.write('  Map<String, dynamic> toJson() => <String, dynamic>{\n');
    for (final field in fields) {
      final v = field.type == 'enum' ? '${field.name}.value' : field.name;
      out.write("        '${field.name}': $v,\n");
    }
    out.write('      };\n');
    out.write('}\n\n');
  }
  for (final e in enums) {
    final en = shortName(e.name);
    out.write('enum $en {\n');
    for (final p in _enumPairs(e.def)) {
      out.write('  ${p.name},\n');
    }
    out.write('}\n');
    out.write('extension ${en}Value on $en {\n');
    out.write('  int get value => switch (this) {\n');
    for (final p in _enumPairs(e.def)) {
      out.write('        $en.${p.name} => ${p.value},\n');
    }
    out.write('      };\n');
    out.write('}\n\n');
  }
  return out.toString();
}

/// Kotlin source: kotlinx.serialization data classes.
String toKotlin(PlanLike model) {
  final ordered = _collectOrdered(model);
  final enums = _collectEnums(ordered);
  final out = StringBuffer();
  out.write(
      '// Code generated by ScribeSchema.ToKotlin — describes the JSON projection, not the wire bytes. DO NOT EDIT.\n');
  out.write('import kotlinx.serialization.Serializable\n\n');
  for (final entry in ordered) {
    if (entry is UnionDef) {
      out.write(
          '// ${shortName(entry.name)} is a union of: ${_sortedCases(entry).map((c) => shortName(c.model.name)).join(', ')}. On the wire it is discriminated by tag; there is no single Kotlin type.\n');
      out.write('typealias ${shortName(entry.name)} = Any\n\n');
      continue;
    }
    final entryModel = entry as ModelDef;
    out.write('@Serializable\n');
    out.write('data class ${shortName(entryModel.name)}(\n');
    for (final field in _sortedFields(entryModel)) {
      final optional = _isOptionalField(field);
      final ft = _langType(_Lang.kotlin, field);
      out.write(
          '    val ${field.name}: $ft${optional ? '? = null' : ''}${!optional && field.type == 'array' ? ' = emptyList()' : ''},\n');
    }
    out.write(')\n\n');
  }
  for (final e in enums) {
    out.write('@Serializable\n');
    out.write('enum class ${shortName(e.name)}(val value: Int) {\n');
    for (final p in _enumPairs(e.def)) {
      out.write('    ${p.name}(${p.value}),\n');
    }
    out.write('}\n\n');
  }
  return out.toString();
}

// ---------------------------------------------------------------------------
// C# model classes and proto3 schema (mirrors ScribeSchema.ToCSharp/
// ToProto in .NET).
// ---------------------------------------------------------------------------

String _csharpPrimitive(String type, [String? enumName]) {
  if (enumName != null) return enumName;
  switch (type) {
    case 'bool':
      return 'bool';
    case 'byte':
    case 'uint8':
      return 'byte';
    case 'sbyte':
    case 'int8':
      return 'sbyte';
    case 'int16':
      return 'short';
    case 'uint16':
      return 'ushort';
    case 'int32':
      return 'int';
    case 'uint32':
      return 'uint';
    case 'int64':
      return 'long';
    case 'uint64':
      return 'ulong';
    case 'float16':
      return 'Half';
    case 'float32':
      return 'float';
    case 'float64':
      return 'double';
    case 'decimal':
      return 'decimal';
    case 'char':
      return 'char';
    case 'guid':
      return 'Guid';
    case 'datetime':
      return 'DateTime';
    case 'datetimeoffset':
      return 'DateTimeOffset';
    case 'timespan':
      return 'TimeSpan';
    default:
      return 'int';
  }
}

String _csharpType(TypeOptions t) {
  switch (t.type) {
    case 'string':
      return 'string';
    case 'bytes':
      return 'byte[]';
    case 'array':
      final el = _csharpType(t.element ?? const TypeOptions(type: 'int32'));
      return t.collection == 'list' ? 'List<$el>' : '$el[]';
    case 'model':
      return t.model != null
          ? shortName(t.model!.name)
          : _csharpPrimitive('int32');
    case 'union':
      return t.union != null
          ? shortName(t.union!.name)
          : _csharpPrimitive('int32');
    case 'enum':
      return t.enumType?.name != null
          ? shortName(t.enumType!.name!)
          : _csharpPrimitive(t.enumType?.underlying ?? 'int32');
    case 'custom':
      return _csharpPrimitive('int32');
    default:
      return _csharpPrimitive(t.type);
  }
}

const Map<IntFormat, String> _csharpFormats = {
  IntFormat.uint24: 'UInt24',
  IntFormat.int24: 'Int24',
  IntFormat.uint48: 'UInt48',
  IntFormat.int48: 'Int48',
  IntFormat.varUInt32: 'VarUInt32',
  IntFormat.varInt32: 'VarInt32',
  IntFormat.sevenBit: 'SevenBit',
};

String _csharpPrefixName(LengthPrefixName prefix) {
  switch (prefix) {
    case LengthPrefixName.none:
      return 'None';
    case LengthPrefixName.u8:
      return 'U8';
    case LengthPrefixName.u16:
      return 'U16';
    case LengthPrefixName.u32:
      return 'U32';
    case LengthPrefixName.varUInt32:
      return 'VarUInt32';
  }
}

String _csharpEncodingName(ScribeTextEncoding encoding) {
  switch (encoding) {
    case ScribeTextEncoding.ascii:
      return 'Ascii';
    case ScribeTextEncoding.latin1:
      return 'Latin1';
    case ScribeTextEncoding.utf16:
      return 'Utf16';
    case ScribeTextEncoding.utf8:
      return 'Utf8';
  }
}

String _csharpFieldAttr(FieldDef field) {
  final parts = <String>['${field.order}'];
  if (field.bitWidth != null) {
    if ((field.bitOffset ?? 0) != 0) {
      parts.add('BitOffset = ${field.bitOffset}');
    }
    parts.add('BitWidth = ${field.bitWidth}');
  }
  if (field.when != null) {
    if (field.when!.contains('==') || field.when!.contains('!=')) {
      final escaped =
          field.when!.replaceAll('\\', '\\\\').replaceAll('"', '\\"');
      parts.add('When = "$escaped"');
    } else {
      parts.add('When = nameof(${field.when})');
    }
  }
  if (field.countFrom != null) {
    parts.add('CountFrom = nameof(${field.countFrom})');
  }
  if (field.optional) parts.add('Optional = true');
  if ((field.padAfter ?? 0) != 0) parts.add('PadAfter = ${field.padAfter}');
  if ((field.fixedLength ?? 0) != 0) {
    parts.add('FixedLength = ${field.fixedLength}');
  }
  // Format/LengthPrefix/ScribeTextEncoding: emitted only when explicitly set
  // on the field (the resolved framing default is never stamped).
  if (field.format != null && _csharpFormats[field.format!] != null) {
    parts.add('Format = ScribeFormat.${_csharpFormats[field.format!]}');
  }
  if (field.lengthPrefix != null) {
    parts.add(
        'LengthPrefix = ScribeLengthPrefix.${_csharpPrefixName(field.lengthPrefix!)}');
  }
  if (field.textEncoding != null &&
      field.textEncoding != ScribeTextEncoding.utf8) {
    parts.add(
        'TextEncoding = ScribeTextEncoding.${_csharpEncodingName(field.textEncoding!)}');
  }
  return '[ScribeField(${parts.join(', ')})]';
}

/// C# annotated model classes.
String toCSharp(PlanLike model) {
  final ordered = _collectOrdered(model);
  final enums = _collectEnums(ordered);
  final out = StringBuffer();
  out.write(
      '// Code generated by ScribeSchema.ToCSharp — annotated model classes mirroring the StreamScribe wire layout. DO NOT EDIT.\n');
  out.write('using System;\nusing System.Collections.Generic;\nusing StreamScribe.Serialization;\n\n');
  for (final entry in ordered) {
    if (entry is UnionDef) {
      out.write('[ScribeSerializable]\n');
      for (final c in _sortedCases(entry)) {
        out.write('[ScribeUnionCase(${c.tag}, typeof(${shortName(c.model.name)}))]\n');
      }
      out.write('public abstract partial class ${shortName(entry.name)}\n{\n}\n\n');
      continue;
    }
    final entryModel = entry as ModelDef;
    out.write('[ScribeSerializable]\n');
    out.write('public sealed partial class ${shortName(entryModel.name)}\n{\n');
    for (final field in _sortedFields(entryModel)) {
      var init = '';
      if (field.type == 'string') {
        init = ' = "";';
      } else if (field.type == 'bytes') {
        init = ' = [];';
      } else if (field.type == 'model') {
        init = ' = new();';
      } else if (field.type == 'array') {
        init = field.collection == 'list' ? ' = new();' : ' = [];';
      }
      out.write(
          '    ${_csharpFieldAttr(field)} public ${_csharpType(field)} ${field.name} { get; set; }$init\n');
    }
    out.write('}\n\n');
  }
  for (final e in enums) {
    out.write('public enum ${shortName(e.name)}\n{\n');
    for (final p in _enumPairs(e.def)) {
      out.write('    ${p.name} = ${p.value},\n');
    }
    out.write('}\n\n');
  }
  return out.toString();
}

String _protoPrimitive(String type, [String? enumName]) {
  if (enumName != null) return enumName;
  switch (type) {
    case 'bool':
      return 'bool';
    case 'sbyte':
    case 'int8':
    case 'int16':
    case 'int32':
      return 'int32';
    case 'byte':
    case 'uint8':
    case 'uint16':
    case 'uint32':
    case 'char':
      return 'uint32';
    case 'int64':
      return 'int64';
    case 'uint64':
      return 'uint64';
    case 'float16':
    case 'float32':
      return 'float';
    case 'float64':
      return 'double';
    default:
      return 'string';
  }
}

String _protoType(TypeOptions t) {
  switch (t.type) {
    case 'string':
      return 'string';
    case 'bytes':
      return 'bytes';
    case 'array':
      return _protoType(t.element ?? const TypeOptions(type: 'int32'));
    case 'model':
      return t.model != null
          ? shortName(t.model!.name)
          : _protoPrimitive('int32');
    case 'union':
      return t.union != null
          ? shortName(t.union!.name)
          : _protoPrimitive('int32');
    case 'enum':
      return t.enumType?.name != null
          ? shortName(t.enumType!.name!)
          : _protoPrimitive(t.enumType?.underlying ?? 'int32');
    case 'custom':
      return _protoPrimitive('int32');
    default:
      return _protoPrimitive(t.type);
  }
}

/// Proto3 schema.
String toProto(PlanLike model) {
  final ordered = _collectOrdered(model);
  final enums = _collectEnums(ordered);
  final out = StringBuffer();
  out.write('syntax = "proto3";\n\n');
  out.write(
      '// Code generated by ScribeSchema.ToProto — describes the field layout, not the StreamScribe wire bytes (which are not protobuf encoding). DO NOT EDIT.\n\n');
  for (final entry in ordered) {
    if (entry is UnionDef) {
      final unionName = shortName(entry.name);
      final cases = _sortedCases(entry);
      for (final c in cases) {
        final caseName = shortName(c.model.name);
        out.write('message ${unionName}_$caseName {\n  $caseName $caseName = 1;\n}\n\n');
      }
      out.write('message $unionName {\n  oneof value {\n');
      for (var i = 0; i < cases.length; i++) {
        final caseName = shortName(cases[i].model.name);
        out.write('    ${unionName}_$caseName $caseName = ${i + 1};\n');
      }
      out.write('  }\n}\n\n');
      continue;
    }
    final entryModel = entry as ModelDef;
    out.write('message ${shortName(entryModel.name)} {\n');
    final fields = _sortedFields(entryModel);
    for (var i = 0; i < fields.length; i++) {
      final field = fields[i];
      final repeated = field.type == 'array';
      final optional = (field.optional || field.when != null) &&
          field.type != 'array' &&
          field.type != 'model' &&
          field.type != 'union';
      var line = '  ';
      if (repeated) {
        line += 'repeated ';
      } else if (optional) {
        line += 'optional ';
      }
      line += '${_protoType(field)} ${field.name} = ${i + 1};';
      if (field.when != null) {
        line += ' // present when ${field.when!.split(RegExp(r'[=!]'))[0].trim()}';
      } else if (field.bitWidth != null) {
        line +=
            ' // bit field at offset ${field.bitOffset ?? 0}, width ${field.bitWidth} (packed on the StreamScribe wire)';
      }
      out.write('$line\n');
    }
    out.write('}\n\n');
  }
  for (final e in enums) {
    final en = shortName(e.name);
    final pairs = _enumPairs(e.def);
    out.write('enum $en {\n');
    if (!pairs.any((p) => p.value == 0)) out.write('  ${en}_UNSPECIFIED = 0;\n');
    for (final p in pairs) {
      out.write('  ${p.name} = ${p.value};\n');
    }
    out.write('}\n\n');
  }
  return out.toString();
}

// ---------------------------------------------------------------------------
// Annotated model definitions (ScribeSchema.ToTypeScriptModel mirror):
// the StreamScribe defineModel idiom, copy-paste-ready.
// ---------------------------------------------------------------------------

String _tsModelEnumLiteral(EnumDef enumType) {
  final parts = <String>[];
  if (enumType.name != null) {
    parts.add("name: '${shortName(enumType.name!)}'");
  }
  parts.add("underlying: '${enumType.underlying}'");
  final entries = (enumType.values ?? const <String, int>{})
      .entries
      .toList()
    ..sort((a, b) => a.value - b.value);
  parts.add(
      'values: { ${entries.map((e) => '${e.key}: ${e.value}').join(', ')} }');
  return '{ ${parts.join(', ')} }';
}

String _tsModelElementOptions(TypeOptions? t) {
  final el = t ?? const TypeOptions(type: 'int32');
  switch (el.type) {
    case 'enum':
      return "{ type: 'enum', enumType: ${el.enumType != null ? _tsModelEnumLiteral(el.enumType!) : "{ underlying: 'int32' }" } }";
    case 'model':
      return el.model != null
          ? "{ type: 'model', model: ${shortName(el.model!.name)} }"
          : "{ type: 'model' }";
    case 'union':
      return el.union != null
          ? "{ type: 'union', union: ${shortName(el.union!.name)} }"
          : "{ type: 'union' }";
    case 'array':
      return "{ type: 'array', element: ${_tsModelElementOptions(el.element)} }";
    default:
      return "{ type: '${el.type}' }";
  }
}

List<String> _tsModelFieldParts(FieldDef field) {
  final parts = <String>["name: '${field.name}'", 'order: ${field.order}'];
  switch (field.type) {
    case 'array':
      parts.add("type: 'array'");
      parts.add('element: ${_tsModelElementOptions(field.element)}');
      if (field.collection == 'list') parts.add("collection: 'list'");
      break;
    case 'model':
      parts.add("type: 'model'");
      if (field.model != null) {
        parts.add('model: ${shortName(field.model!.name)}');
      }
      break;
    case 'union':
      parts.add("type: 'union'");
      if (field.union != null) {
        parts.add('union: ${shortName(field.union!.name)}');
      }
      break;
    case 'enum':
      parts.add("type: 'enum'");
      if (field.enumType != null) {
        parts.add('enumType: ${_tsModelEnumLiteral(field.enumType!)}');
      }
      break;
    default:
      parts.add("type: '${field.type}'");
      break;
  }
  if (field.endian == Endian.big) parts.add("endian: 'big'");
  if (field.format != null && field.format != IntFormat.defaultFormat) {
    parts.add("format: '${_intFormatName(field.format!)}'");
  }
  if (field.lengthPrefix != null) {
    parts.add("lengthPrefix: '${_prefixWireName(field.lengthPrefix!)}'");
  }
  if (field.textEncoding != null && field.textEncoding != ScribeTextEncoding.utf8) {
    parts.add("textEncoding: '${_encodingWireName(field.textEncoding!)}'");
  }
  if ((field.fixedLength ?? 0) != 0) {
    parts.add('fixedLength: ${field.fixedLength}');
  }
  if (field.converterName != null) {
    parts.add("converterName: '${field.converterName}'");
  }
  if (field.bitWidth != null) {
    if ((field.bitOffset ?? 0) != 0) {
      parts.add('bitOffset: ${field.bitOffset}');
    }
    parts.add('bitWidth: ${field.bitWidth}');
  }
  if (field.countFrom != null) {
    parts.add("countFrom: '${field.countFrom}'");
  }
  if (field.when != null) {
    parts.add(
        "when: '${field.when!.replaceAll('\\', '\\\\').replaceAll("'", "\\'")}'");
  }
  if (field.optional) parts.add('optional: true');
  if ((field.padAfter ?? 0) != 0) parts.add('padAfter: ${field.padAfter}');
  return parts;
}

String _intFormatName(IntFormat format) {
  switch (format) {
    case IntFormat.defaultFormat:
      return 'default';
    case IntFormat.uint24:
      return 'uint24';
    case IntFormat.int24:
      return 'int24';
    case IntFormat.uint48:
      return 'uint48';
    case IntFormat.int48:
      return 'int48';
    case IntFormat.varUInt32:
      return 'varUInt32';
    case IntFormat.varInt32:
      return 'varInt32';
    case IntFormat.sevenBit:
      return 'sevenBit';
  }
}

String _prefixWireName(LengthPrefixName prefix) {
  switch (prefix) {
    case LengthPrefixName.varUInt32:
      return 'varUInt32';
    case LengthPrefixName.u8:
      return 'u8';
    case LengthPrefixName.u16:
      return 'u16';
    case LengthPrefixName.u32:
      return 'u32';
    case LengthPrefixName.none:
      return 'none';
  }
}

String _encodingWireName(ScribeTextEncoding encoding) {
  switch (encoding) {
    case ScribeTextEncoding.utf8:
      return 'utf8';
    case ScribeTextEncoding.ascii:
      return 'ascii';
    case ScribeTextEncoding.latin1:
      return 'latin1';
    case ScribeTextEncoding.utf16:
      return 'utf16';
  }
}

/// StreamScribe defineModel definitions mirroring the wire layout.
String toTypeScriptModel(PlanLike model) {
  final ordered = _collectOrdered(model);
  final out = StringBuffer();
  out.write(
      '// Code generated by ScribeSchema.ToTypeScriptModel — StreamScribe defineModel definitions mirroring the wire layout. DO NOT EDIT.\n');
  out.write("import { defineModel } from '@mar3ksoftware/streamscribe';\n\n");
  // Nested models first: field options reference the nested consts.
  for (final entry in ordered.reversed) {
    if (entry is UnionDef) {
      final cases = _sortedCases(entry)
          .map((c) => '${c.tag}: ${shortName(c.model.name)}')
          .join(', ');
      out.write(
          'export const ${shortName(entry.name)} = {\n  name: \'${shortName(entry.name)}\',\n  cases: { $cases },\n};\n\n');
      continue;
    }
    final entryModel = entry as ModelDef;
    out.write(
        'export const ${shortName(entryModel.name)} = defineModel({\n  name: \'${shortName(entryModel.name)}\',\n  fields: [\n');
    for (final field in _sortedFields(entryModel)) {
      out.write('    { ${_tsModelFieldParts(field).join(', ')} },\n');
    }
    out.write('  ],\n});\n\n');
  }
  return out.toString();
}

// ---------------------------------------------------------------------------
// Python @scribe_model and Go scribe-tag definitions (mirrors).
// ---------------------------------------------------------------------------

const Set<String> _pyModelDefaultWire = {
  'bool',
  'string',
  'bytes',
  'int32',
  'float64',
  'decimal',
  'guid',
  'datetime',
};

String _pyModelAnnotation(TypeOptions? t) {
  if (t == null) return 'int';
  switch (t.type) {
    case 'string':
    case 'char':
      return 'str';
    case 'bytes':
      return 'bytes';
    case 'bool':
      return 'bool';
    case 'array':
      return 'list[${_pyModelAnnotation(t.element)}]';
    case 'model':
      return t.model != null ? shortName(t.model!.name) : 'object';
    case 'union':
      return t.union != null ? shortName(t.union!.name) : 'object';
    case 'enum':
      return t.enumType?.name != null ? shortName(t.enumType!.name!) : 'int';
    case 'guid':
      return 'UUID';
    case 'decimal':
      return 'Decimal';
    case 'datetime':
    case 'datetimeoffset':
      return 'datetime';
    case 'float16':
    case 'float32':
    case 'float64':
      return 'float';
    case 'custom':
      return 'object';
    default:
      return 'int';
  }
}

String? _pyModelTypeOverride(TypeOptions? t) {
  if (t == null || _pyModelDefaultWire.contains(t.type)) return null;
  if (t.type == 'model' ||
      t.type == 'union' ||
      t.type == 'enum' ||
      t.type == 'array') {
    return null;
  }
  return t.type;
}

List<String> _pyModelFieldOptions(FieldDef field) {
  final options = <String>['order = ${field.order}'];
  if (field.type == 'array') {
    final el = field.element;
    if (el != null &&
        el.type != 'model' &&
        el.type != 'union' &&
        el.type != 'enum' &&
        el.type != 'array') {
      final ov = _pyModelTypeOverride(el);
      if (ov != null) options.add('element_metadata = {"type": "$ov"}');
    }
    if (field.collection == 'list') options.add('collection = "list"');
  } else if (field.type == 'union') {
    options.add('type = "union"');
    if (field.union != null) {
      options.add('union = ${shortName(field.union!.name)}');
    }
  } else if (field.type == 'custom') {
    options.add('type = "custom"');
  } else if (field.type != 'model' && field.type != 'enum') {
    final ov = _pyModelTypeOverride(field);
    if (ov != null) options.add('type = "$ov"');
  }
  if (field.endian == Endian.big) options.add('endian = "big"');
  if (field.format != null && field.format != IntFormat.defaultFormat) {
    options.add('format = "${_intFormatName(field.format!)}"');
  }
  if (field.lengthPrefix != null) {
    options.add('length_prefix = "${_prefixWireName(field.lengthPrefix!)}"');
  }
  if (field.textEncoding != null && field.textEncoding != ScribeTextEncoding.utf8) {
    options.add('text_encoding = "${_encodingWireName(field.textEncoding!)}"');
  }
  if ((field.fixedLength ?? 0) != 0) {
    options.add('fixed_length = ${field.fixedLength}');
  }
  if (field.bitWidth != null) {
    if ((field.bitOffset ?? 0) != 0) {
      options.add('bit_offset = ${field.bitOffset}');
    }
    options.add('bit_width = ${field.bitWidth}');
  }
  if (field.countFrom != null) {
    options.add('count_from = "${field.countFrom}"');
  }
  if (field.when != null) {
    options.add(
        'when = "${field.when!.replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"');
  }
  if (field.optional) options.add('optional = True');
  if ((field.padAfter ?? 0) != 0) options.add('pad_after = ${field.padAfter}');
  if (field.converterName != null) {
    options.add('converter_name = "${field.converterName}"');
  }
  return options;
}

/// Python @scribe_model dataclasses mirroring the wire layout.
String toPythonModel(PlanLike model) {
  final ordered = _collectOrdered(model);
  final enums = _collectEnums(ordered);
  final allTypes = <TypeOptions>[];
  for (final entry in ordered) {
    if (entry is UnionDef) continue;
    for (final f in _sortedFields(entry as ModelDef)) {
      allTypes.add(f);
      if (f.element != null) allTypes.add(f.element!);
    }
  }
  final needsOptional = ordered.any(
      (e) => e is! UnionDef && _sortedFields(e as ModelDef).any(_isOptionalField));
  final needsUnion = ordered.any((e) => e is UnionDef);
  final out = StringBuffer();
  out.write(
      '# Generated by ScribeSchema.ToPythonModel — StreamScribe @scribe_model dataclasses mirroring the wire layout. DO NOT EDIT.\n');
  out.write('from __future__ import annotations\n');
  out.write('from dataclasses import dataclass\n');
  if (allTypes.any((t) => t.type == 'decimal')) {
    out.write('from decimal import Decimal\n');
  }
  if (allTypes.any((t) => t.type == 'datetime' || t.type == 'datetimeoffset')) {
    out.write('from datetime import datetime\n');
  }
  if (enums.isNotEmpty) out.write('from enum import IntEnum\n');
  if (needsOptional) out.write('from typing import Optional\n');
  if (allTypes.any((t) => t.type == 'guid')) {
    out.write('from uuid import UUID\n');
  }
  out.write('from streamscribe import ' +
      (needsUnion ? 'define_union, scribe_field, scribe_model' : 'scribe_field, scribe_model') +
      '\n\n');
  for (final e in enums) {
    out.write('class ${shortName(e.name)}(IntEnum):\n');
    final pairs = _enumPairs(e.def);
    if (pairs.isEmpty) out.write('    pass\n');
    for (final p in pairs) {
      out.write('    ${p.name} = ${p.value}\n');
    }
    out.write('\n');
  }
  // Nested models first: @scribe_model resolves annotations at
  // decoration time. Unions are emitted at their reversed-order position.
  for (final entry in ordered.reversed) {
    if (entry is UnionDef) {
      final cases = _sortedCases(entry)
          .map((c) => '${c.tag}: ${shortName(c.model.name)}')
          .join(', ');
      out.write('${shortName(entry.name)} = define_union("${shortName(entry.name)}", {$cases})\n\n');
      continue;
    }
    final entryModel = entry as ModelDef;
    out.write('@scribe_model\n@dataclass\n');
    out.write('class ${shortName(entryModel.name)}:\n');
    for (final field in _sortedFields(entryModel)) {
      var ft = _pyModelAnnotation(field);
      if (_isOptionalField(field)) ft = 'Optional[$ft]';
      out.write(
          '    ${field.name}: $ft = scribe_field(${_pyModelFieldOptions(field).join(', ')})\n');
    }
    out.write('\n');
  }
  return out.toString();
}

String _goModelTag(FieldDef field) {
  final tokens = <String>['${field.order}'];
  if ((field.bitWidth ?? 0) != 0) {
    if ((field.bitOffset ?? 0) != 0) tokens.add('bitoffset=${field.bitOffset}');
    tokens.add('bitwidth=${field.bitWidth}');
  }
  if (field.when != null) tokens.add('when=${field.when}');
  if (field.countFrom != null) tokens.add('countfrom=${field.countFrom}');
  if (field.optional) tokens.add('optional');
  if ((field.padAfter ?? 0) != 0) tokens.add('pad=${field.padAfter}');
  if ((field.fixedLength ?? 0) != 0) tokens.add('fixed=${field.fixedLength}');
  if (field.format != null && field.format != IntFormat.defaultFormat) {
    tokens.add('format=${_intFormatName(field.format!).toLowerCase()}');
  }
  if (field.lengthPrefix != null) {
    tokens.add('prefix=${_prefixWireName(field.lengthPrefix!).toLowerCase()}');
  }
  if (field.textEncoding != null && field.textEncoding != ScribeTextEncoding.utf8) {
    tokens.add('encoding=${_encodingWireName(field.textEncoding!).toLowerCase()}');
  }
  if (field.endian == Endian.big) tokens.add('endian=big');
  if (field.converterName != null) tokens.add('converter=${field.converterName}');
  if (field.type == 'union' && field.union != null) {
    tokens.add('union=${shortName(field.union!.name)}');
  }
  if (field.type == 'array' && field.collection == 'list') {
    tokens.add('collection=list');
  }
  if (field.type == 'char') tokens.add('kind=char');
  return tokens.join(',');
}

/// Go structs with scribe tags mirroring the wire layout.
String toGoModel(PlanLike model) {
  final ordered = _collectOrdered(model);
  final enums = _collectEnums(ordered);
  final out = StringBuffer();
  out.write(
      '// Code generated by ScribeSchema.ToGoModel — StreamScribe structs with scribe tags mirroring the wire layout. DO NOT EDIT.\n');
  out.write('package schema\n\n');
  for (final entry in ordered) {
    if (entry is UnionDef) {
      out.write(
          '// ${shortName(entry.name)} is a union of: ${_sortedCases(entry).map((c) => shortName(c.model.name)).join(', ')}. On the wire it is discriminated by tag; there is no single Go struct (register the case structs with the streamscribe package\'s union registry).\n\n');
      continue;
    }
    final entryModel = entry as ModelDef;
    out.write('type ${shortName(entryModel.name)} struct {\n');
    for (final field in _sortedFields(entryModel)) {
      var ft = _langType(_Lang.go, field);
      if (_isOptionalField(field)) ft = '*$ft';
      out.write('\t${field.name} $ft `scribe:"${_goModelTag(field)}"`\n');
    }
    out.write('}\n\n');
  }
  for (final e in enums) {
    final en = shortName(e.name);
    out.write('type $en ${_langPrimitive(_Lang.go, e.def.underlying)}\n');
    out.write('const (\n');
    for (final p in _enumPairs(e.def)) {
      out.write('\t$en${p.name} $en = ${p.value}\n');
    }
    out.write(')\n\n');
  }
  return out.toString();
}
