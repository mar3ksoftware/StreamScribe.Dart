import 'package:analyzer/dart/element/element.dart';
import 'package:build/build.dart';
import 'package:source_gen/source_gen.dart';
import 'package:streamscribe/streamscribe.dart' show ScribeModel;

/// Generates `<model>ModelDef()`, row converters and byte helpers for
/// every `@ScribeModel` class into a `.scribe.g.dart` part file.
///
/// Element access goes through small dynamic shims (`_try`) so the
/// generator keeps working across analyzer element-model revisions;
/// the emitted code is fully typed ordinary Dart.
class ScribeGenerator extends GeneratorForAnnotation<ScribeModel> {
  final Set<String> _helpersEmittedFor = <String>{};
  final Set<String> _enumsEmittedFor = <String>{};

  @override
  Future<String> generateForAnnotatedElement(
    Element element,
    ConstantReader annotation,
    BuildStep buildStep,
  ) async {
    final out = StringBuffer();
    final libKey = buildStep.inputId.toString();
    if (_helpersEmittedFor.add(libKey)) {
      out.writeln(_helpers);
    }
    final className = _nameOf(element);
    if (className == null) {
      throw InvalidGenerationSourceError('ScribeModel: unnamed class element');
    }
    final modelName = annotation.read('name').isNull
        ? className
        : annotation.read('name').stringValue;

    final unionAnn = _findAnn(element, 'ScribeUnionCases');
    if (unionAnn != null) {
      out.write(_generateUnion(element, className, modelName, unionAnn));
      return out.toString();
    }

    final plans = <_FieldPlan>[];
    for (final f in _allFields(element)) {
      if (_try(() => f.isStatic) == true) {
        continue;
      }
      final attrs = _readFieldAttrs(f);
      if (attrs.ignore || !attrs.hasField) {
        continue;
      }
      final fname = _nameOf(f)!;
      if (attrs.order < 0) {
        throw InvalidGenerationSourceError(
          '@ScribeField on $className.$fname is missing a valid order',
        );
      }
      final parsed = _parseCat(_try(() => f.type), '$className.$fname', element);
      final cat = _applyOverride(parsed, attrs, '$className.$fname', element);
      final typeStr = (_try(() => f.type.getDisplayString(withNullability: true)) ??
              _try(() => f.type.toString()))
          ?.toString()
          .trim() ??
          '';
      plans.add(_FieldPlan(fname, attrs, cat, typeStr));
    }

    for (final cat in _collectEnums(plans)) {
      if (_enumsEmittedFor.add('$libKey:${cat.name}')) {
        out.write(_generateEnum(cat, element));
      }
    }
    out.write(_generateModel(element, className, modelName, annotation, plans));
    return out.toString();
  }

  // ---------------------------------------------------------- generation

  String _generateModel(
    dynamic element,
    String className,
    String modelName,
    ConstantReader annotation,
    List<_FieldPlan> plans,
  ) {
    final lower = _lower(className);
    final b = StringBuffer();
    final defParams = <String>[
      "name: ${_q(modelName)}",
      'fields: <FieldDef>[${plans.map((p) => _fieldDefCode(p)).join(', ')}]',
    ];
    final defEndian = _strOrNull(annotation, 'defaultEndian');
    if (defEndian != null) {
      defParams.add('defaultEndian: ${_endianCode(defEndian, element)}');
    }
    final defPrefix = _strOrNull(annotation, 'defaultLengthPrefix');
    if (defPrefix != null) {
      defParams.add('defaultLengthPrefix: ${_prefixCode(defPrefix, element)}');
    }
    b.writeln('ModelDef ${lower}ModelDef() => defineModel(');
    b.writeln('  ModelDef(${defParams.join(', ')}),');
    b.writeln(');');
    b.writeln();
    b.writeln('Map<String, Object?> ${lower}ToRow($className v) => <String, Object?>{' +
        plans.map((p) => '${_q(p.name)}: ${_toRowExpr(p.cat, 'v.${p.name}')}')
            .join(', ') +
        '};');
    b.writeln();
    b.writeln('$className ${lower}FromRow(Map<String, Object?> row) => $className(' +
        plans
            .map((p) => "${p.name}: ${_fromRowExpr(p.cat, "row['${p.name}']", p.name)}")
            .join(', ') +
        ');');
    b.writeln();
    b.writeln('extension ${className}Scribe on $className {');
    b.writeln('  Uint8List toScribeBytes([ScribeOptions? options]) =>');
    b.writeln('      serialize(${lower}ModelDef(), ${lower}ToRow(this), options);');
    b.writeln('  $className copyWith({${plans.map((p) => '${p.typeStr.endsWith('?') ? p.typeStr : '${p.typeStr}?'} ${p.name}').join(', ')}}) =>');
    b.writeln('      $className(${plans.map((p) => '${p.name}: ${p.name} ?? this.${p.name}').join(', ')});');
    b.writeln('}');
    b.writeln();
    b.writeln('$className ${lower}FromScribeBytes(Uint8List bytes, [ScribeOptions? options]) =>');
    b.writeln('    ${lower}FromRow(deserialize(${lower}ModelDef(), bytes, options));');
    b.writeln();
    return b.toString();
  }

