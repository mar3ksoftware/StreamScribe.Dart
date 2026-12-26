// LZ4 block codec for the ScribeLz4Converter wire form (WIRE-SPEC
// section 11): VarUInt32 original length + VarUInt32 compressed length
// + raw LZ4 block. An empty payload is two zero prefixes and no block
// bytes.
//
// The decoder implements the full LZ4 block format with bounds checks
// on every run, offset and output position, mirroring the .NET decoder.
// The encoder is a hash-table match finder producing standard LZ4
// blocks (any StreamScribe decoder reads them; output is not required
// to be byte-identical to the .NET encoder's, only decodable).

import 'dart:typed_data' hide Endian;

import 'errors.dart';
import 'reader.dart';
import 'types.dart';
import 'writer.dart';

/// Decodes one raw LZ4 block. Throws [ScribeFormatError] on any bounds
/// violation.
Uint8List decodeLz4Block(Uint8List source, int expectedLength,
    [int maxOutputLength = 1000000]) {
  if (expectedLength < 0 || expectedLength > maxOutputLength) {
    throw ScribeFormatError(
        'LZ4 original length $expectedLength exceeds the maximum of $maxOutputLength.');
  }
  final out = Uint8List(expectedLength);
  var sp = 0;
  var op = 0;

  int readLengthExtension() {
    var sum = 0;
    for (;;) {
      if (sp >= source.length) {
        throw const ScribeFormatError('LZ4 block ends inside a length extension.');
      }
      final b = source[sp++];
      sum += b;
      if (b != 0xff) return sum;
    }
  }

  while (sp < source.length) {
    final token = source[sp++];
    var literalLength = token >> 4;
    if (literalLength == 0x0f) literalLength += readLengthExtension();
    if (literalLength > 0) {
      if (sp + literalLength > source.length) {
        throw const ScribeFormatError('LZ4 literal run overruns the block.');
      }
      if (op + literalLength > out.length) {
        throw const ScribeFormatError('LZ4 literal run overruns the output.');
      }
      out.setRange(op, op + literalLength, source, sp);
      sp += literalLength;
      op += literalLength;
    }
    if (sp >= source.length) break; // last sequence is literals-only

    if (sp + 2 > source.length) {
      throw const ScribeFormatError('LZ4 block ends inside a match offset.');
    }
    final offset = source[sp] | (source[sp + 1] << 8);
    sp += 2;
    if (offset == 0 || offset > op) {
      throw ScribeFormatError(
          'LZ4 match offset $offset is invalid at output position $op.');
    }
    var matchLength = token & 0x0f;
    if (matchLength == 0x0f) matchLength += readLengthExtension();
    matchLength += 4;
    if (op + matchLength > out.length) {
      throw const ScribeFormatError('LZ4 match overruns the output.');
    }
    var from = op - offset;
    for (var i = 0; i < matchLength; i++) {
      out[op++] = out[from++];
    }
  }

  if (op != out.length) {
    throw ScribeFormatError(
        'LZ4 decoded $op byte(s), expected $expectedLength.');
  }
  return out;
}

