// Schema IDL parser (mirrors ScribeIdl.Parse in .NET): a small text
// grammar —
//   enum Name : underlying { A = 1, B = 2 }
//   model Name { order: type name (options); ... }
//   union Name { tag: CaseModel; ... }
// Semicolons are optional and '#' starts a line comment. Field types
// are the scalar names (bool, byte, ..., float, double, half, char,
// string, bytes, guid, datetime, timespan, datetimeoffset, decimal;
// int32-style aliases accepted), a declared enum/model/union name,
// T[] for arrays or list<T> for lists ('bytes' may not be a
// collection element). Options mirror FieldDef: format, endian,
// prefix, encoding, fixedLength, countFrom, when (quoted), optional,
// padAfter, bitOffset, bitWidth. All failures throw
// [ScribeFormatError] with the line number.

import 'errors.dart';
import 'types.dart';

/// A parsed IDL document: model, enum and union definitions in
/// source order per kind.
class ScribeIdlDocument {
  /// Creates an IDL document.
  const ScribeIdlDocument({required this.models, required this.enums, required this.unions});

  /// Model definitions (pass through defineModel before use if desired).
  final List<ModelDef> models;

  /// Enum definitions (each carries its declared `name`).
  final List<EnumDef> enums;

  /// Union definitions whose cases reference the parsed models by tag.
  final List<UnionDef> unions;
}

const Map<String, String> _idlScalars = {
  'bool': 'bool',
  'byte': 'byte',
  'sbyte': 'sbyte',
  'short': 'int16',
  'int16': 'int16',
  'ushort': 'uint16',
  'uint16': 'uint16',
  'int': 'int32',
  'int32': 'int32',
  'uint': 'uint32',
  'uint32': 'uint32',
  'long': 'int64',
  'int64': 'int64',
  'ulong': 'uint64',
  'uint64': 'uint64',
  'float': 'float32',
  'double': 'float64',
  'half': 'float16',
  'char': 'char',
  'string': 'string',
  'guid': 'guid',
  'datetime': 'datetime',
  'timespan': 'timespan',
  'datetimeoffset': 'datetimeoffset',
  'decimal': 'decimal',
};

const Set<String> _idlIntegral = {
  'byte',
  'sbyte',
  'short',
  'int16',
  'ushort',
  'uint16',
  'int',
  'int32',
  'uint',
  'uint32',
  'long',
  'int64',
  'ulong',
  'uint64',
};

class _IdlToken {
  const _IdlToken(this.kind, this.text, this.line);
  final String kind; // ident | number | string | punct | eof
  final String text;
  final int line;
}

ScribeFormatError _idlFail(int line, String message) =>
    ScribeFormatError('IDL line $line: $message');

List<_IdlToken> _tokenizeIdl(String text) {
  final tokens = <_IdlToken>[];
  var i = 0;
  var line = 1;
  bool isAlpha(String ch) => RegExp(r'[A-Za-z_]').hasMatch(ch);
  bool isAlnum(String ch) => RegExp(r'[A-Za-z0-9_]').hasMatch(ch);
  bool isDigit(String ch) => RegExp(r'[0-9]').hasMatch(ch);
  while (i < text.length) {
    final ch = text[i];
    if (ch == '\n') {
      line++;
      i++;
      continue;
    }
    if (ch == ' ' || ch == '\t' || ch == '\r') {
      i++;
      continue;
    }
    if (ch == '#') {
      while (i < text.length && text[i] != '\n') {
        i++;
      }
      continue;
    }
    if (ch == '"') {
      final startLine = line;
      i++;
      final value = StringBuffer();
      var closed = false;
      while (i < text.length) {
        final c = text[i];
        if (c == '"') {
          closed = true;
          i++;
          break;
        }
        if (c == '\n') line++;
        if (c == '\\' && i + 1 < text.length) {
          final next = text[i + 1];
          value.write(next == 'n' ? '\n' : next == 't' ? '\t' : next);
          i += 2;
          continue;
        }
        value.write(c);
        i++;
      }
      if (!closed) throw _idlFail(startLine, 'unterminated string literal.');
      tokens.add(_IdlToken('string', value.toString(), startLine));
      continue;
    }
    if (isAlpha(ch)) {
      final start = i;
      while (i < text.length && isAlnum(text[i])) {
        i++;
      }
      tokens.add(_IdlToken('ident', text.substring(start, i), line));
      continue;
    }
    if (isDigit(ch)) {
      final start = i;
      while (i < text.length && isDigit(text[i])) {
        i++;
      }
      tokens.add(_IdlToken('number', text.substring(start, i), line));
      continue;
    }
    tokens.add(_IdlToken('punct', ch, line));
    i++;
  }
  tokens.add(_IdlToken('eof', '', line));
  return tokens;
}