  String _generateUnion(
    dynamic element,
    String className,
    String modelName,
    _Ann unionAnn,
  ) {
    final lower = _lower(className);
    final cases = <(int, String)>[];
    final listValue = unionAnn.reader.read('cases').listValue;
    for (final obj in listValue) {
      final cr = ConstantReader(obj);
      final tag = cr.read('tag').intValue;
      final caseType = cr.read('caseType').typeValue;
      final caseEl = _elementOf(caseType);
      final caseName = _nameOf(caseEl);
      if (caseName == null) {
        throw InvalidGenerationSourceError(
          'ScribeUnionCases on $className: cannot resolve case type for tag $tag',
        );
      }
      cases.add((tag, caseName));
    }
    final b = StringBuffer();
    b.writeln(
        'UnionDef ${lower}UnionDef() => UnionDef(name: ${_q(modelName)}, cases: <int, ModelDef>{' +
            cases.map((c) => '${c.$1}: ${_lower(c.$2)}ModelDef()').join(', ') +
            '});');
    b.writeln();
    b.writeln('UnionValue ${lower}ToUnionValue($className v) => switch (v) {');
    for (final (tag, caseName) in cases) {
      b.writeln(
          '  $caseName c => UnionValue(tag: $tag, value: ${_lower(caseName)}ToRow(c)),');
    }
    b.writeln(
        "  _ => throw ScribeFormatError('not a registered case of $className'),");
    b.writeln('};');
    b.writeln();
    b.writeln('$className ${lower}FromUnionValue(UnionValue v) => switch (v.tag) {');
    for (final (tag, caseName) in cases) {
      b.writeln('  $tag => ${_lower(caseName)}FromRow(v.value),');
    }
    b.writeln(
        "  _ => throw ScribeFormatError('Unknown union tag \${v.tag} for $className'),");
    b.writeln('};');
    b.writeln();
    b.writeln('extension ${className}When on $className {');
    b.writeln('  R when<R>({${cases.map((c) => 'required R Function(${c.$2}) ${_lower(c.$2)}').join(', ')}}) => switch (this) {');
    for (final (_, caseName) in cases) {
      b.writeln('    $caseName __v => ${_lower(caseName)}(__v),');
    }
    b.writeln(
        "    _ => throw ScribeFormatError('not a registered case of $className'),");
    b.writeln('  };');
    b.writeln(
        '  R maybeWhen<R>({required R Function() orElse, ${cases.map((c) => 'R Function(${c.$2})? ${_lower(c.$2)}').join(', ')}}) => switch (this) {');
    for (final (_, caseName) in cases) {
      b.writeln('    $caseName __v => ${_lower(caseName)} != null ? ${_lower(caseName)}!(__v) : orElse(),');
    }
    b.writeln('    _ => orElse(),');
    b.writeln('  };');
    b.writeln('}');
    b.writeln();
    return b.toString();
  }

