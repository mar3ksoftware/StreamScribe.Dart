// Accumulates wire bytes (WIRE-SPEC sections 2-5). All multi-byte writes
// take an explicit endianness; lengths are byte counts for strings/blobs
// and element counts for collections. 64-bit values are accepted as
// [int] or [BigInt]; values beyond the signed 64-bit range are carried
// as [BigInt] (unsigned 64-bit members read back as [BigInt]).

import 'dart:typed_data' as td;

import 'crc32.dart' as crc;
import 'decimal.dart';
import 'errors.dart';
import 'float16.dart';
import 'guid.dart';
import 'text.dart';
import 'times.dart';
import 'types.dart';

/// Validates an integer range, throwing [ScribeFormatError] outside it.
void checkIntRange(int value, int min, int max, String label) {
  if (value < min || value > max) {
    throw ScribeFormatError(
        '$label value $value is out of range ($min..$max).');
  }
}

/// Coerces an [int]/[BigInt] value to a [BigInt], throwing
/// [ScribeFormatError] for anything else.
BigInt bigIntValue(Object? value, String label) {
  if (value is BigInt) return value;
  if (value is int) return BigInt.from(value);
  throw ScribeFormatError('$label value $value is not an integer.');
}

bool _little(Endian endian) => endian == Endian.little;

td.Endian _tdEndian(Endian endian) =>
    endian == Endian.little ? td.Endian.little : td.Endian.big;

/// Low-level accumulating byte writer (the two-object style counterpart
/// of `MutableStream`). Append primitive encodings, then take the bytes
/// with [toBytes].
class WireWriter {
  final List<td.Uint8List> _chunks = [];
  int _totalLength = 0;
  final td.ByteData _scratch = td.ByteData(8);

  /// Total bytes written so far.
  int get length => _totalLength;

  /// All bytes written so far (a copy). Used by checksumming converters.
  td.Uint8List bytesSoFar() => toBytes();

  /// The accumulated bytes (a fresh copy).
  td.Uint8List toBytes() {
    final out = td.Uint8List(_totalLength);
    var offset = 0;
    for (final chunk in _chunks) {
      out.setRange(offset, offset + chunk.length, chunk);
      offset += chunk.length;
    }
    return out;
  }

  void _push(td.Uint8List bytes) {
    _chunks.add(bytes);
    _totalLength += bytes.length;
  }

  void _pushScratch(int count) {
    _push(td.Uint8List.fromList(td.Uint8List.sublistView(_scratch, 0, count)));
  }

  /// Writes raw bytes.
  void writeBytes(td.Uint8List bytes) {
    _push(td.Uint8List.fromList(bytes));
  }

  /// Alias for [writeBytes] (the `WriteSpan` extension in .NET).
  void writeSpan(td.Uint8List bytes) => writeBytes(bytes);

  /// Replaces every byte written so far with [value] (length unchanged).
  void fillWith(int value) {
    checkIntRange(value, 0, 0xff, 'byte');
    if (_totalLength == 0) return;
    _chunks
      ..clear()
      ..add(td.Uint8List(_totalLength)..fillRange(0, _totalLength, value));
  }

  /// Writes raw bytes zero-padded (or truncated) to exactly [fixedLength].
  void writeFixedBytes(td.Uint8List bytes, int fixedLength) {
    final count = bytes.length < fixedLength ? bytes.length : fixedLength;
    if (count > 0) {
      _push(td.Uint8List.sublistView(bytes, 0, count));
    }
    for (var i = count; i < fixedLength; i++) {
      writeUInt8(0);
    }
  }

  /// Writes [count] copies of [fill] (0 by default): reserved/padding fields.
  void writePadding(int count, [int fill = 0]) {
    if (count < 0) {
      throw ScribeFormatError('Padding count must be >= 0, got $count.');
    }
    checkIntRange(fill, 0, 0xff, 'byte');
    for (var i = 0; i < count; i++) {
      writeUInt8(fill);
    }
  }

  /// Writes an unsigned 8-bit integer (byte).
  void writeUInt8(int value) {
    checkIntRange(value, 0, 0xff, 'byte');
    _scratch.setUint8(0, value);
    _pushScratch(1);
  }

  /// Signed byte (sbyte), stored as its two's-complement byte.
  void writeInt8(int value) {
    checkIntRange(value, -0x80, 0x7f, 'sbyte');
    _scratch.setUint8(0, value & 0xff);
    _pushScratch(1);
  }

  /// Writes a boolean.
  void writeBoolean(bool value) => writeUInt8(value ? 1 : 0);