class _RawIdlField {
  const _RawIdlField(this.order, this.typeText, this.isList, this.isArray,
      this.name, this.options, this.line);
  final int order;
  final String typeText;
  final bool isList;
  final bool isArray;
  final String name;
  final Map<String, String> options;
  final int line;
}

class _RawIdlModel {
  const _RawIdlModel(this.name, this.fields, this.line);
  final String name;
  final List<_RawIdlField> fields;
  final int line;
}

class _RawIdlEnum {
  const _RawIdlEnum(this.name, this.underlying, this.members, this.line);
  final String name;
  final String underlying;
  final List<({String name, int value, int line})> members;
  final int line;
}

class _RawIdlUnion {
  const _RawIdlUnion(this.name, this.cases, this.line);
  final String name;
  final List<({int tag, String typeName, int line})> cases;
  final int line;
}

/// Parses IDL text into model/enum/union definitions usable with
/// serialize/deserialize and every schema exporter.
ScribeIdlDocument parseIdl(String text) {
  final tokens = _tokenizeIdl(text);
  var pos = 0;
  _IdlToken peek() => tokens[pos];
  _IdlToken next() => tokens[pos++];
  Never fail(_IdlToken token, String message) =>
      throw _idlFail(token.line, message);
  _IdlToken expectPunct(String p) {
    final token = next();
    if (token.kind != 'punct' || token.text != p) {
      fail(token,
          "expected '$p' but found ${token.kind == 'eof' ? 'end of input' : "'${token.text}'"}.");
    }
    return token;
  }

  _IdlToken expectIdent(String what) {
    final token = next();
    if (token.kind != 'ident') {
      fail(token,
          "expected $what but found ${token.kind == 'eof' ? 'end of input' : "'${token.text}'"}.");
    }
    return token;
  }

  _IdlToken expectNumber(String what) {
    final token = next();
    if (token.kind != 'number') {
      fail(token,
          "expected $what but found ${token.kind == 'eof' ? 'end of input' : "'${token.text}'"}.");
    }
    return token;
  }

  void skipSep() {
    while (peek().kind == 'punct' && (peek().text == ';' || peek().text == ',')) {
      pos++;
    }
  }

  bool atPunct(String p) => peek().kind == 'punct' && peek().text == p;

  final rawModels = <_RawIdlModel>[];
  final rawEnums = <_RawIdlEnum>[];
  final rawUnions = <_RawIdlUnion>[];

  while (peek().kind != 'eof') {
    final keyword = expectIdent("a declaration ('enum', 'model' or 'union')");
    if (keyword.text == 'enum') {
      final nameTok = expectIdent('an enum name');
      expectPunct(':');
      final underlyingTok = expectIdent('an enum underlying type');
      expectPunct('{');
      final members = <({String name, int value, int line})>[];
      while (!atPunct('}')) {
        if (peek().kind == 'eof') {
          fail(peek(), "enum '${nameTok.text}' is missing its closing '}'.");
        }
        final memberTok = expectIdent('an enum member name');
        expectPunct('=');
        final negative = atPunct('-');
        if (negative) pos++;
        final valueTok = expectNumber('an enum member value');
        members.add((
          name: memberTok.text,
          value: (negative ? -1 : 1) * int.parse(valueTok.text),
          line: memberTok.line
        ));
        skipSep();
      }
      expectPunct('}');
      rawEnums.add(
          _RawIdlEnum(nameTok.text, underlyingTok.text, members, keyword.line));
    } else if (keyword.text == 'model') {
      final nameTok = expectIdent('a model name');
      expectPunct('{');
      final fields = <_RawIdlField>[];
      while (!atPunct('}')) {
        if (peek().kind == 'eof') {
          fail(peek(), "model '${nameTok.text}' is missing its closing '}'.");
        }
        final orderTok = expectNumber('a field order');
        expectPunct(':');
        final typeTok = expectIdent('a field type');
        var typeText = typeTok.text;
        var isList = false;
        var isArray = false;
        if (typeText == 'list' && atPunct('<')) {
          pos++;
          final innerTok = expectIdent('a list element type');
          typeText = innerTok.text;
          expectPunct('>');
          isList = true;
        }
        if (atPunct('[')) {
          pos++;
          expectPunct(']');
          isArray = true;
        }
        final fieldNameTok = expectIdent('a field name');
        final options = <String, String>{};
        if (atPunct('(')) {
          pos++;
          for (;;) {
            final optTok = expectIdent('an option name');
            if (atPunct('=')) {
              pos++;
              final valueTok = next();
              if (valueTok.kind != 'ident' &&
                  valueTok.kind != 'string' &&
                  valueTok.kind != 'number') {
                fail(valueTok, "expected a value for option '${optTok.text}'.");
              }
              options[optTok.text] = valueTok.text;
            } else {
              options[optTok.text] = 'true';
            }
            if (atPunct(',')) {
              pos++;
              continue;
            }
            break;
          }
          expectPunct(')');
        }
        fields.add(_RawIdlField(int.parse(orderTok.text), typeText, isList,
            isArray, fieldNameTok.text, options, orderTok.line));
        skipSep();
      }
      expectPunct('}');
      rawModels.add(_RawIdlModel(nameTok.text, fields, keyword.line));
    } else if (keyword.text == 'union') {
      final nameTok = expectIdent('a union name');
      expectPunct('{');
      final cases = <({int tag, String typeName, int line})>[];
      while (!atPunct('}')) {
        if (peek().kind == 'eof') {
          fail(peek(), "union '${nameTok.text}' is missing its closing '}'.");
        }
        final tagTok = expectNumber('a union tag');
        expectPunct(':');
        final caseTok = expectIdent('a union case model name');
        cases.add((
          tag: int.parse(tagTok.text),
          typeName: caseTok.text,
          line: tagTok.line
        ));
        skipSep();
      }
      expectPunct('}');
      rawUnions.add(_RawIdlUnion(nameTok.text, cases, keyword.line));
    } else {
      fail(keyword,
          "expected 'enum', 'model' or 'union' but found '${keyword.text}'.");
    }
  }

  // ---- validation + resolution ------------------------------------------
  final declared = <String, int>{};
  void declare(String name, int line) {
    if (declared.containsKey(name)) {
      throw _idlFail(line, "duplicate declaration '$name'.");
    }
    declared[name] = line;
  }

  for (final e in rawEnums) {
    declare(e.name, e.line);
  }
  for (final m in rawModels) {
    declare(m.name, m.line);
  }
  for (final u in rawUnions) {
    declare(u.name, u.line);
  }

  final enums = <EnumDef>[];
  final enumByName = <String, EnumDef>{};
  for (final raw in rawEnums) {
    if (!_idlIntegral.contains(raw.underlying)) {
      throw _idlFail(raw.line,
          "enum '${raw.name}' underlying type '${raw.underlying}' is not an integral type.");
    }
    final values = <String, int>{};
    final seenValues = <int, String>{};
    for (final member in raw.members) {
      if (values.containsKey(member.name)) {
        throw _idlFail(member.line,
            "duplicate member '${member.name}' in enum '${raw.name}'.");
      }
      if (seenValues.containsKey(member.value)) {
        throw _idlFail(
            member.line,
            "duplicate value ${member.value} in enum '${raw.name}' ('${seenValues[member.value]}' and '${member.name}').");
      }
      values[member.name] = member.value;
      seenValues[member.value] = member.name;
    }
    final def = EnumDef(
        name: raw.name, underlying: _idlScalars[raw.underlying]!, values: values);
    enums.add(def);
    enumByName[raw.name] = def;
  }

  final models = <ModelDef>[];
  final modelByName = <String, ModelDef>{};
  for (final raw in rawModels) {
    final model = ModelDef(name: raw.name, fields: []);
    models.add(model);
    modelByName[raw.name] = model;
  }

  final unions = <UnionDef>[];
  final unionByName = <String, UnionDef>{};
  for (final raw in rawUnions) {
    final union = UnionDef(name: raw.name, cases: {});
    unions.add(union);
    unionByName[raw.name] = union;
  }

  TypeOptions resolveElement(String typeText, int line, bool asElement) {
    if (typeText == 'bytes') {
      if (asElement) {
        throw _idlFail(line, "'bytes' cannot be a collection element type.");
      }
      return const TypeOptions(type: 'bytes');
    }
    final scalar = _idlScalars[typeText];
    if (scalar != null) return TypeOptions(type: scalar);
    final enumDef = enumByName[typeText];
    if (enumDef != null) return TypeOptions(type: 'enum', enumType: enumDef);
    final modelDef = modelByName[typeText];
    if (modelDef != null) {
      return TypeOptions(type: 'model', model: modelDef);
    }
    final unionDef = unionByName[typeText];
    if (unionDef != null) {
      return TypeOptions(type: 'union', union: unionDef);
    }
    throw _idlFail(line, "unknown type '$typeText'.");
  }

  int intOption(String value, String optName, int line) {
    if (!RegExp(r'^-?\d+$').hasMatch(value)) {
      throw _idlFail(
          line, "option '$optName' expects an integer but found '$value'.");
    }
    return int.parse(value);
  }

  for (final raw in rawModels) {
    final model = modelByName[raw.name]!;
    final fieldNames = <String>{};
    final orderGroups = <int, List<_RawIdlField>>{};
    for (final field in raw.fields) {
      if (!fieldNames.add(field.name)) {
        throw _idlFail(field.line,
            "duplicate field name '${field.name}' in model '${raw.name}'.");
      }
      orderGroups.putIfAbsent(field.order, () => []).add(field);
    }
    orderGroups.forEach((order, group) {
      if (group.length > 1 &&
          !group.every((f) => f.options.containsKey('bitWidth'))) {
        throw _idlFail(group[1].line,
            "duplicate order $order in model '${raw.name}' (only bit fields may share an order).");
      }
    });

    for (final field in raw.fields) {
      final element =
          resolveElement(field.typeText, field.line, field.isList || field.isArray);
      var type = element.type;
      TypeOptions? arrayElement;
      String? collection;
      if (field.isArray) {
        type = 'array';
        arrayElement = element;
        collection = 'array';
      }
      if (field.isList) {
        type = 'array';
        arrayElement = element;
        collection = 'list';
      }
      Endian? endian;
      IntFormat? format;
      LengthPrefixName? prefix;
      ScribeTextEncoding? encoding;
      int? fixedLength;
      int? padAfter;
      int? bitOffset;
      int? bitWidth;
      String? countFrom;
      String? when;
      var optional = false;
      for (final opt in field.options.entries) {
        final optName = opt.key;
        final optValue = opt.value;
        switch (optName) {
          case 'format':
            const formats = <String, IntFormat>{
              'default': IntFormat.defaultFormat,
              'uint24': IntFormat.uint24,
              'int24': IntFormat.int24,
              'uint48': IntFormat.uint48,
              'int48': IntFormat.int48,
              'varuint32': IntFormat.varUInt32,
              'varint32': IntFormat.varInt32,
              'sevenbit': IntFormat.sevenBit,
              'sevenbitencodedint': IntFormat.sevenBit,
            };
            final f = formats[optValue.toLowerCase()];
            if (f == null) {
              throw _idlFail(field.line,
                  "unknown format '$optValue' on member '${field.name}'.");
            }
            if (f != IntFormat.defaultFormat) format = f;
            break;
          case 'endian':
            if (optValue != 'little' && optValue != 'big') {
              throw _idlFail(field.line,
                  "option 'endian' on member '${field.name}' must be 'little' or 'big'.");
            }
            endian = parseEndian(optValue);
            break;
          case 'prefix':
            const prefixes = <String, LengthPrefixName>{
              'varuint32': LengthPrefixName.varUInt32,
              'u8': LengthPrefixName.u8,
              'u16': LengthPrefixName.u16,
              'u32': LengthPrefixName.u32,
              'none': LengthPrefixName.none,
            };
            final p = prefixes[optValue.toLowerCase()];
            if (p == null) {
              throw _idlFail(field.line,
                  "unknown prefix '$optValue' on member '${field.name}'.");
            }
            prefix = p;
            break;
          case 'encoding':
            const encodings = <String, ScribeTextEncoding>{
              'utf8': ScribeTextEncoding.utf8,
              'ascii': ScribeTextEncoding.ascii,
              'latin1': ScribeTextEncoding.latin1,
              'utf16': ScribeTextEncoding.utf16,
            };
            final enc = encodings[optValue.toLowerCase().replaceAll('-', '')];
            if (enc == null) {
              throw _idlFail(field.line,
                  "unknown encoding '$optValue' on member '${field.name}'.");
            }
            encoding = enc;
            break;
          case 'fixedLength':
            fixedLength = intOption(optValue, optName, field.line);
            break;
          case 'padAfter':
            padAfter = intOption(optValue, optName, field.line);
            break;
          case 'bitOffset':
            bitOffset = intOption(optValue, optName, field.line);
            break;
          case 'bitWidth':
            bitWidth = intOption(optValue, optName, field.line);
            break;
          case 'countFrom':
            countFrom = optValue;
            break;
          case 'when':
            when = optValue;
            break;
          case 'optional':
            if (optValue == 'true') {
              optional = true;
            } else if (optValue == 'false') {
              optional = false;
            } else {
              throw _idlFail(field.line,
                  "option 'optional' on member '${field.name}' must be true or false.");
            }
            break;
          default:
            throw _idlFail(field.line,
                "unknown option '$optName' on member '${field.name}'.");
        }
      }
      model.fields.add(FieldDef(
        name: field.name,
        order: field.order,
        type: type,
        endian: endian,
        format: format,
        lengthPrefix: prefix,
        textEncoding: encoding,
        fixedLength: fixedLength,
        model: element.model,
        union: element.union,
        enumType: element.enumType,
        element: arrayElement,
        collection: collection,
        bitOffset: bitOffset,
        bitWidth: bitWidth,
        countFrom: countFrom,
        when: when,
        optional: optional,
        padAfter: padAfter,
      ));
    }
  }

  final caseOwner = <String, String>{};
  for (final raw in rawUnions) {
    final union = unionByName[raw.name]!;
    final tags = <int>{};
    for (final unionCase in raw.cases) {
      final caseModel = modelByName[unionCase.typeName];
      if (caseModel == null) {
        throw _idlFail(unionCase.line,
            "union '${raw.name}' case '${unionCase.typeName}' is not a declared model.");
      }
      if (!tags.add(unionCase.tag)) {
        throw _idlFail(unionCase.line,
            "duplicate tag ${unionCase.tag} in union '${raw.name}'.");
      }
      final owner = caseOwner[unionCase.typeName];
      if (owner != null && owner != raw.name) {
        throw _idlFail(unionCase.line,
            "model '${unionCase.typeName}' is a case of both '$owner' and '${raw.name}'.");
      }
      caseOwner[unionCase.typeName] = raw.name;
      union.cases[unionCase.tag] = caseModel;
    }
  }

  return ScribeIdlDocument(models: models, enums: enums, unions: unions);
}