  String _generateEnum(_Cat cat, dynamic errorEl) {
    final el = cat.element;
    final name = cat.name!;
    final lower = _lower(name);
    var underlying = 'int32';
    final ann = _findAnn(el, 'ScribeEnum');
    if (ann != null) {
      underlying = _strOrNull(ann.reader, 'underlying') ?? 'int32';
    }
    if (!_scalarNames.contains(underlying)) {
      throw InvalidGenerationSourceError(
        "ScribeEnum on $name: unknown underlying type '$underlying'",
      );
    }
    final constants = _enumConstants(el);
    final values = <String, int>{};
    for (var i = 0; i < constants.length; i++) {
      final cname = _nameOf(constants[i])!;
      final vAnn = _findAnn(constants[i], 'ScribeEnumValue');
      values[cname] = vAnn != null ? vAnn.reader.read('value').intValue : i;
    }
    final entries =
        values.entries.map((e) => '${_q(e.key)}: ${e.value}').join(', ');
    final b = StringBuffer();
    b.writeln(
        "EnumDef ${lower}EnumDef() => EnumDef(name: ${_q(name)}, underlying: ${_q(underlying)}, values: <String, int>{$entries});");
    b.writeln();
    b.writeln('int ${lower}EnumToValue($name v) => switch (v) {');
    for (final e in values.entries) {
      b.writeln('  $name.${e.key} => ${e.value},');
    }
    b.writeln('};');
    b.writeln();
    b.writeln('$name ${lower}EnumFromValue(Object? v) {');
    b.writeln("  final __n = _scribeInt(v, '$name');");
    b.writeln('  switch (__n) {');
    for (final e in values.entries) {
      b.writeln('    case ${e.value}: return $name.${e.key};');
    }
    b.writeln(
        "    default: throw ScribeFormatError('unknown value \$__n for enum \\'$name\\'');");
    b.writeln('  }');
    b.writeln('}');
    b.writeln();
    return b.toString();
  }

  // -------------------------------------------------------- field emission

  String _fieldDefCode(_FieldPlan p) {
    final a = p.attrs;
    final core = p.cat.kind == 'custom' ? p.cat.elem! : p.cat;
    final params = <String>[
      'name: ${_q(p.name)}',
      'order: ${a.order}',
      "type: ${_q(_wireOf(core))}",
    ];
    if (core.kind == 'list') {
      params.add('element: ${_typeOptionsCode(core.elem!, a)}');
    } else {
      params.addAll(_leafOptionParams(core, a));
    }
    if (core.kind == 'enum') {
      params.add('enumType: ${_lower(core.name!)}EnumDef()');
    }
    if (core.kind == 'model') {
      params.add('model: ${_lower(core.name!)}ModelDef()');
    }
    if (core.kind == 'union') {
      params.add('union: ${_lower(core.name!)}UnionDef()');
    }
    if (a.lengthPrefix != null) {
      params.add('lengthPrefix: ${_prefixCode(a.lengthPrefix!, null)}');
    }
    if (a.fixedLength != null) {
      params.add('fixedLength: ${a.fixedLength}');
    }
    if (a.bitWidth != null) {
      params.add('bitWidth: ${a.bitWidth}');
      if (a.bitOffset != null) {
        params.add('bitOffset: ${a.bitOffset}');
      }
    }
    if (a.countFrom != null) {
      params.add('countFrom: ${_q(a.countFrom!)}');
    }
    if (a.when != null) {
      params.add('when: ${_q(a.when!)}');
    }
    if (a.optional || p.cat.nullable) {
      params.add('optional: true');
    }
    if (a.padAfter != null) {
      params.add('padAfter: ${a.padAfter}');
    }
    if (a.converter != null) {
      params.add('converterName: ${_q(a.converter!)}');
    }
    return 'FieldDef(${params.join(', ')})';
  }