  /// Writes a signed 16-bit integer.
  void writeInt16(int value, [Endian endian = Endian.little]) {
    checkIntRange(value, -0x8000, 0x7fff, 'int16');
    _scratch.setInt16(0, value, _tdEndian(endian));
    _pushScratch(2);
  }

  /// Writes an unsigned 16-bit integer.
  void writeUInt16(int value, [Endian endian = Endian.little]) {
    checkIntRange(value, 0, 0xffff, 'uint16');
    _scratch.setUint16(0, value, _tdEndian(endian));
    _pushScratch(2);
  }

  /// Writes a UTF-16 code unit (char).
  void writeCharCodeUnit(int value, [Endian endian = Endian.little]) {
    writeUInt16(value & 0xffff, endian);
  }

  /// Writes a signed 32-bit integer.
  void writeInt32(int value, [Endian endian = Endian.little]) {
    checkIntRange(value, -0x80000000, 0x7fffffff, 'int32');
    _scratch.setInt32(0, value, _tdEndian(endian));
    _pushScratch(4);
  }

  /// Writes an unsigned 32-bit integer.
  void writeUInt32(int value, [Endian endian = Endian.little]) {
    checkIntRange(value, 0, 0xffffffff, 'uint32');
    _scratch.setUint32(0, value & 0xffffffff, _tdEndian(endian));
    _pushScratch(4);
  }

  /// Writes a signed 64-bit integer.
  void writeInt64(Object value, [Endian endian = Endian.little]) {
    final v = bigIntValue(value, 'int64');
    if (v < -(BigInt.one << 63) || v > (BigInt.one << 63) - BigInt.one) {
      throw ScribeFormatError('int64 value $v is out of range.');
    }
    _scratch.setInt64(0, v.toInt(), _tdEndian(endian));
    _pushScratch(8);
  }

  /// Writes an unsigned 64-bit integer.
  void writeUInt64(Object value, [Endian endian = Endian.little]) {
    var v = bigIntValue(value, 'uint64');
    if (v < BigInt.zero || v > (BigInt.one << 64) - BigInt.one) {
      throw ScribeFormatError('uint64 value $v is out of range.');
    }
    // Emit byte-by-byte from the BigInt: BigInt.toInt() saturates to
    // the signed 64-bit range instead of wrapping, so values above
    // Int64 max (e.g. UInt64 max) would lose their top bit.
    final bytes = td.Uint8List(8);
    for (var i = 0; i < 8; i++) {
      bytes[i] = (v & BigInt.from(0xff)).toInt();
      v >>= 8;
    }
    if (!_little(endian)) {
      _push(td.Uint8List.fromList(bytes.reversed.toList()));
    } else {
      _push(bytes);
    }
  }

  /// Writes a 32-bit float.
  void writeSingle(double value, [Endian endian = Endian.little]) {
    _scratch.setFloat32(0, value, _tdEndian(endian));
    _pushScratch(4);
  }

  /// Writes a 64-bit float.
  void writeDouble(double value, [Endian endian = Endian.little]) {
    _scratch.setFloat64(0, value, _tdEndian(endian));
    _pushScratch(8);
  }

  /// Writes a half-precision float.
  void writeFloat16(double value, [Endian endian = Endian.little]) {
    writeUInt16(float16ToBits(value), endian);
  }

  /// Writes an unsigned 24-bit integer.
  void writeUInt24(int value, [Endian endian = Endian.little]) {
    checkIntRange(value, 0, 0xffffff, 'uint24');
    if (_little(endian)) {
      writeUInt8(value & 0xff);
      writeUInt8((value >> 8) & 0xff);
      writeUInt8((value >> 16) & 0xff);
    } else {
      writeUInt8((value >> 16) & 0xff);
      writeUInt8((value >> 8) & 0xff);
      writeUInt8(value & 0xff);
    }
  }

  /// Writes a signed 24-bit integer.
  void writeInt24(int value, [Endian endian = Endian.little]) {
    checkIntRange(value, -0x800000, 0x7fffff, 'int24');
    writeUInt24(value & 0xffffff, endian);
  }

  /// Writes an unsigned 48-bit integer.
  void writeUInt48(Object value, [Endian endian = Endian.little]) {
    var v = bigIntValue(value, 'uint48');
    if (v < BigInt.zero || v > (BigInt.one << 48) - BigInt.one) {
      throw ScribeFormatError('uint48 value $v is out of range.');
    }
    final bytes = td.Uint8List(6);
    for (var i = 0; i < 6; i++) {
      bytes[i] = (v & BigInt.from(0xff)).toInt();
      v >>= 8;
    }
    if (!_little(endian)) {
      final reversed = td.Uint8List.fromList(bytes.reversed.toList());
      _push(reversed);
    } else {
      _push(bytes);
    }
  }

