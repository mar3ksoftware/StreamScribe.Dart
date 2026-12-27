// Wire-layout introspection (mirrors ScribeDebug.DumpLayout /
// LayoutHash and ScribeProtocol in .NET): a human-readable layout
// dump and a stable FNV-1a fingerprint of everything that affects
// the bytes on the wire. Hash parity with .NET holds when
// model/enum names are the .NET full type names and scalar members
// use the CLR type names below (see README).

import 'dart:convert';

import 'errors.dart';
import 'types.dart';
import 'when.dart';

/// A model or union definition (the layout/introspection plan shape).
typedef PlanLike = Object;

/// Thrown by [ensureCompatible] when a remote fingerprint differs.
class ScribeHandshakeError extends ScribeFormatError {
  /// Creates a handshake error.
  ScribeHandshakeError(String modelName, this.localFingerprint,
      this.remoteFingerprint)
      : super(
          "Protocol mismatch for '$modelName': local $localFingerprint, remote $remoteFingerprint. "
          'One peer runs a different model version; update both ends to the same protocol.',
        );

  /// Local fingerprint.
  final String localFingerprint;

  /// Remote fingerprint.
  final String remoteFingerprint;
}

const Map<String, String> _clrScalar = {
  'bool': 'System.Boolean',
  'byte': 'System.Byte',
  'sbyte': 'System.SByte',
  'int16': 'System.Int16',
  'uint16': 'System.UInt16',
  'char': 'System.Char',
  'int32': 'System.Int32',
  'uint32': 'System.UInt32',
  'int64': 'System.Int64',
  'uint64': 'System.UInt64',
  'float16': 'System.Half',
  'float32': 'System.Single',
  'float64': 'System.Double',
  'guid': 'System.Guid',
  'datetime': 'System.DateTime',
  'timespan': 'System.TimeSpan',
  'datetimeoffset': 'System.DateTimeOffset',
  'decimal': 'System.Decimal',
};

const String _objectName = 'System.Object';

// ScribeMemberKind ordinals.
const int _kindPrimitive = 0;
const int _kindString = 1;
const int _kindBytes = 2;
const int _kindArray = 3;
const int _kindList = 4;
const int _kindNested = 5;

int _formatInt(IntFormat format) {
  switch (format) {
    case IntFormat.defaultFormat:
      return 0;
    case IntFormat.uint24:
      return 1;
    case IntFormat.int24:
      return 2;
    case IntFormat.uint48:
      return 3;
    case IntFormat.int48:
      return 4;
    case IntFormat.varUInt32:
      return 5;
    case IntFormat.varInt32:
      return 6;
    case IntFormat.sevenBit:
      return 7;
  }
}

String _formatName(IntFormat format) {
  switch (format) {
    case IntFormat.defaultFormat:
      return 'Default';
    case IntFormat.uint24:
      return 'UInt24';
    case IntFormat.int24:
      return 'Int24';
    case IntFormat.uint48:
      return 'UInt48';
    case IntFormat.int48:
      return 'Int48';
    case IntFormat.varUInt32:
      return 'VarUInt32';
    case IntFormat.varInt32:
      return 'VarInt32';
    case IntFormat.sevenBit:
      return 'SevenBit';
  }
}

int _prefixInt(LengthPrefixName prefix) {
  switch (prefix) {
    case LengthPrefixName.none:
      return 1;
    case LengthPrefixName.u8:
      return 2;
    case LengthPrefixName.u16:
      return 3;
    case LengthPrefixName.u32:
      return 4;
    case LengthPrefixName.varUInt32:
      return 5;
  }
}

String _prefixName(int prefixInt) {
  switch (prefixInt) {
    case 1:
      return 'None';
    case 2:
      return 'U8';
    case 3:
      return 'U16';
    case 4:
      return 'U32';
    default:
      return 'VarUInt32';
  }
}

int _encodingInt(ScribeTextEncoding encoding) {
  switch (encoding) {
    case ScribeTextEncoding.utf8:
      return 0;
    case ScribeTextEncoding.ascii:
      return 1;
    case ScribeTextEncoding.latin1:
      return 2;
    case ScribeTextEncoding.utf16:
      return 3;
  }
}

String _encodingName(ScribeTextEncoding encoding) {
  switch (encoding) {
    case ScribeTextEncoding.utf8:
      return 'Utf8';
    case ScribeTextEncoding.ascii:
      return 'Ascii';
    case ScribeTextEncoding.latin1:
      return 'Latin1';
    case ScribeTextEncoding.utf16:
      return 'Utf16';
  }
}

/// The model name of a plan (model or union).
String planName(PlanLike plan) =>
    plan is UnionDef ? plan.name : (plan as ModelDef).name;

List<FieldDef> _sortedFields(ModelDef model) {
  final sorted = [...model.fields];
  sorted.sort((a, b) {
    if (a.order != b.order) return a.order - b.order;
    return (a.bitOffset ?? 0) - (b.bitOffset ?? 0);
  });
  return sorted;
}