  String _typeOptionsCode(_Cat c, _FAttrs a) {
    final core = c.kind == 'custom' ? c.elem! : c;
    final params = <String>["type: ${_q(_wireOf(core))}"];
    if (core.kind == 'list') {
      params.add('element: ${_typeOptionsCode(core.elem!, a)}');
    } else {
      params.addAll(_leafOptionParams(core, a));
    }
    if (core.kind == 'enum') {
      params.add('enumType: ${_lower(core.name!)}EnumDef()');
    }
    if (core.kind == 'model') {
      params.add('model: ${_lower(core.name!)}ModelDef()');
    }
    if (core.kind == 'union') {
      params.add('union: ${_lower(core.name!)}UnionDef()');
    }
    return 'TypeOptions(${params.join(', ')})';
  }

  List<String> _leafOptionParams(_Cat core, _FAttrs a) {
    final params = <String>[];
    if (a.endian != null) {
      params.add('endian: ${_endianCode(a.endian!, null)}');
    }
    if (a.format != null && a.format != 'default') {
      params.add('format: ${_formatCode(a.format!)}');
    }
    if (a.textEncoding != null && core.kind == 'string') {
      params.add('textEncoding: ${_encodingCode(a.textEncoding!, null)}');
    }
    return params;
  }

  String _toRowExpr(_Cat cat, String expr) {
    if (cat.nullable) {
      return '$expr == null ? null : ${_toRowExpr(cat.unwrapped(), expr)}';
    }
    switch (cat.kind) {
      case 'custom':
        return _toRowExpr(cat.elem!, expr);
      case 'list':
        return '($expr as Iterable).map((__e) => ${_toRowExpr(cat.elem!, '__e')}).toList()';
      case 'enum':
        return '${_lower(cat.name!)}EnumToValue($expr)';
      case 'model':
        return '${_lower(cat.name!)}ToRow($expr)';
      case 'union':
        return '${_lower(cat.name!)}ToUnionValue($expr)';
      default:
        return expr;
    }
  }

  String _fromRowExpr(_Cat cat, String expr, String fieldName) {
    if (cat.nullable) {
      return '$expr == null ? null : ${_fromRowExpr(cat.unwrapped(), expr, fieldName)}';
    }
    switch (cat.kind) {
      case 'custom':
        return _fromRowExpr(cat.elem!, expr, fieldName);
      case 'int':
        return "_scribeInt($expr, '$fieldName')";
      case 'double':
        return "_scribeDouble($expr, '$fieldName')";
      case 'bool':
        return "_scribeBool($expr, '$fieldName')";
      case 'string' || 'char':
        return "_scribeString($expr, '$fieldName')";
      case 'bytes':
        return "_scribeBytes($expr, '$fieldName')";
      case 'bigint':
        return "_scribeBigInt($expr, '$fieldName')";
      case 'datetimeticks':
        return "($expr is DateTime ? ($expr as DateTime).millisecondsSinceEpoch : _scribeInt($expr, '$fieldName'))";
      case 'timespan':
        return "_scribeInt($expr, '$fieldName')";
      case 'datetime':
        return '($expr as DateTime)';
      case 'decimal':
        return '($expr as ScribeDecimal)';
      case 'guid':
        return '($expr as ScribeGuid)';
      case 'float16':
        return "_scribeDouble($expr, '$fieldName')";
      case 'dto':
        return '($expr as ScribeDateTimeOffset)';
      case 'enum':
        return '${_lower(cat.name!)}EnumFromValue($expr)';
      case 'model':
        return '${_lower(cat.name!)}FromRow(($expr as Map).cast<String, Object?>())';
      case 'union':
        return '${_lower(cat.name!)}FromUnionValue($expr as UnionValue)';
      case 'list':
        return '($expr as List).map((__e) => ${_fromRowExpr(cat.elem!, '__e', fieldName)}).toList()';
      default:
        return expr;
    }
  }

  // ------------------------------------------------------------- categories