/// Encodes bytes as an LZ4 block with real match compression
/// (hash-table match finder, spec-conformant end conditions: matches
/// never extend into the last 5 bytes and never start in the last
/// 12 bytes).
Uint8List encodeLz4Block(Uint8List source) {
  final out = <int>[];
  void emitLastLiterals(int from) {
    final literalLength = source.length - from;
    if (literalLength == 0) return;
    if (literalLength < 0x0f) {
      out.add(literalLength << 4);
    } else {
      out.add(0xf0);
      var rest = literalLength - 0x0f;
      while (rest >= 0xff) {
        out.add(0xff);
        rest -= 0xff;
      }
      out.add(rest);
    }
    for (var i = from; i < source.length; i++) {
      out.add(source[i]);
    }
  }

  final len = source.length;
  if (len < 13) {
    emitLastLiterals(0);
    return Uint8List.fromList(out);
  }

  const hashLog = 12;
  final table = Int32List(1 << hashLog);
  for (var i = 0; i < table.length; i++) {
    table[i] = -1;
  }
  int read32(int at) =>
      source[at] |
      (source[at + 1] << 8) |
      (source[at + 2] << 16) |
      (source[at + 3] << 24);
  int hash32(int v) => ((v * 2654435761) & 0xffffffff) >> (32 - hashLog);

  final matchLimit = len - 5; // matches may not extend into the last 5 bytes
  final searchLimit = len - 12; // matches may not start in the last 12 bytes
  var anchor = 0;
  var ip = 0;
  while (ip < searchLimit) {
    final seq = read32(ip);
    final slot = hash32(seq);
    final ref = table[slot];
    table[slot] = ip;
    if (ref < 0 || ip - ref >= 65536 || read32(ref) != seq) {
      ip++;
      continue;
    }
    // Extend the match (byte-wise; overlaps are handled naturally).
    var matchLength = 4;
    while (ip + matchLength < matchLimit &&
        source[ref + matchLength] == source[ip + matchLength]) {
      matchLength++;
    }
    final literalLength = ip - anchor;
    final matchCode = matchLength - 4;
    out.add(((literalLength < 0x0f ? literalLength : 0x0f) << 4) |
        (matchCode < 0x0f ? matchCode : 0x0f));
    if (literalLength >= 0x0f) {
      var rest = literalLength - 0x0f;
      while (rest >= 0xff) {
        out.add(0xff);
        rest -= 0xff;
      }
      out.add(rest);
    }
    for (var i = anchor; i < ip; i++) {
      out.add(source[i]);
    }
    final offset = ip - ref;
    out.add(offset & 0xff);
    out.add((offset >> 8) & 0xff);
    if (matchCode >= 0x0f) {
      var rest = matchCode - 0x0f;
      while (rest >= 0xff) {
        out.add(0xff);
        rest -= 0xff;
      }
      out.add(rest);
    }
    ip += matchLength;
    anchor = ip;
    // Seed the table inside the match tail so following repeats chain well.
    if (ip - 2 >= 0 && ip - 2 < searchLimit) {
      table[hash32(read32(ip - 2))] = ip - 2;
    }
  }
  emitLastLiterals(anchor);
  return Uint8List.fromList(out);
}

/// Creates the ScribeLz4Converter field converter for `bytes` members.
/// Lengths are capped at [maxArrayLength] (default 1,000,000).
ScribeConverter makeLz4Converter([int maxArrayLength = 1000000]) {
  int check(int length, String what) {
    if (length > maxArrayLength) {
      throw ScribeFormatError(
          'LZ4 $what $length exceeds the maximum of $maxArrayLength.');
    }
    return length;
  }

  return ScribeConverter(
    name: 'StreamScribe.Serialization.ScribeLz4Converter',
    write: (dynamic writer, Object? value, ConverterContext ctx) {
      final w = writer as WireWriter;
      final payload =
          value == null ? Uint8List(0) : (value as Uint8List);
      check(payload.length, 'original length');
      if (payload.length == 0) {
        w.writeVarUInt32(0);
        w.writeVarUInt32(0);
        return;
      }
      final compressed = encodeLz4Block(payload);
      w.writeVarUInt32(payload.length);
      w.writeVarUInt32(compressed.length);
      w.writeBytes(compressed);
    },
    read: (dynamic reader, ConverterContext ctx) {
      final r = reader as WireReader;
      final originalLength = check(r.readVarUInt32(), 'original length');
      final compressedLength = check(r.readVarUInt32(), 'compressed length');
      if (originalLength == 0 && compressedLength == 0) return Uint8List(0);
      final compressed = r.readBytesExact(compressedLength);
      return decodeLz4Block(compressed, originalLength, maxArrayLength);
    },
  );
}

/// Default LZ4 converter instance (1,000,000-length caps, like the
/// .NET default).
final ScribeConverter lz4Converter = makeLz4Converter();