String _enumStableName(TypeOptions t) {
  final name = t.enumType?.name;
  if (name != null) return name;
  return _clrScalar[t.enumType?.underlying ?? 'int32'] ?? _objectName;
}

/// Stable .NET-style type name of a field's element/member type.
String stableTypeName(TypeOptions t) {
  switch (t.type) {
    case 'string':
      return 'System.String';
    case 'bytes':
      return 'System.Byte[]';
    case 'array':
      return '${stableTypeName(t.element ?? const TypeOptions(type: 'int32'))}[]';
    case 'model':
      return t.model?.name ?? _objectName;
    case 'union':
      return t.union?.name ?? _objectName;
    case 'enum':
      return _enumStableName(t);
    case 'custom':
      return _objectName;
    default:
      return _clrScalar[t.type] ?? _objectName;
  }
}

/// Canonical When text (ScribeTypePlan stores the resolved form).
String canonicalWhen(FieldDef field, ModelDef model) {
  final condition = getWhen(field, model);
  FieldDef? source;
  for (final f in model.fields) {
    if (f.name == condition.source) source = f;
  }
  if (source?.type == 'bool') {
    if (condition.op == 'truthy') return condition.source;
    return "${condition.source} ${condition.op == 'eq' ? '==' : '!='} ${condition.literal == true ? 'true' : 'false'}";
  }
  if (condition.op == 'truthy') return '${condition.source} != 0';
  final literal = condition.literal;
  return "${condition.source} ${condition.op == 'eq' ? '==' : '!='} $literal";
}

class _ResolvedMember {
  const _ResolvedMember({
    required this.field,
    required this.kind,
    required this.memberType,
    required this.codecType,
    required this.isEnum,
    required this.endian,
    required this.format,
    required this.prefixInt,
    required this.fixedLength,
    required this.bitOffset,
    required this.bitWidth,
    required this.isBitField,
    required this.countFrom,
    required this.when,
    required this.optional,
    required this.padAfter,
    required this.textEncoding,
    required this.converterSegment,
    required this.inlineConverter,
  });
  final FieldDef field;
  final int kind;
  final String memberType;
  final String codecType;
  final bool isEnum;
  final Endian endian;
  final IntFormat format;
  final int prefixInt;
  final int fixedLength;
  final int bitOffset;
  final int bitWidth;
  final bool isBitField;
  final String? countFrom;
  final String? when;
  final bool optional;
  final int padAfter;
  final ScribeTextEncoding textEncoding;
  final String converterSegment;
  final String? inlineConverter;
}

_ResolvedMember _resolveMember(FieldDef field, ModelDef model) {
  final memberType = stableTypeName(field);
  final isBitField = field.bitWidth != null;
  final isEnum = field.type == 'enum';
  int kind;
  String codecType;
  if (isBitField) {
    kind = _kindPrimitive;
    codecType = isEnum
        ? (_clrScalar[field.enumType?.underlying ?? 'int32'] ?? _objectName)
        : memberType;
  } else if (field.converter != null || field.converterName != null) {
    kind = _kindPrimitive;
    codecType = memberType;
  } else {
    switch (field.type) {
      case 'string':
        kind = _kindString;
        codecType = _objectName;
        break;
      case 'bytes':
        kind = _kindBytes;
        codecType = _objectName;
        break;
      case 'array':
        kind = field.collection == 'list' ? _kindList : _kindArray;
        codecType = _objectName;
        break;
      case 'model':
      case 'union':
        kind = _kindNested;
        codecType = _objectName;
        break;
      case 'enum':
        kind = _kindPrimitive;
        codecType = _clrScalar[field.enumType?.underlying ?? 'int32'] ?? _objectName;
        break;
      case 'custom':
        kind = _kindPrimitive;
        codecType = _objectName;
        break;
      default:
        kind = _kindPrimitive;
        codecType = memberType;
        break;
    }
  }

  final fixedLength = field.fixedLength ?? 0;
  int prefixInt;
  if (kind == _kindString || kind == _kindBytes) {
    prefixInt =
        fixedLength > 0 ? 1 : _prefixInt(resolvePrefix(field, model));
  } else if (kind == _kindArray || kind == _kindList) {
    prefixInt = _prefixInt(resolvePrefix(field, model));
  } else {
    prefixInt = 5; // ScribeMemberPlan.Prefix field default (VarUInt32).
  }

  return _ResolvedMember(
    field: field,
    kind: kind,
    memberType: memberType,
    codecType: codecType,
    isEnum: isEnum,
    endian: resolveEndian(field, model),
    format: field.format ?? IntFormat.defaultFormat,
    prefixInt: prefixInt,
    fixedLength: fixedLength,
    bitOffset: field.bitOffset ?? 0,
    bitWidth: field.bitWidth ?? 0,
    isBitField: isBitField,
    countFrom: field.countFrom,
    when: field.when != null ? canonicalWhen(field, model) : null,
    optional: field.optional,
    padAfter: field.padAfter ?? 0,
    textEncoding: field.textEncoding ?? ScribeTextEncoding.utf8,
    converterSegment: field.converterName != null
        ? 'named:${field.converterName}'
        : field.converter != null
            ? (field.converter!.name ?? 'custom')
            : '-',
    inlineConverter: field.converterName,
  );
}