  _ParsedCat _parseCat(dynamic dartType, String ctx, dynamic errEl) {
    if (dartType == null) {
      throw InvalidGenerationSourceError('$ctx: unknown field type');
    }
    final full = (_try(() => dartType.getDisplayString(withNullability: true)) ??
            _try(() => dartType.toString()))
        ?.toString()
        .trim() ??
        '';
    final core = full;
    final topNullable = core.endsWith('?');
    final noNullable = topNullable ? core.substring(0, core.length - 1).trim() : core;
    final baseName = noNullable.split('<').first.trim();
    final el = _elementOf(dartType);
    var cat = _parseCatCore(noNullable, baseName, el, dartType, ctx, errEl);
    cat = cat.unwrappedCopy()..nullable = topNullable;
    return _ParsedCat(cat, topNullable);
  }

  _Cat _parseCatCore(
    String core,
    String baseName,
    dynamic el,
    dynamic dartType,
    String ctx,
    dynamic errEl,
  ) {
    if ((baseName == 'List' || baseName == 'Iterable') && core.contains('<')) {
      final tas = _try(() => dartType.typeArguments);
      _Cat inner;
      if (tas is List && tas.isNotEmpty) {
        inner = _parseCat(tas.first, ctx, errEl).cat;
      } else {
        inner = _parseCatString(_balancedInner(core), ctx, errEl);
      }
      return _Cat('list', elem: inner);
    }
    switch (baseName) {
      case 'int':
        return _Cat('int', wire: 'int32');
      case 'double':
        return _Cat('double', wire: 'float64');
      case 'bool':
        return _Cat('bool');
      case 'String':
        return _Cat('string');
      case 'Uint8List':
        return _Cat('bytes');
      case 'BigInt':
        return _Cat('bigint');
      case 'DateTime':
        return _Cat('datetime');
      case 'ScribeDecimal':
        return _Cat('decimal');
      case 'ScribeGuid':
        return _Cat('guid');
      case 'ScribeDateTimeOffset':
        return _Cat('dto');
    }
    if (baseName == 'Object' || baseName == 'dynamic' || baseName == 'Never') {
      throw InvalidGenerationSourceError('$ctx: unsupported field type $core');
    }
    if (baseName == 'List' || baseName == 'Iterable') {
      throw InvalidGenerationSourceError('$ctx: raw $baseName needs an element type (List<T>)');
    }
    if (baseName == 'Set' || baseName == 'Map') {
      throw InvalidGenerationSourceError('$ctx: $baseName fields are not supported (use List<T>)');
    }
    if (el != null && _isEnumEl(el)) {
      return _Cat('enum', name: baseName, element: el);
    }
    if (el != null && _findAnn(el, 'ScribeUnionCases') != null) {
      return _Cat('union', name: baseName, element: el);
    }
    if (el != null && _findAnn(el, 'ScribeModel') != null) {
      return _Cat('model', name: baseName, element: el);
    }
    if (el == null) {
      return _Cat('model', name: baseName);
    }
    throw InvalidGenerationSourceError(
      '$ctx: type $baseName is not a @ScribeModel class, enum, or union root',
    );
  }

  _Cat _parseCatString(String s, String ctx, dynamic errEl) {
    final t = s.trim();
    final nullable = t.endsWith('?');
    final core = nullable ? t.substring(0, t.length - 1).trim() : t;
    final base = core.split('<').first.trim();
    _Cat cat;
    if ((base == 'List' || base == 'Iterable') && core.contains('<')) {
      cat = _Cat('list', elem: _parseCatString(_balancedInner(core), ctx, errEl));
    } else {
      cat = switch (base) {
        'int' => _Cat('int', wire: 'int32'),
        'double' => _Cat('double', wire: 'float64'),
        'bool' => _Cat('bool'),
        'String' => _Cat('string'),
        'Uint8List' => _Cat('bytes'),
        'BigInt' => _Cat('bigint'),
        'DateTime' => _Cat('datetime'),
        'ScribeDecimal' => _Cat('decimal'),
        'ScribeGuid' => _Cat('guid'),
        'ScribeDateTimeOffset' => _Cat('dto'),
        _ => _Cat('model', name: base),
      };
    }
    cat.nullable = nullable;
    return cat;
  }