  /// Writes a signed 48-bit integer.
  void writeInt48(Object value, [Endian endian = Endian.little]) {
    final v = bigIntValue(value, 'int48');
    if (v < -(BigInt.one << 47) || v > (BigInt.one << 47) - BigInt.one) {
      throw ScribeFormatError('int48 value $v is out of range.');
    }
    writeUInt48(v & ((BigInt.one << 48) - BigInt.one), endian);
  }

  /// Unsigned LEB128 (ScribeFormat.VarUInt32 and VarUInt32 length prefixes).
  void writeVarUInt32(int value) {
    var v = value & 0xffffffff;
    while (v >= 0x80) {
      writeUInt8((v & 0x7f) | 0x80);
      v >>= 7;
    }
    writeUInt8(v);
  }

  /// ZigZag + unsigned LEB128 (ScribeFormat.VarInt32).
  void writeVarInt32(int value) {
    checkIntRange(value, -0x80000000, 0x7fffffff, 'varint32');
    writeVarUInt32(((value << 1) ^ (value >> 31)) & 0xffffffff);
  }

  /// 7-bit encoded int, BinaryWriter-compatible (ScribeFormat.SevenBit).
  void writeSevenBitEncodedInt(int value) {
    writeVarUInt32(value & 0xffffffff);
  }

  /// Writes a length prefix.
  void writeLengthPrefix(int count, LengthPrefixName prefix,
      [Endian endian = Endian.little]) {
    switch (prefix) {
      case LengthPrefixName.none:
        return;
      case LengthPrefixName.varUInt32:
        writeVarUInt32(count);
        return;
      case LengthPrefixName.u8:
        checkIntRange(count, 0, 0xff, 'length (u8 prefix)');
        writeUInt8(count);
        return;
      case LengthPrefixName.u16:
        checkIntRange(count, 0, 0xffff, 'length (u16 prefix)');
        writeUInt16(count, endian);
        return;
      case LengthPrefixName.u32:
        writeUInt32(count, endian);
        return;
    }
  }

  /// Writes a GUID from its canonical string form or a [ScribeGuid].
  void writeGuid(Object guid) {
    _push(guid is ScribeGuid ? guid.bytes : guidToBytes(guid.toString()));
  }

  /// Writes a decimal value ([ScribeDecimal], decimal string, or number).
  void writeDecimal(Object value, [Endian endian = Endian.little]) {
    final List<int> words;
    if (value is ScribeDecimal) {
      words = value.toWords();
    } else if (value is String) {
      words = decimalToBits(value);
    } else {
      words = decimalToBits(value.toString());
    }
    // Decimal words are unsigned 32-bit patterns (flags carry the
    // sign/scale bits); the signed writer would reject words with
    // the top bit set. Same bytes either way for smaller words.
    for (final word in words) {
      writeUInt32(word, endian);
    }
  }

  /// Unix milliseconds as int64 (WIRE-SPEC section 2, DateTime).
  void writeDateTime(DateTime value, [Endian endian = Endian.little]) {
    writeInt64(value.millisecondsSinceEpoch, endian);
  }

  /// TimeSpan ticks as int64.
  void writeTimeSpan(Object ticks, [Endian endian = Endian.little]) {
    writeInt64(ticks, endian);
  }

  /// Clock ticks (int64) + offset minutes (int16), WIRE-SPEC section 2.
  void writeDateTimeOffset(ScribeDateTimeOffset value,
      [Endian endian = Endian.little]) {
    writeInt64(value.ticks, endian);
    writeInt16(value.offsetMinutes, endian);
  }

  /// Alias for [writeFloat16] (the .NET `WriteHalf` extension).
  void writeHalf(double value, [Endian endian = Endian.little]) =>
      writeFloat16(value, endian);

  /// Alias for [writeDateTime] (the .NET `WriteDateTimeUtc` extension).
  void writeDateTimeUtc(DateTime value, [Endian endian = Endian.little]) =>
      writeDateTime(value, endian);

  /// Writes a UTF-8 string with a 1-byte length prefix.
  void writeStringU8(String value) {
    final payload = encodeText(value, ScribeTextEncoding.utf8, Endian.little);
    if (payload.length > 0xff) {
      throw ScribeFormatError(
          'UTF-8 payload is ${payload.length} bytes, exceeds U8 max 255.');
    }
    writeUInt8(payload.length);
    _push(payload);
  }

