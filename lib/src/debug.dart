// Debug tooling mirroring ScribeDebug in .NET: wire baselines
// (DumpBaseline / VerifyBaseline / BaselinesMatch) and Inspect, the
// annotated hex-dump that decodes bytes member by member with byte spans.

import 'dart:typed_data' hide Endian;

import 'converters.dart';
import 'decimal.dart';
import 'errors.dart';
import 'guid.dart';
import 'layout.dart';
import 'options.dart';
import 'primitives.dart';
import 'reader.dart';
import 'text.dart';
import 'times.dart';
import 'types.dart';
import 'when.dart';

const int _maxInspectLines = 20000;
const int _maxInspectHexBytes = 16;
const int _maxInspectPreviewChars = 48;

const Map<String, String> _clrShort = {
  'bool': 'Boolean',
  'byte': 'Byte',
  'sbyte': 'SByte',
  'int16': 'Int16',
  'uint16': 'UInt16',
  'char': 'Char',
  'int32': 'Int32',
  'uint32': 'UInt32',
  'int64': 'Int64',
  'uint64': 'UInt64',
  'float16': 'Half',
  'float32': 'Single',
  'float64': 'Double',
  'guid': 'Guid',
  'datetime': 'DateTime',
  'timespan': 'TimeSpan',
  'datetimeoffset': 'DateTimeOffset',
  'decimal': 'Decimal',
};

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