  _Cat _applyOverride(_ParsedCat parsed, _FAttrs attrs, String ctx, dynamic errEl) {
    final ov = attrs.type;
    if (ov == null) {
      return parsed.cat;
    }
    final inferred = parsed.cat.unwrapped();
    _Cat result;
    switch (ov) {
      case 'enum':
        if (inferred.kind != 'enum') {
          throw InvalidGenerationSourceError('$ctx: type "enum" override on a non-enum field');
        }
        result = inferred;
        break;
      case 'array':
        if (inferred.kind != 'list') {
          throw InvalidGenerationSourceError('$ctx: type "array" override needs a List<T> field');
        }
        result = inferred;
        break;
      case 'string':
        result = _Cat('string');
        break;
      case 'bytes':
        result = _Cat('bytes');
        break;
      case 'model':
        if (inferred.name == null) {
          throw InvalidGenerationSourceError('$ctx: type "model" override needs a model/enum/union field type');
        }
        result = _Cat('model', name: inferred.name, element: inferred.element);
        break;
      case 'custom':
        if (attrs.converter == null) {
          throw InvalidGenerationSourceError(
            '$ctx: type "custom" needs a @ScribeConverterAttribute',
          );
        }
        result = _Cat('custom', elem: inferred);
        break;
      default:
        if (!_scalarNames.contains(ov)) {
          throw InvalidGenerationSourceError('$ctx: unknown type override "$ov"');
        }
        result = _scalarCat(ov);
    }
    result.nullable = parsed.cat.nullable;
    return result;
  }

  _Cat _scalarCat(String wire) {
    return switch (wire) {
      'bool' => _Cat('bool'),
      'byte' || 'sbyte' || 'int16' || 'uint16' || 'int32' || 'uint32' || 'int64' ||
      'uint64' =>
        _Cat('int', wire: wire),
      'char' => _Cat('char'),
      'float16' => _Cat('float16'),
      'float32' => _Cat('double', wire: 'float32'),
      'float64' => _Cat('double', wire: 'float64'),
      'guid' => _Cat('guid'),
      'datetime' => _Cat('datetimeticks'),
      'timespan' => _Cat('timespan'),
      'datetimeoffset' => _Cat('dto'),
      'decimal' => _Cat('decimal'),
      _ => _Cat('int', wire: 'int32'),
    };
  }

  String _wireOf(_Cat c) {
    return switch (c.kind) {
      'int' => c.wire ?? 'int32',
      'double' => c.wire ?? 'float64',
      'bool' => 'bool',
      'string' => 'string',
      'bytes' => 'bytes',
      'bigint' => 'uint64',
      'decimal' => 'decimal',
      'guid' => 'guid',
      'float16' => 'float16',
      'dto' => 'datetimeoffset',
      'datetime' || 'datetimeticks' => 'datetime',
      'timespan' => 'timespan',
      'char' => 'char',
      'enum' => 'enum',
      'model' => 'model',
      'union' => 'union',
      'list' => 'array',
      'custom' => _wireOf(c.elem!),
      _ => 'int32',
    };
  }

  List<_Cat> _collectEnums(List<_FieldPlan> plans) {
    final out = <_Cat>[];
    final seen = <String>{};
    void walk(_Cat c) {
      final core = c.kind == 'custom' ? c.elem! : c;
      if (core.kind == 'enum' && core.element != null && seen.add(core.name!)) {
        out.add(core);
      }
      if (core.kind == 'list') {
        walk(core.elem!);
      }
    }

    for (final p in plans) {
      walk(p.cat);
    }
    return out;
  }

  // ------------------------------------------------------------ option codes

  String _endianCode(String s, dynamic errEl) {
    return switch (s) {
      'little' => 'Endian.little',
      'big' => 'Endian.big',
      _ => throw InvalidGenerationSourceError('unknown endian "$s" (expected "little" or "big")'),
    };
  }

