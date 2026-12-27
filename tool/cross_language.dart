// Cross-language integration adapter (Dart port).
//
// Driven by tools/cross-language/run.py in the StreamScribe (.NET) repo.
//   dart run tool/cross_language.dart encode <corpus.json> <out.json>
//   dart run tool/cross_language.dart verify <corpus.json> <exchangeDir> <out.json>
//
// encode: for every corpus case, encode the row and report the hex bytes,
// plus decodeOk (decode corpus hex -> re-encode == corpus hex) and shortOk
// (decode shortHex -> re-encode starts with shortHex; null when no short form).
// verify: for every <exchangeDir>/<sourcePort>/<case>.bin, decode with this
// port and re-encode; ok = re-encoded bytes == the file bytes. This is the
// port-vs-port leg: bytes written by other ports must decode and re-encode
// identically here.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:streamscribe/streamscribe.dart';

const portName = 'dart';

late final Map<String, dynamic> corpus;
late final Map<String, dynamic> modelsSpec;
late final Map<String, dynamic> unionsSpec;
final builtModels = <String, ModelDef>{};
final builtUnions = <String, UnionDef>{};

Endian? endianOf(dynamic v) => v == 'big' ? Endian.big : null;

IntFormat? formatOf(dynamic v) => switch (v) {
      'varUInt32' => IntFormat.varUInt32,
      'varInt32' => IntFormat.varInt32,
      'sevenBit' => IntFormat.sevenBit,
      'int24' => IntFormat.int24,
      'uint24' => IntFormat.uint24,
      'uint48' => IntFormat.uint48,
      'int48' => IntFormat.int48,
      _ => null,
    };

LengthPrefixName? prefixOf(dynamic v) => switch (v) {
      'varUInt32' => LengthPrefixName.varUInt32,
      'u8' => LengthPrefixName.u8,
      'u16' => LengthPrefixName.u16,
      'u32' => LengthPrefixName.u32,
      'none' => LengthPrefixName.none,
      _ => null,
    };

ScribeTextEncoding? encodingOf(dynamic v) => switch (v) {
      'utf8' => ScribeTextEncoding.utf8,
      'ascii' => ScribeTextEncoding.ascii,
      'latin1' => ScribeTextEncoding.latin1,
      'utf16' => ScribeTextEncoding.utf16,
      _ => null,
    };

TypeOptions buildTypeOptions(Map<String, dynamic> spec) {
  final type = spec['type'] as String;
  TypeOptions result;
  if (type == 'model') {
    result = TypeOptions(
        type: type,
        endian: endianOf(spec['endian']),
        format: formatOf(spec['format']),
        model: buildModel(spec['model'] as String));
  } else if (type == 'union') {
    result = TypeOptions(
        type: type,
        endian: endianOf(spec['endian']),
        format: formatOf(spec['format']),
        union: buildUnion(spec['union'] as String));
  } else if (type == 'enum') {
    final raw = spec['enumType'] as Map<String, dynamic>;
    final values = <String, int>{
      for (final e in (raw['values'] as Map<String, dynamic>).entries)
        e.key: (e.value as num).toInt(),
    };
    result = TypeOptions(
        type: type,
        endian: endianOf(spec['endian']),
        format: formatOf(spec['format']),
        enumType: EnumDef(
            name: raw['name'] as String?,
            underlying: raw['underlying'] as String,
            values: values));
  } else if (type == 'array') {
    result = TypeOptions(
        type: type,
        endian: endianOf(spec['endian']),
        format: formatOf(spec['format']),
        lengthPrefix: prefixOf(spec['lengthPrefix']),
        fixedLength: (spec['fixedLength'] as num?)?.toInt(),
        element: buildTypeOptions(
            (spec['element'] as Map<String, dynamic>).cast<String, dynamic>()));
  } else {
    result = TypeOptions(
        type: type,
        endian: endianOf(spec['endian']),
        format: formatOf(spec['format']),
        lengthPrefix: prefixOf(spec['lengthPrefix']),
        textEncoding: encodingOf(spec['textEncoding']),
        fixedLength: (spec['fixedLength'] as num?)?.toInt(),
        converter: spec['converter'] == 'crc32' ? crc32Converter : null);
  }
  return result;
}

FieldDef buildField(Map<String, dynamic> spec) {
  final base = buildTypeOptions(spec);
  return FieldDef(
    name: spec['name'] as String,
    order: (spec['order'] as num).toInt(),
    type: base.type,
    endian: base.endian,
    format: base.format,
    lengthPrefix: base.lengthPrefix,
    textEncoding: base.textEncoding,
    fixedLength: base.fixedLength,
    model: base.model,
    union: base.union,
    enumType: base.enumType,
    element: base.element,
    converter: base.converter,
    bitOffset: (spec['bitOffset'] as num?)?.toInt(),
    bitWidth: (spec['bitWidth'] as num?)?.toInt(),
    countFrom: spec['countFrom'] as String?,
    when: spec['when'] as String?,
    optional: spec['optional'] == true,
    padAfter: (spec['padAfter'] as num?)?.toInt(),
  );
}