String _fnv1a64(String text) {
  var hash = BigInt.parse('14695981039346656037');
  final prime = BigInt.from(1099511628211);
  final mask = (BigInt.one << 64) - BigInt.one;
  for (final byte in utf8.encode(text)) {
    hash ^= BigInt.from(byte);
    hash = (hash * prime) & mask;
  }
  return hash.toRadixString(16).padLeft(16, '0');
}

/// Stable 64-bit layout hash (16 lowercase hex chars) covering
/// everything that affects wire bytes. Member names are excluded
/// except CountFrom/When targets. For .NET-interoperable
/// fingerprints, name models/enums with their .NET full type names.
String layoutHash(PlanLike model) {
  final name = planName(model);
  var out = '$name;';
  if (model is UnionDef) {
    out += 'union|';
    final cases = model.cases.entries.toList()
      ..sort((a, b) => a.key - b.key);
    for (final entry in cases) {
      out += '${entry.key}:${entry.value.name};';
    }
    return _fnv1a64(out);
  }
  final modelDef = model as ModelDef;
  for (final field in _sortedFields(modelDef)) {
    final m = _resolveMember(field, modelDef);
    out +=
        [
          field.order,
          m.kind,
          m.memberType,
          m.codecType,
          m.isEnum ? 1 : 0,
          m.endian == Endian.little ? 0 : 1,
          _formatInt(m.format),
          m.prefixInt,
          m.fixedLength,
          m.bitOffset,
          m.bitWidth,
          m.countFrom ?? '-',
          m.when ?? '-',
          m.optional ? 1 : 0,
          m.padAfter,
          _encodingInt(m.textEncoding),
          m.converterSegment,
        ].join('|') +
            ';';
  }
  return _fnv1a64(out);
}

/// Alias matching the .NET ScribeProtocol.Fingerprint name.
String fingerprint(PlanLike model) => layoutHash(model);

/// Throws [ScribeHandshakeError] when the remote fingerprint differs
/// from the local model's.
void ensureCompatible(PlanLike model, String remoteFingerprint) {
  final local = layoutHash(model);
  if (local != remoteFingerprint) {
    throw ScribeHandshakeError(planName(model), local, remoteFingerprint);
  }
}

int _bitStorageBits(List<_ResolvedMember> members, int order) {
  var highest = 0;
  for (final m in members) {
    if (m.isBitField && m.field.order == order) {
      final end = m.bitOffset + m.bitWidth;
      if (end > highest) highest = end;
    }
  }
  return highest <= 8 ? 8 : highest <= 16 ? 16 : highest <= 32 ? 32 : 64;
}

/// Human-readable resolved wire layout, mirroring
/// ScribeDebug.DumpLayout.
String dumpLayout(PlanLike model) {
  final lines = <String>[];
  if (model is UnionDef) {
    lines.add('${model.name} (0 members)');
    final cases = model.cases.entries.toList()
      ..sort((a, b) => a.key - b.key);
    for (final entry in cases) {
      lines.add('  [tag ${entry.key}] ${entry.value.name}');
    }
    return '${lines.join('\n')}\n';
  }
  final modelDef = model as ModelDef;
  final members = _sortedFields(modelDef)
      .map((f) => _resolveMember(f, modelDef))
      .toList();
  lines.add('${modelDef.name} (${members.length} members)');
  for (final m in members) {
    final endianName = m.endian == Endian.little ? 'Little' : 'Big';
    var details = m.memberType;
    if (m.isBitField) {
      details +=
          ', bits ${m.bitOffset}+${m.bitWidth} of ${_bitStorageBits(members, m.field.order)} ($endianName)';
    } else if (m.kind == _kindNested) {
      details += ', nested ($endianName default)';
    } else {
      details += ', $endianName';
    }
    if (m.format != IntFormat.defaultFormat) {
      details += ', ${_formatName(m.format)}';
    }
    if (m.kind == _kindString ||
        m.kind == _kindBytes ||
        m.kind == _kindArray ||
        m.kind == _kindList) {
      details += m.fixedLength > 0
          ? ', fixed ${m.fixedLength}'
          : ', prefix ${_prefixName(m.prefixInt)}';
    }
    if (m.countFrom != null) details += ', count from ${m.countFrom}';
    if (m.when != null) details += ', when ${m.when}';
    if (m.inlineConverter != null) {
      details += ", inline converter '${m.inlineConverter}'";
    } else if (m.field.converter != null) {
      details += ', converter ${m.converterSegment}';
    }
    if (m.textEncoding != ScribeTextEncoding.utf8) {
      details += ', ${_encodingName(m.textEncoding)}';
    }
    if (m.optional) details += ', optional';
    if (m.padAfter > 0) details += ', pad ${m.padAfter}';
    lines.add('  [${m.field.order}] ${m.field.name} : $details');
  }
  return '${lines.join('\n')}\n';
}