  String _prefixCode(String s, dynamic errEl) {
    return switch (s) {
      'varUInt32' => 'LengthPrefixName.varUInt32',
      'u8' => 'LengthPrefixName.u8',
      'u16' => 'LengthPrefixName.u16',
      'u32' => 'LengthPrefixName.u32',
      'none' => 'LengthPrefixName.none',
      _ => throw InvalidGenerationSourceError('unknown lengthPrefix "$s"'),
    };
  }

  String _formatCode(String s) {
    return switch (s) {
      'uint24' => 'IntFormat.uint24',
      'int24' => 'IntFormat.int24',
      'uint48' => 'IntFormat.uint48',
      'int48' => 'IntFormat.int48',
      'varUInt32' => 'IntFormat.varUInt32',
      'varInt32' => 'IntFormat.varInt32',
      'sevenBit' => 'IntFormat.sevenBit',
      _ => throw InvalidGenerationSourceError('unknown format "$s"'),
    };
  }

  String _encodingCode(String s, dynamic errEl) {
    return switch (s) {
      'utf8' => 'ScribeTextEncoding.utf8',
      'ascii' => 'ScribeTextEncoding.ascii',
      'latin1' => 'ScribeTextEncoding.latin1',
      'utf16' => 'ScribeTextEncoding.utf16',
      _ => throw InvalidGenerationSourceError(
        'unknown textEncoding "$s" (the Dart port supports utf8/ascii/latin1/utf16)',
      ),
    };
  }
}

const _scalarNames = <String>{
  'bool', 'byte', 'sbyte', 'int16', 'uint16', 'char', 'int32', 'uint32',
  'int64', 'uint64', 'float16', 'float32', 'float64', 'guid', 'datetime',
  'timespan', 'datetimeoffset', 'decimal',
};

const _helpers = r'''
// ignore_for_file: unused_element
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

''';

class _Cat {
  final String kind;
  final _Cat? elem;
  final String? name;
  final dynamic element;
  final String? wire;
  bool nullable = false;

  _Cat(this.kind, {this.elem, this.name, this.element, this.wire});

  _Cat unwrapped() => kind == 'custom' ? elem!.unwrapped() : this;

  _Cat unwrappedCopy() => _Cat(kind, elem: elem, name: name, element: element, wire: wire);
}

class _ParsedCat {
  final _Cat cat;
  final bool nullable;
  _ParsedCat(this.cat, this.nullable);
}

class _FieldPlan {
  final String name;
  final _FAttrs attrs;
  final _Cat cat;
  final String typeStr;
  _FieldPlan(this.name, this.attrs, this.cat, this.typeStr);
}

class _FAttrs {
  int order = -1;
  String? type;
  String? endian;
  String? format;
  String? lengthPrefix;
  String? textEncoding;
  int? fixedLength;
  int? bitOffset;
  int? bitWidth;
  String? when;
  String? countFrom;
  bool optional = false;
  int? padAfter;
  String? converter;
  bool ignore = false;
  bool hasField = false;
}

class _Ann {
  final String className;
  final ConstantReader reader;
  _Ann(this.className, this.reader);
}

dynamic _try(dynamic Function() f) {
  try {
    return f();
  } catch (_) {
    return null;
  }
}

String? _nameOf(dynamic el) {
  if (el == null) {
    return null;
  }
  final v = _try(() => el.name3) ?? _try(() => el.name);
  return v?.toString();
}

dynamic _elementOf(dynamic t) {
  if (t == null) {
    return null;
  }
  return _try(() => t.element2) ?? _try(() => t.element);
}

bool _isEnumEl(dynamic el) =>
    el != null && (_try(() => el.isEnum) == true || _try(() => el.isEnum2) == true);

List<dynamic> _annotationsRaw(dynamic el) {
  final meta = _try(() => el.metadata2) ?? _try(() => el.metadata);
  final anns = meta == null ? null : _try(() => meta.annotations);
  return anns is List ? anns.cast<dynamic>() : const <dynamic>[];
}