ModelDef buildModel(String name) {
  final existing = builtModels[name];
  if (existing != null) return existing;
  final spec = modelsSpec[name] as Map<String, dynamic>;
  final model = defineModel(ModelDef(
    name: spec['name'] as String,
    fields: [
      for (final f in spec['fields'] as List)
        buildField((f as Map<String, dynamic>).cast<String, dynamic>()),
    ],
  ));
  builtModels[name] = model;
  return model;
}

UnionDef buildUnion(String name) {
  final existing = builtUnions[name];
  if (existing != null) return existing;
  final spec = unionsSpec[name] as Map<String, dynamic>;
  final cases = <int, ModelDef>{
    for (final e in (spec['cases'] as Map<String, dynamic>).entries)
      int.parse(e.key): buildModel(e.value as String),
  };
  final union = UnionDef(name: spec['name'] as String, cases: cases);
  builtUnions[name] = union;
  return union;
}

// ---------------------------------------------------------------------------
// Row conversion (type-directed; corpus tags per CONFORMANCE.md)
// ---------------------------------------------------------------------------

Uint8List hexToBytes(String hex) {
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

String bytesToHex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

double floatSpecial(String s) => switch (s) {
      // Canonical quiet-NaN bit pattern (0x7FF8...); double.nan is
      // sign-bit set (0xFFF8...) and would not match the corpus bytes.
      'NaN' => (ByteData(8)..setUint64(0, 0x7FF8000000000000)).getFloat64(0),
      'Infinity' => double.infinity,
      '-Infinity' => double.negativeInfinity,
      '-0' => -0.0,
      _ => double.parse(s),
    };

Map<String, Map<String, dynamic>> fieldByName(String modelName) {
  final out = <String, Map<String, dynamic>>{};
  for (final f in (modelsSpec[modelName]!['fields'] as List)) {
    final m = f as Map<String, dynamic>;
    out[m['name'] as String] = m;
  }
  return out;
}

Map<String, Object?> convertModel(String modelName, dynamic v) {
  final obj = (v as Map<String, dynamic>).cast<String, dynamic>();
  final fields = fieldByName(modelName);
  return {
    for (final e in obj.entries)
      e.key: convertValue(fields[e.key]!, e.value),
  };
}

UnionValue convertUnion(String unionName, dynamic v) {
  final obj = (v as Map<String, dynamic>).cast<String, dynamic>();
  final tag = (obj['tag'] as num).toInt();
  final modelName =
      (unionsSpec[unionName]!['cases'] as Map<String, dynamic>)['$tag'] as String;
  return UnionValue(
      tag: tag, value: convertModel(modelName, obj['value']));
}

Object numericFor(String type, num n) => switch (type) {
      'float16' || 'float32' || 'float64' => n.toDouble(),
      'uint64' => BigInt.from(n.toInt()),
      _ => n.toInt(),
    };

Object? convertValue(Map<String, dynamic> spec, dynamic v) {
  final type = spec['type'] as String;
  if (v is Map && v.length == 1) {
    final tag = (v.keys.first as String);
    if (tag.startsWith(r'$')) {
      final val = v[tag];
      switch (tag) {
        case r'$i64':
          return type == 'uint64'
              ? BigInt.parse(val as String)
              : int.parse(val as String);
        case r'$bytes':
          return hexToBytes(val as String);
        case r'$guid':
          return ScribeGuid.parse(val as String);
        case r'$decimal':
          return ScribeDecimal.parse(val as String);
        case r'$datetime':
          return DateTime.parse(val as String);
        case r'$dto':
          final dto = (val as Map<String, dynamic>).cast<String, dynamic>();
          return ScribeDateTimeOffset(
              ticks: int.parse(dto['ticks'] as String),
              offsetMinutes: (dto['offsetMinutes'] as num).toInt());
        case r'$float':
          return floatSpecial(val as String);
        case r'$union':
          return convertUnion(spec['union'] as String, val);
      }
      throw FormatException('unknown corpus tag $tag');
    }
  }
  return switch (v) {
    bool b => b,
    String s => s,
    num n => numericFor(type, n),
    List list => [
        for (final item in list)
          convertValue(
              (spec['element'] as Map<String, dynamic>)
                  .cast<String, dynamic>(),
              item),
      ],
    Map<String, dynamic> m =>
      type == 'model' ? convertModel(spec['model'] as String, m) : convertUnion(spec['union'] as String, m),
    null => null,
    _ => throw FormatException('unsupported corpus value ${v.runtimeType} for type $type'),
  };
}

// ---------------------------------------------------------------------------
// Encode/decode a corpus case
// ---------------------------------------------------------------------------

dynamic rowForCase(Map<String, dynamic> cs) {
  final row = cs['row'];
  final union = cs['union'] as String?;
  if (union != null) {
    final m = (row as Map<String, dynamic>).cast<String, dynamic>();
    return convertUnion(union, m[r'$union']);
  }
  return convertModel(cs['model'] as String, row);
}

Uint8List encodeCase(Map<String, dynamic> cs, dynamic row) {
  final union = cs['union'] as String?;
  if (union != null) return serializeUnion(builtUnions[union]!, row as Object);
  return serialize(builtModels[cs['model']]!, row as Map<String, Object?>);
}

dynamic decodeCase(Map<String, dynamic> cs, Uint8List bytes) {
  final union = cs['union'] as String?;
  if (union != null) return deserializeUnion(builtUnions[union]!, bytes);
  return deserialize(builtModels[cs['model']]!, bytes);
}

// ---------------------------------------------------------------------------
// Modes
// ---------------------------------------------------------------------------

void runEncode(String outPath) {
  final results = <Map<String, Object?>>[];
  for (final cs in (corpus['cases'] as List).cast<Map<String, dynamic>>()) {
    final entry = <String, Object?>{
      'name': cs['name'],
      'hex': null,
      'decodeOk': false,
      'shortOk': null,
      'error': null,
    };
    try {
      entry['hex'] = bytesToHex(encodeCase(cs, rowForCase(cs)));
    } catch (e) {
      entry['error'] = 'encode: $e';
      results.add(entry);
      continue;
    }
    try {
      final decoded = decodeCase(cs, hexToBytes(cs['hex'] as String));
      entry['decodeOk'] =
          bytesToHex(encodeCase(cs, decoded)) == cs['hex'];
    } catch (_) {
      entry['decodeOk'] = false;
    }
    final shortHex = cs['shortHex'] as String?;
    if (shortHex != null) {
      var ok = false;
      try {
        final decoded = decodeCase(cs, hexToBytes(shortHex));
        // Short forms cannot re-encode to the full bytes (trailing
        // optionals decode to defaults), so the canonical check is:
        // re-encoded bytes start with the short bytes.
        ok = bytesToHex(encodeCase(cs, decoded)).startsWith(shortHex);
      } catch (_) {
        ok = false;
      }
      entry['shortOk'] = ok;
    }
    results.add(entry);
  }
  File(outPath).writeAsStringSync(
      '${jsonEncode({'port': portName, 'cases': results})}\n');
}

void runVerify(String exchangeDir, String outPath) {
  final cases = (corpus['cases'] as List).cast<Map<String, dynamic>>();
  final byName = {for (final c in cases) c['name'] as String: c};
  final results = <Map<String, Object?>>[];
  final sources = Directory(exchangeDir)
      .listSync()
      .whereType<Directory>()
      .map((d) => d.uri.pathSegments[d.uri.pathSegments.length - 2])
      .toList()
    ..sort();
  for (final source in sources) {
    final files = Directory('$exchangeDir/$source')
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.bin'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final file in files) {
      final base = file.uri.pathSegments.last;
      final caseName = base.substring(0, base.length - 4);
      final entry = <String, Object?>{
        'case': caseName,
        'source': source,
        'ok': false,
        'rehex': null,
        'error': null,
      };
      final cs = byName[caseName];
      if (cs == null) {
        entry['error'] = 'unknown case for this corpus';
        results.add(entry);
        continue;
      }
      try {
        final bytes = file.readAsBytesSync();
        final decoded = decodeCase(cs, Uint8List.fromList(bytes));
        entry['rehex'] = bytesToHex(encodeCase(cs, decoded));
        entry['ok'] = entry['rehex'] == bytesToHex(bytes);
      } catch (e) {
        entry['error'] = '$e';
      }
      results.add(entry);
    }
  }
  results.sort((a, b) =>
      '${a['source']}/${a['case']}'.compareTo('${b['source']}/${b['case']}'));
  File(outPath).writeAsStringSync(
      '${jsonEncode({'port': portName, 'results': results})}\n');
}

void main(List<String> args) {
  if (args.length < 3 || (args[0] != 'encode' && args[0] != 'verify')) {
    stderr.writeln(
        'usage: cross_language.dart encode <corpus.json> <out.json> | verify <corpus.json> <exchangeDir> <out.json>');
    exit(2);
  }
  corpus = jsonDecode(File(args[1]).readAsStringSync()) as Map<String, dynamic>;
  modelsSpec = (corpus['models'] as Map<String, dynamic>).cast<String, dynamic>();
  unionsSpec = (corpus['unions'] as Map<String, dynamic>).cast<String, dynamic>();
  for (final name in modelsSpec.keys) {
    buildModel(name);
  }
  for (final name in unionsSpec.keys) {
    buildUnion(name);
  }
  if (args[0] == 'encode') {
    runEncode(args[2]);
  } else {
    runVerify(args[2], args[3]);
  }
}