String _prefixName(LengthPrefixName prefix) {
  switch (prefix) {
    case LengthPrefixName.varUInt32:
      return 'VarUInt32';
    case LengthPrefixName.u8:
      return 'U8';
    case LengthPrefixName.u16:
      return 'U16';
    case LengthPrefixName.u32:
      return 'U32';
    case LengthPrefixName.none:
      return 'None';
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

String _shortName(String fullName) {
  final dot = fullName.lastIndexOf('.');
  return dot >= 0 ? fullName.substring(dot + 1) : fullName;
}

List<FieldDef> _sortedFields(ModelDef model) {
  final sorted = [...model.fields];
  sorted.sort((a, b) {
    if (a.order != b.order) return a.order - b.order;
    return (a.bitOffset ?? 0) - (b.bitOffset ?? 0);
  });
  return sorted;
}

PlanLike? _nestedPlanOf(TypeOptions t) {
  if (t.type == 'model') return t.model;
  if (t.type == 'union') return t.union;
  if (t.type == 'array') {
    return _nestedPlanOf(t.element ?? const TypeOptions(type: 'int32'));
  }
  return null;
}

// ---------------------------------------------------------------------------
// Wire baseline (ScribeDebug.DumpBaseline / VerifyBaseline / BaselinesMatch).
// ---------------------------------------------------------------------------

class _BaselineEntry {
  final Map<String, int> members = {};
  final List<({int tag, String caseName})> cases = [];
}

const String _baselineHeader1 =
    "# StreamScribe wire baseline v1. Lines: 'Type.Member: Order' and 'Type#tag: Case'.";
const String _baselineHeader2 =
    '# Regenerate with ScribeDebug.DumpBaseline() only for intentional protocol changes and review the diff.';

Map<String, _BaselineEntry> _parseBaseline(String text) {
  final result = <String, _BaselineEntry>{};
  final lines = text.split('\n');
  int? parseIntStrict(String s) =>
      RegExp(r'^[+-]?\d+$').hasMatch(s) ? int.tryParse(s) : null;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final colon = line.lastIndexOf(':');
    if (colon < 0) {
      throw ScribeFormatError("Malformed baseline line ${i + 1}: '$line'.");
    }
    final left = line.substring(0, colon).trim();
    final right = line.substring(colon + 1).trim();
    final hash = left.indexOf('#');
    if (hash >= 0) {
      final unionTypeName = left.substring(0, hash);
      final tag = parseIntStrict(left.substring(hash + 1).trim());
      if (tag == null || right.isEmpty) {
        throw ScribeFormatError("Malformed baseline line ${i + 1}: '$line'.");
      }
      final entry = result.putIfAbsent(unionTypeName, _BaselineEntry.new);
      entry.cases.add((tag: tag, caseName: right));
    } else {
      final dot = left.lastIndexOf('.');
      final order = parseIntStrict(right);
      if (dot < 0 || order == null) {
        throw ScribeFormatError("Malformed baseline line ${i + 1}: '$line'.");
      }
      final memberTypeName = left.substring(0, dot);
      final memberName = left.substring(dot + 1);
      final entry = result.putIfAbsent(memberTypeName, _BaselineEntry.new);
      entry.members[memberName] = order;
    }
  }
  return result;
}

List<PlanLike> _collectBaselinePlans(List<PlanLike> roots) {
  final ordered = <PlanLike>[];
  final seen = <String>{};
  final queue = <PlanLike>[];
  bool tryAdd(PlanLike plan) {
    final name = planName(plan);
    if (seen.contains(name)) return false;
    seen.add(name);
    ordered.add(plan);
    queue.add(plan);
    return true;
  }

  for (final root in roots) {
    tryAdd(root);
  }
  while (queue.isNotEmpty) {
    final current = queue.removeAt(0);
    if (current is UnionDef) {
      for (final caseModel in current.cases.values) {
        tryAdd(caseModel);
      }
      continue;
    }
    for (final field in (current as ModelDef).fields) {
      final nested = _nestedPlanOf(field);
      if (nested != null) tryAdd(nested);
    }
  }
  return ordered;
}

/// Dumps the wire baseline for protocol entry points: one sorted line
/// per member (`Type.Member: Order`) and per union case
/// (`Type#tag: Case`), with nested and case types followed
/// transitively. LF endings, no trailing newline.
String dumpBaseline(List<PlanLike> roots) {
  final ordered = _collectBaselinePlans(roots);
  ordered.sort((a, b) => planName(a).compareTo(planName(b)));
  final lines = <String>[_baselineHeader1, _baselineHeader2];
  for (final plan in ordered) {
    if (plan is UnionDef) {
      final cases = plan.cases.entries.toList()
        ..sort((a, b) => a.key - b.key);
      for (final entry in cases) {
        lines.add('${plan.name}#${entry.key}: ${entry.value.name}');
      }
      continue;
    }
    final members = _sortedFields(plan as ModelDef);
    members.sort((a, b) {
      if (a.order != b.order) return a.order - b.order;
      return a.name.compareTo(b.name);
    });
    for (final member in members) {
      lines.add('${planName(plan)}.${member.name}: ${member.order}');
    }
  }
  return lines.join('\n');
}

String _formatCases(Map<int, String> cases) {
  final tags = cases.keys.toList()..sort();
  return tags.map((tag) => '$tag:${cases[tag]}').join(',');
}

/// Verifies a checked-in baseline against the current models.
void verifyBaseline(String baselineText, List<PlanLike> roots) {
  final baseline = _parseBaseline(baselineText);
  final current = <String, PlanLike>{};
  for (final plan in _collectBaselinePlans(roots)) {
    current[planName(plan)] = plan;
  }

  final problems = <String>[];
  baseline.forEach((typeName, baseEntry) {
    final plan = current[typeName];
    if (plan == null) {
      problems.add(
          "Type '$typeName' is in the baseline but no longer reachable from the protocol roots.");
      return;
    }
    final fields =
        plan is UnionDef ? const <FieldDef>[] : (plan as ModelDef).fields;
    final byName = <String, FieldDef>{for (final f in fields) f.name: f};
    baseEntry.members.forEach((memberName, baseOrder) {
      final member = byName[memberName];
      if (member == null) {
        problems.add(
            "Member '$typeName.$memberName' was removed (baseline order $baseOrder).");
      } else if (member.order != baseOrder) {
        problems.add(
            "Member '$typeName.$memberName' moved from order $baseOrder to ${member.order}. Renumbering breaks the wire format.");
      }
    });
    for (final member in fields) {
      if (!baseEntry.members.containsKey(member.name) && !member.optional) {
        problems.add(
            "Member '$typeName.${member.name}' (order ${member.order}) is new and required. Only optional members may be added.");
      }
    }
    final baseCases = <int, String>{
      for (final c in baseEntry.cases) c.tag: c.caseName
    };
    final currentCases = <int, String>{};
    if (plan is UnionDef) {
      plan.cases.forEach((tag, caseModel) {
        currentCases[tag] = caseModel.name;
      });
    }
    var equal = baseCases.length == currentCases.length;
    if (equal) {
      for (final entry in baseCases.entries) {
        if (currentCases[entry.key] != entry.value) equal = false;
      }
    }
    if (!equal) {
      problems.add(
          "Union '$typeName' changed case set (baseline [${_formatCases(baseCases)}], now [${_formatCases(currentCases)}]). Case changes break the wire format.");
    }
  });
  if (problems.isNotEmpty) {
    throw ScribeFormatError(
        'Wire baseline drift detected:\n- ${problems.join('\n- ')}');
  }
}

/// Checks whether two saved baselines record the same member orders
/// and union case sets (ignores line order and comments).
bool baselinesMatch(String expected, String actual) {
  final left = _parseBaseline(expected);
  final right = _parseBaseline(actual);
  if (left.length != right.length) return false;
  for (final entry in left.entries) {
    final other = right[entry.key];
    if (other == null || entry.value.members.length != other.members.length) {
      return false;
    }
    for (final member in entry.value.members.entries) {
      if (other.members[member.key] != member.value) return false;
    }
    int byTagName(
        ({int tag, String caseName}) a, ({int tag, String caseName}) b) =>
        a.tag != b.tag ? a.tag - b.tag : a.caseName.compareTo(b.caseName);
    final aCases = [...entry.value.cases]..sort(byTagName);
    final bCases = [...other.cases]..sort(byTagName);
    if (aCases.length != bCases.length) return false;
    for (var i = 0; i < aCases.length; i++) {
      if (aCases[i].tag != bCases[i].tag ||
          aCases[i].caseName != bCases[i].caseName) {
        return false;
      }
    }
  }
  return true;
}

// ---------------------------------------------------------------------------
// Inspect: annotated hex-dump walk (ScribeDebug.Inspect).
// ---------------------------------------------------------------------------

/// Errors that propagate out of inspect (unknown union tag, depth cap).
class _FatalInspectError extends ScribeFormatError {
  _FatalInspectError(super.message);
}

String _endianName(Endian endian) => endian == Endian.little ? 'Little' : 'Big';

String _truncatePreview(String text) => text.length > _maxInspectPreviewChars
    ? '${text.substring(0, _maxInspectPreviewChars)}…'
    : text;

String _hexPreview(Uint8List bytes) {
  if (bytes.isEmpty) return '<empty>';
  final shown =
      bytes.sublist(0, bytes.length < 8 ? bytes.length : 8);
  final hex = shown.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return bytes.length > 8 ? '$hex…' : hex;
}

String _pad2(int n) => n.toString().padLeft(2, '0');

String _previewValue(Object? value, String? hint) {
  if (value == null) return 'null';
  if (value is Uint8List) return 'byte[${value.length}] ${_hexPreview(value)}';
  if (value is ScribeGuid) return _truncatePreview(value.toString());
  if (value is String) {
    if (hint == 'decimal' || hint == 'guid' || hint == 'char') {
      return _truncatePreview(value);
    }
    return '"${_truncatePreview(value.replaceAll('\\', '\\\\').replaceAll('"', '\\"'))}"';
  }
  if (value is bool) return value ? 'True' : 'False';
  if (value is BigInt) {
    return _truncatePreview(hint == 'timespan'
        ? formatTimeSpanTicks(value.toInt())
        : value.toString());
  }
  if (value is int) {
    return _truncatePreview(
        hint == 'timespan' ? formatTimeSpanTicks(value) : value.toString());
  }
  if (value is double) return _truncatePreview(value.toString());
  if (value is DateTime) {
    return _truncatePreview(formatDateTimeTicksText(
        ticksFromDateTime(value)));
  }
  if (value is ScribeDecimal) return _truncatePreview(value.toString());
  if (value is ScribeDateTimeOffset) {
    final local = formatDateTimeTicksText(
        value.ticks + value.offsetMinutes * 600000000);
    final sign = value.offsetMinutes < 0 ? '-' : '+';
    final abs = value.offsetMinutes.abs();
    return _truncatePreview('$local$sign${_pad2(abs ~/ 60)}:${_pad2(abs % 60)}');
  }
  return _truncatePreview(value.toString());
}

/// One structured row of an inspect walk: a decoded member (or a
/// marker) with its byte span in the inspected buffer.
class ScribeInspectEntry {
  /// Creates an inspect entry.
  const ScribeInspectEntry(
      {required this.offset,
      required this.endOffset,
      required this.path,
      required this.description,
      required this.preview,
      required this.isMarker});

  /// Byte offset where this entry starts, or -1 for markers.
  final int offset;

  /// End offset (exclusive), or -1 for markers.
  final int endOffset;

  /// Dotted member path (empty only for the too-many-entries cap marker).
  final String path;

  /// Encoding description; for markers, the note without angle brackets.
  final String description;

  /// Decoded-value preview, or null when the entry carries no value.
  final String? preview;

  /// Whether this entry is a marker.
  final bool isMarker;
}

class _InspectWalk {
  _InspectWalk(this.reader, this.data, this.options);
  final WireReader reader;
  final Uint8List data;
  final ResolvedOptions options;

  final StringBuffer _output = StringBuffer();
  final List<ScribeInspectEntry> entries = [];
  var _lines = 0;
  var capped = false;

  String get output => _output.toString();

  String _hexSpan(int start, int end) {
    final from = start < data.length ? start : data.length;
    final to = end < data.length ? end : data.length;
    if (to <= from) return '';
    final slice = data.sublist(from, to);
    final shown = slice.length < _maxInspectHexBytes
        ? slice.length
        : _maxInspectHexBytes;
    final hex = slice
        .sublist(0, shown)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    return slice.length > _maxInspectHexBytes ? '$hex…' : hex;
  }

  bool _capReached() {
    if (_lines >= _maxInspectLines) {
      capped = true;
      _output.write('<... truncated: too many entries>\n');
      entries.add(const ScribeInspectEntry(
          offset: -1,
          endOffset: -1,
          path: '',
          description: 'truncated: too many entries',
          preview: null,
          isMarker: true));
      return true;
    }
    return false;
  }

  /// Appends one inspected member line.
  void line(int start, int end, String path, String description,
      String? preview) {
    if (capped) return;
    if (_capReached()) return;
    _lines++;
    entries.add(ScribeInspectEntry(
        offset: start,
        endOffset: end,
        path: path,
        description: description,
        preview: preview,
        isMarker: false));
    var text =
        '${start.toRadixString(16).padLeft(4, '0')}..${end.toRadixString(16).padLeft(4, '0')}  $path : $description';
    if (preview != null) text += ' = $preview';
    final hex = _hexSpan(start, end);
    if (hex.isNotEmpty) text += '  | $hex';
    _output.write('$text\n');
  }

  /// Appends a marker line.
  void marker(String path, String note) {
    if (capped) return;
    if (_capReached()) return;
    _lines++;
    entries.add(ScribeInspectEntry(
        offset: -1,
        endOffset: -1,
        path: path,
        description: note,
        preview: null,
        isMarker: true));
    _output.write('----..----  $path : <$note>\n');
  }

  /// Walks a model/union plan at the current offset.
  void plan(PlanLike plan, String path, int depth) {
    if (depth > options.maxDepth) {
      throw _FatalInspectError(
          "Maximum deserialization depth ${options.maxDepth} exceeded at '$path'. The data is nested deeper than allowed.");
    }
    if (plan is UnionDef) {
      _union(plan, path, depth);
      return;
    }
    final model = plan as ModelDef;
    final fields = _sortedFields(model);
    final values = List<Object?>.filled(fields.length, null);
    for (var i = 0; i < fields.length; i++) {
      final field = fields[i];
      if (field.bitWidth != null) {
        final group = fields
            .where((f) => f.order == field.order && f.bitWidth != null)
            .toList();
        final endian = resolveEndian(group[0], model);
        final storage = _bitStorage(group);
        final start = reader.position;
        final packed = _readUnit(storage, endian);
        final end = reader.position;
        for (var k = 0; k < group.length; k++) {
          final gf = group[k];
          final value = _decodeBits(packed, gf);
          values[i + k] = value;
          line(start, end, '$path.${gf.name}',
              'bits ${gf.bitOffset ?? 0}+${gf.bitWidth} of $storage (${_endianName(endian)})',
              _previewValue(value, underlyingOf(gf)));
        }
        i += group.length - 1;
        continue;
      }
      if (field.optional && reader.remaining == 0) {
        marker('$path.${field.name}', 'absent: end of input');
        break;
      }
      if (field.when != null) {
        final condition = getWhen(field, model);
        final owner = <String, Object?>{
          for (var idx = 0; idx < fields.length; idx++)
            fields[idx].name: values[idx]
        };
        if (!evaluateWhen(condition, owner)) {
          final canonical = canonicalWhen(field, model);
          final note = condition.op == 'truthy'
              ? "absent: When '$canonical' was not true"
              : "absent: condition '$canonical' was not satisfied";
          marker('$path.${field.name}', note);
          continue;
        }
      }
      values[i] = _member(field, model, path, values, fields, depth);
      if ((field.padAfter ?? 0) > 0) {
        final padStart = reader.position;
        reader.skip(field.padAfter!);
        line(padStart, reader.position, '$path.${field.name}',
            'pad ${field.padAfter}', null);
      }
    }
  }

  void _union(UnionDef union, String path, int depth) {
    final start = reader.position;
    final tag = reader.readVarUInt32();
    final end = reader.position;
    final caseModel = union.cases[tag];
    if (caseModel == null) {
      throw _FatalInspectError(
          "Unknown union tag $tag for '${union.name}'. The peer speaks a newer protocol version; update this end.");
    }
    line(start, end, path, 'union tag', '$tag (${caseModel.name})');
    plan(caseModel, path, depth + 1);
  }

  BigInt _readUnit(int storage, Endian endian) {
    switch (storage) {
      case 8:
        return BigInt.from(reader.readUInt8());
      case 16:
        return BigInt.from(reader.readUInt16(endian));
      case 32:
        return BigInt.from(reader.readUInt32(endian));
      default:
        return reader.readUInt64(endian);
    }
  }

  int _countFromValue(FieldDef field, List<FieldDef> fields,
      List<Object?> values) {
    var idx = -1;
    for (var i = 0; i < fields.length; i++) {
      if (fields[i].name == field.countFrom) idx = i;
    }
    final raw = idx >= 0 ? values[idx] : null;
    final count = raw is int
        ? raw
        : raw is BigInt
            ? raw.toInt()
            : raw is num
                ? raw.toInt()
                : 0;
    return reader.checkLength(count);
  }

  String _framing(FieldDef field, ModelDef model) {
    if ((field.fixedLength ?? 0) > 0) return 'fixed ${field.fixedLength}';
    if (field.countFrom != null) return 'count from ${field.countFrom}';
    return 'prefix ${_prefixName(resolvePrefix(field, model))}';
  }

  bool _isScalarType(String type) => !const {
        'string',
        'bytes',
        'enum',
        'model',
        'union',
        'array',
        'custom'
      }.contains(type);

  Object? _member(FieldDef field, ModelDef model, String path,
      List<Object?> values, List<FieldDef> fields, int depth) {
    final at = '$path.${field.name}';
    final endian = resolveEndian(field, model);
    final String? hint =
        field.type == 'enum' || _isScalarType(field.type)
            ? underlyingOf(field)
            : null;

    if (field.converterName != null && field.converter == null) {
      final start = reader.position;
      final converter =
          resolveNamedConverter(field.converterName!, field.type, field.name);
      final value = converter.read(
          reader, ConverterContext(endian: endian, options: options));
      line(start, reader.position, at,
          "inline converter '${field.converterName}'", _previewValue(value, hint));
      return value;
    }
    if (field.converter != null) {
      final start = reader.position;
      final value = field.converter!.read(
          reader, ConverterContext(endian: endian, options: options));
      line(start, reader.position, at,
          'converter ${field.converter!.name ?? 'custom'}',
          _previewValue(value, hint));
      return value;
    }

    switch (field.type) {
      case 'string':
        final start = reader.position;
        final text = _readStringLike(field, model, fields, values, endian);
        line(
            start,
            reader.position,
            at,
            'string (${_encodingName(field.textEncoding ?? ScribeTextEncoding.utf8)}, ${_framing(field, model)})',
            _previewValue(text, null));
        return text;
      case 'bytes':
        final start = reader.position;
        final bytes = _readBytesLike(field, model, fields, values, endian);
        line(start, reader.position, at, 'bytes (${_framing(field, model)})',
            _previewValue(bytes, null));
        return bytes;
      case 'array':
        if (depth + 1 > options.maxDepth) {
          throw _FatalInspectError(
              "Maximum deserialization depth ${options.maxDepth} exceeded at '$at'. The data is nested deeper than allowed.");
        }
        final countStart = reader.position;
        final int count;
        if ((field.fixedLength ?? 0) > 0) {
          count = reader.checkLength(field.fixedLength!);
        } else if (field.countFrom != null) {
          count = _countFromValue(field, fields, values);
        } else {
          count = reader.readLengthPrefix(resolvePrefix(field, model), endian);
        }
        final kindName = field.collection == 'list' ? 'list' : 'array';
        line(countStart, reader.position, at,
            '$kindName of ${_describeElement(field, model)} [$count]', null);
        for (var n = 0; n < count; n++) {
          _element(field, model, '$at[$n]', depth + 1);
        }
        return null;
      case 'model':
        line(reader.position, reader.position, at,
            'nested ${field.model!.name}', null);
        plan(field.model!, at, depth + 1);
        return null;
      case 'union':
        line(reader.position, reader.position, at,
            'nested ${field.union!.name}', null);
        plan(field.union!, at, depth + 1);
        return null;
      default:
        final start = reader.position;
        final value = readPrimitive(reader, field, endian);
        line(start, reader.position, at, _describePrimitive(field, model),
            _previewValue(value, hint));
        return value;
    }
  }

  String _readStringLike(FieldDef field, ModelDef model,
      List<FieldDef> fields, List<Object?> values, Endian endian) {
    final encoding = field.textEncoding ?? ScribeTextEncoding.utf8;
    if ((field.fixedLength ?? 0) > 0) {
      reader.checkLength(field.fixedLength!);
      return decodeFixedText(
          reader.readFixedBytes(field.fixedLength!), encoding, endian);
    }
    final count = field.countFrom != null
        ? _countFromValue(field, fields, values)
        : reader.readLengthPrefix(resolvePrefix(field, model), endian);
    return decodeText(reader.readBytesExact(count), encoding, endian);
  }

  Uint8List _readBytesLike(FieldDef field, ModelDef model,
      List<FieldDef> fields, List<Object?> values, Endian endian) {
    if ((field.fixedLength ?? 0) > 0) {
      reader.checkLength(field.fixedLength!);
      return reader.readFixedBytes(field.fixedLength!);
    }
    final count = field.countFrom != null
        ? _countFromValue(field, fields, values)
        : reader.readLengthPrefix(resolvePrefix(field, model), endian);
    return reader.readBytesExact(count);
  }

  void _element(FieldDef field, ModelDef model, String path, int depth) {
    final el = field.element!;
    final endian = resolveEndian(field, model);
    if (el.type == 'model') {
      line(reader.position, reader.position, path,
          'nested ${el.model!.name}', null);
      plan(el.model!, path, depth);
      return;
    }
    if (el.type == 'union') {
      line(reader.position, reader.position, path,
          'nested ${el.union!.name}', null);
      plan(el.union!, path, depth);
      return;
    }
    if (el.type == 'string') {
      final start = reader.position;
      final count = reader.readLengthPrefix(resolvePrefix(field, model), endian);
      final text = decodeText(reader.readBytesExact(count),
          el.textEncoding ?? ScribeTextEncoding.utf8, endian);
      line(start, reader.position, path, 'string element',
          _previewValue(text, null));
      return;
    }
    final start = reader.position;
    final value = readPrimitive(reader, el, endian);
    final format = field.format != null &&
            field.format != IntFormat.defaultFormat
        ? ', ${_formatName(field.format!)}'
        : '';
    final description =
        '${_describeElement(field, model)} (${_endianName(endian)}$format)';
    line(
        start,
        reader.position,
        path,
        description,
        _previewValue(
            value,
            _isScalarType(el.type) || el.type == 'enum'
                ? underlyingOf(el)
                : null));
  }
}

int _bitStorage(List<FieldDef> group) {
  var highest = 0;
  for (final f in group) {
    final end = (f.bitOffset ?? 0) + (f.bitWidth ?? 0);
    if (end > highest) highest = end;
  }
  return highest <= 8 ? 8 : highest <= 16 ? 16 : highest <= 32 ? 32 : 64;
}

Object? _decodeBits(BigInt unit, FieldDef field) {
  final width = field.bitWidth ?? 0;
  final offset = field.bitOffset ?? 0;
  var raw = (unit >> offset) & ((BigInt.one << width) - BigInt.one);
  final scalar = underlyingOf(field);
  if (field.type == 'bool') return raw != BigInt.zero;
  if (isSignedScalar(scalar) &&
      width >= 1 &&
      raw >= (BigInt.one << (width - 1))) {
    raw -= BigInt.one << width;
  }
  return scalar == 'uint64' ? raw : raw.toInt();
}

String _enumShortName(TypeOptions field) => field.enumType?.name != null
    ? _shortName(field.enumType!.name!)
    : (_clrShort[field.enumType?.underlying ?? 'int32'] ?? 'Int32');

String _describePrimitive(FieldDef field, ModelDef model) {
  final codec = field.type == 'enum'
      ? 'enum ${_enumShortName(field)} as ${_clrShort[field.enumType?.underlying ?? 'int32']}'
      : (_clrShort[underlyingOf(field)] ?? underlyingOf(field));
  final format =
      field.format != null && field.format != IntFormat.defaultFormat
          ? ', ${_formatName(field.format!)}'
          : '';
  return '$codec (${_endianName(resolveEndian(field, model))}$format)';
}

String _describeElement(FieldDef field, ModelDef model) {
  final el = field.element!;
  if (el.type == 'model') return el.model!.name;
  if (el.type == 'union') return el.union!.name;
  if (el.type == 'string') return 'string';
  if (el.type == 'enum') {
    return 'enum ${_enumShortName(el)} as ${_clrShort[el.enumType?.underlying ?? 'int32']}';
  }
  return _clrShort[underlyingOf(el)] ?? underlyingOf(el);
}

({String text, List<ScribeInspectEntry> entries}) _inspectCore(
    PlanLike model, Uint8List bytes, ScribeOptions? options) {
  final opts = resolveOptions(options);
  final reader = WireReader(bytes, opts.maxArrayLength);
  final walk = _InspectWalk(reader, bytes, opts);
  final label = planName(model);
  var incomplete = false;
  try {
    walk.plan(model, label, 0);
  } catch (err) {
    if (err is _FatalInspectError) rethrow;
    if (err is ScribeTruncatedInputError) {
      walk.marker(label, 'truncated: ${err.message}');
      incomplete = true;
    } else if (err is ScribeFormatError &&
        !err.message.contains('exceeds the maximum')) {
      walk.marker(label, 'malformed: ${err.message}');
      incomplete = true;
    } else {
      rethrow;
    }
  }
  if (!incomplete && !walk.capped && reader.remaining > 0) {
    walk.line(reader.position, bytes.length, '$label.<end>',
        'trailing ${reader.remaining} byte(s) ignored', null);
  }
  return (
    text: walk.output.replaceAll(RegExp(r'[\n\r]+$'), ''),
    entries: walk.entries
  );
}

/// Decodes [bytes] as [model] and describes every member's byte span,
/// encoding and decoded value (annotated hex-dump, LF endings, no
/// trailing newline).
String inspect(PlanLike model, Uint8List bytes, [ScribeOptions? options]) {
  return _inspectCore(model, bytes, options).text;
}

/// Decodes [bytes] as [model] and returns the structured equivalent
/// of [inspect]: one [ScribeInspectEntry] per member, in stream order.
List<ScribeInspectEntry> inspectEntries(PlanLike model, Uint8List bytes,
    [ScribeOptions? options]) {
  return _inspectCore(model, bytes, options).entries;
}