List<_Ann> _annotationsOf(dynamic el) {
  final out = <_Ann>[];
  for (final a in _annotationsRaw(el)) {
    final annEl = _try(() => a.element2) ?? _try(() => a.element);
    if (annEl == null) {
      continue;
    }
    final enc = _try(() => annEl.enclosingElement2) ?? _try(() => annEl.enclosingElement);
    final cn = _nameOf(enc);
    final dv = _try(() => a.computeConstantValue());
    if (cn == null || dv == null) {
      continue;
    }
    out.add(_Ann(cn, ConstantReader(dv)));
  }
  return out;
}

_Ann? _findAnn(dynamic el, String name) {
  for (final a in _annotationsOf(el)) {
    if (a.className == name) {
      return a;
    }
  }
  return null;
}

String? _strOrNull(ConstantReader r, String n) {
  final v = r.read(n);
  return v.isNull ? null : v.stringValue;
}

int? _intOrNull(ConstantReader r, String n) {
  final v = r.read(n);
  return v.isNull ? null : v.intValue;
}

_FAttrs _readFieldAttrs(dynamic fieldEl) {
  final a = _FAttrs();
  for (final ann in _annotationsOf(fieldEl)) {
    if (ann.className == 'ScribeIgnore') {
      a.ignore = true;
    }
    if (ann.className == 'ScribeConverterAttribute') {
      a.converter = ann.reader.read('name').stringValue;
    }
    if (ann.className == 'ScribeField') {
      a.hasField = true;
      final r = ann.reader;
      a.order = r.read('order').intValue;
      a.type = _strOrNull(r, 'type');
      a.endian = _strOrNull(r, 'endian');
      a.format = _strOrNull(r, 'format');
      a.lengthPrefix = _strOrNull(r, 'lengthPrefix');
      a.textEncoding = _strOrNull(r, 'textEncoding');
      a.fixedLength = _intOrNull(r, 'fixedLength');
      a.bitOffset = _intOrNull(r, 'bitOffset');
      a.bitWidth = _intOrNull(r, 'bitWidth');
      a.when = _strOrNull(r, 'when');
      a.countFrom = _strOrNull(r, 'countFrom');
      a.optional = r.read('optional').boolValue;
      a.padAfter = _intOrNull(r, 'padAfter');
    }
  }
  return a;
}

List<dynamic> _fieldsOf(dynamic cls) {
  final v = _try(() => cls.fields2) ?? _try(() => cls.fields);
  return v is List ? v.cast<dynamic>() : const <dynamic>[];
}

List<dynamic> _allFields(dynamic cls) {
  final out = <dynamic>[];
  final seen = <String>{};
  dynamic cur = cls;
  while (cur != null) {
    final cn = _nameOf(cur);
    if (cn == null || cn == 'Object' || !seen.add(cn)) {
      break;
    }
    out.addAll(_fieldsOf(cur));
    final superType = _try(() => cur.supertype);
    cur = _elementOf(superType);
  }
  return out;
}

List<dynamic> _enumConstants(dynamic el) {
  final direct = _try(() => el.constants);
  if (direct is List && direct.isNotEmpty) {
    return direct.cast<dynamic>();
  }
  final fields = _fieldsOf(el);
  final flagged = fields.where((f) => _try(() => f.isEnumConstant) == true).toList();
  return flagged.isNotEmpty ? flagged : fields;
}

String _lower(String name) =>
    name.isEmpty ? name : name[0].toLowerCase() + name.substring(1);

String _q(String s) => "'${s.replaceAll('\\', r'\\').replaceAll("'", r"\'")}'";

String _balancedInner(String core) {
  final start = core.indexOf('<');
  var depth = 0;
  for (var i = start; i < core.length; i++) {
    if (core[i] == '<') {
      depth++;
    } else if (core[i] == '>') {
      depth--;
      if (depth == 0) {
        return core.substring(start + 1, i);
      }
    }
  }
  return core.substring(start + 1);
}