  /// Writes a UTF-8 string with a 2-byte length prefix in [endian].
  void writeStringU16(String value, [Endian endian = Endian.little]) {
    final payload = encodeText(value, ScribeTextEncoding.utf8, endian);
    if (payload.length > 0xffff) {
      throw ScribeFormatError(
          'UTF-8 payload is ${payload.length} bytes, exceeds U16 max.');
    }
    writeUInt16(payload.length, endian);
    _push(payload);
  }

  /// Writes a UTF-8 string with a 4-byte length prefix in [endian].
  void writeStringU32(String value, [Endian endian = Endian.little]) {
    final payload = encodeText(value, ScribeTextEncoding.utf8, endian);
    writeUInt32(payload.length, endian);
    _push(payload);
  }

  /// Writes a signed 16-bit integer in big-endian byte order.
  void writeInt16BigEndian(int value) => writeInt16(value, Endian.big);

  /// Writes a signed 16-bit integer in little-endian byte order.
  void writeInt16LittleEndian(int value) => writeInt16(value, Endian.little);

  /// Writes an unsigned 16-bit integer in big-endian byte order.
  void writeUInt16BigEndian(int value) => writeUInt16(value, Endian.big);

  /// Writes an unsigned 16-bit integer in little-endian byte order.
  void writeUInt16LittleEndian(int value) => writeUInt16(value, Endian.little);

  /// Writes a signed 32-bit integer in big-endian byte order.
  void writeInt32BigEndian(int value) => writeInt32(value, Endian.big);

  /// Writes a signed 32-bit integer in little-endian byte order.
  void writeInt32LittleEndian(int value) => writeInt32(value, Endian.little);

  /// Writes an unsigned 32-bit integer in big-endian byte order.
  void writeUInt32BigEndian(int value) => writeUInt32(value, Endian.big);

  /// Writes an unsigned 32-bit integer in little-endian byte order.
  void writeUInt32LittleEndian(int value) => writeUInt32(value, Endian.little);

  /// Writes a signed 64-bit integer in big-endian byte order.
  void writeInt64BigEndian(Object value) => writeInt64(value, Endian.big);

  /// Writes a signed 64-bit integer in little-endian byte order.
  void writeInt64LittleEndian(Object value) => writeInt64(value, Endian.little);

  /// Writes an unsigned 64-bit integer in big-endian byte order.
  void writeUInt64BigEndian(Object value) => writeUInt64(value, Endian.big);

  /// Writes an unsigned 64-bit integer in little-endian byte order.
  void writeUInt64LittleEndian(Object value) =>
      writeUInt64(value, Endian.little);

  /// Writes a 32-bit float in big-endian byte order.
  void writeSingleBigEndian(double value) => writeSingle(value, Endian.big);

  /// Writes a 32-bit float in little-endian byte order.
  void writeSingleLittleEndian(double value) =>
      writeSingle(value, Endian.little);

  /// Writes a 64-bit float in big-endian byte order.
  void writeDoubleBigEndian(double value) => writeDouble(value, Endian.big);

  /// Writes a 64-bit float in little-endian byte order.
  void writeDoubleLittleEndian(double value) =>
      writeDouble(value, Endian.little);

  /// Writes a signed 16-bit integer in host byte order.
  void writeInt16Native(int value) => writeInt16(value, hostEndian);

  /// Writes an unsigned 16-bit integer in host byte order.
  void writeUInt16Native(int value) => writeUInt16(value, hostEndian);

  /// Writes a signed 32-bit integer in host byte order.
  void writeInt32Native(int value) => writeInt32(value, hostEndian);

  /// Writes an unsigned 32-bit integer in host byte order.
  void writeUInt32Native(int value) => writeUInt32(value, hostEndian);

  /// Writes a signed 64-bit integer in host byte order.
  void writeInt64Native(Object value) => writeInt64(value, hostEndian);

  /// Writes an unsigned 64-bit integer in host byte order.
  void writeUInt64Native(Object value) => writeUInt64(value, hostEndian);

  /// Writes a 32-bit float in host byte order.
  void writeSingleNative(double value) => writeSingle(value, hostEndian);

  /// Writes a 64-bit float in host byte order.
  void writeDoubleNative(double value) => writeDouble(value, hostEndian);

  /// IEEE CRC-32 of everything written so far (the .NET `Crc32()` extension).
  int crc32() => crc.crc32(toBytes());

  /// CRC-32C (Castagnoli) of everything written so far.
  int crc32C() => crc.crc32c(toBytes());

  /// Iterates over a snapshot of the bytes written so far.
  Iterable<int> iterateBytes() => toBytes();
}
