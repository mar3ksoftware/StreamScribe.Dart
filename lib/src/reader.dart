// Sequential reader over a byte array with bounds tracking and length caps
// (WIRE-SPEC sections 2-5, 12). Truncated input throws
// [ScribeTruncatedInputError]; malformed framing throws [ScribeFormatError].
// Signed 64-bit values read as [int], unsigned 64-bit values as [BigInt],
// and decimals read as [ScribeDecimal].

import 'dart:typed_data' as td;

import 'crc32.dart' as crc;
import 'decimal.dart';
import 'errors.dart';
import 'float16.dart';
import 'guid.dart';
import 'text.dart';
import 'times.dart';
import 'types.dart';

td.Endian _tdEndian(Endian endian) =>
    endian == Endian.little ? td.Endian.little : td.Endian.big;

/// Low-level cursor reader over a [td.Uint8List] (the two-object style
/// counterpart of `ImmutableStream`). Reads are bounds-checked and throw
/// [ScribeTruncatedInputError] when the input ends early.
class WireReader {
  /// Creates a reader over [bytes] with a [maxArrayLength] cap.
  WireReader(this.bytes, [this.maxArrayLength = defaultMaxArrayLength])
      : _view = td.ByteData.sublistView(bytes);

  /// The underlying buffer.
  final td.Uint8List bytes;

  /// Cap enforced on length-prefixed reads.
  final int maxArrayLength;

  final td.ByteData _view;
  int _pos = 0;

  /// Total bytes in the underlying buffer.
  int get length => bytes.length;

  /// Current read cursor position.
  int get position => _pos;

  /// Moves the read cursor (setter for [position]).
  set position(int value) => moveTo(value);

  /// Bytes remaining from the cursor to the end.
  int get remaining => bytes.length - _pos;

  /// Whether the read cursor has reached the end.
  bool get atEnd => _pos >= bytes.length;

  /// Bytes consumed so far (a copy). Used by checksumming converters.
  td.Uint8List bytesSoFar() => td.Uint8List.fromList(bytes.sublist(0, _pos));

  void _need(int count) {
    if (count < 0 || _pos + count > bytes.length) {
      throw ScribeTruncatedInputError(
          'Truncated input: wanted $count byte(s) at offset $_pos (length ${bytes.length}).');
    }
  }

  /// Skips [count] bytes, throwing [ScribeTruncatedInputError] past the end.
  void skip(int count) {
    _need(count);
    _pos += count;
  }

  /// Moves the cursor to an absolute position (0..length).
  /// Throws [PointerOverflowError] outside.
  void moveTo(int position) {
    if (position < 0 || position > bytes.length) {
      throw PointerOverflowError(
          'Value of $_pos has to be contained within the range of 0..${bytes.length}.');
    }
    _pos = position;
  }

  /// Moves the cursor by a signed offset.
  /// Throws [PointerOverflowError] if the target leaves 0..length.
  void moveBy(int offset) => moveTo(_pos + offset);

  /// Skips [count] bytes ahead.
  void skipBytes(int count) {
    if (count < 0) {
      throw ScribeFormatError('Cannot skip a negative number of bytes ($count).');
    }
    skip(count);
  }

  /// Advances to the next [alignment] boundary; returns bytes skipped.
  int alignRead(int alignment) {
    if (alignment <= 0) {
      throw ScribeFormatError('Alignment must be > 0, got $alignment.');
    }
    final skipped = (alignment - (_pos % alignment)) % alignment;
    if (skipped > 0) skip(skipped);
    return skipped;
  }

  /// Reads exactly [count] bytes (a copy).
  td.Uint8List readBytesExact(int count) {
    _need(count);
    final out = td.Uint8List.fromList(bytes.sublist(_pos, _pos + count));
    _pos += count;
    return out;
  }

  /// Reads exactly [count] bytes (a copy) — the `ReadBytes` name from .NET.
  td.Uint8List readBytes(int count) {
    if (count < 0) {
      throw ScribeFormatError('Amount must be >= 0, got $count.');
    }
    return readBytesExact(count);
  }

  /// Reads exactly [count] bytes as a view sharing the underlying buffer
  /// (no copy); the cursor advances.
  td.Uint8List readBytesMemory(int count) {
    if (count < 0) {
      throw ScribeFormatError('Amount must be >= 0, got $count.');
    }
    _need(count);
    final out = td.Uint8List.sublistView(bytes, _pos, _pos + count);
    _pos += count;
    return out;
  }

  /// Reads one byte, or returns null at end of input.
  int? tryReadUInt8() {
    if (remaining < 1) return null;
    return readUInt8();
  }

  /// Reads exactly [count] bytes, or returns null when fewer remain
  /// (the cursor does not move on failure).
  td.Uint8List? tryReadBytes(int count) {
    if (count < 0) {
      throw ScribeFormatError('Amount must be >= 0, got $count.');
    }
    if (count > remaining) return null;
    return readBytesExact(count);
  }

  /// Copies up to `destination.length` bytes into `destination` and
  /// returns the count copied (0 at end of input).
  int readInto(td.Uint8List destination) {
    final count =
        destination.length < remaining ? destination.length : remaining;
    if (count > 0) {
      destination.setRange(0, count, bytes, _pos);
      _pos += count;
    }
    return count;
  }

  /// Fills `destination` completely or throws [ScribeTruncatedInputError].
  void readExactly(td.Uint8List destination) {
    final read = readInto(destination);
    if (read < destination.length) {
      throw ScribeTruncatedInputError(
          'Cannot read ${destination.length} bytes at position $_pos (got $read).');
    }
  }

  /// Byte at an absolute index (the stream indexer in .NET).
  int byteAt(int index) {
    if (index < 0 || index >= bytes.length) {
      throw ScribeTruncatedInputError(
          'Index $index is outside the stream (length ${bytes.length}).');
    }
    return bytes[index];
  }

  /// A copy of all bytes in the stream, regardless of cursor position.
  td.Uint8List toBytes() => td.Uint8List.fromList(bytes);

  /// IEEE CRC-32 over all bytes in the stream.
  int crc32() => crc.crc32(bytes);

  /// CRC-32C (Castagnoli) over all bytes in the stream.
  int crc32C() => crc.crc32c(bytes);

  /// Iterates over all bytes in the stream, from index 0.
  Iterable<int> iterateBytes() => bytes;

  /// Reads exactly [count] bytes (a copy).
  td.Uint8List readFixedBytes(int count) => readBytesExact(count);

  /// Reads an unsigned 8-bit integer (byte).
  int readUInt8() {
    _need(1);
    return _view.getUint8(_pos++);
  }

  /// Signed byte (sbyte).
  int readInt8() {
    final b = readUInt8();
    return b < 0x80 ? b : b - 0x100;
  }

  /// Reads a boolean.
  bool readBoolean() => readUInt8() != 0;

  /// Reads a signed 16-bit integer.
  int readInt16([Endian endian = Endian.little]) {
    _need(2);
    final v = _view.getInt16(_pos, _tdEndian(endian));
    _pos += 2;
    return v;
  }

  /// Reads an unsigned 16-bit integer.
  int readUInt16([Endian endian = Endian.little]) {
    _need(2);
    final v = _view.getUint16(_pos, _tdEndian(endian));
    _pos += 2;
    return v;
  }

  /// Reads a UTF-16 code unit (char).
  int readCharCodeUnit([Endian endian = Endian.little]) =>
      readUInt16(endian);

  /// Reads a signed 32-bit integer.
  int readInt32([Endian endian = Endian.little]) {
    _need(4);
    final v = _view.getInt32(_pos, _tdEndian(endian));
    _pos += 4;
    return v;
  }

  /// Reads an unsigned 32-bit integer.
  int readUInt32([Endian endian = Endian.little]) {
    _need(4);
    final v = _view.getUint32(_pos, _tdEndian(endian));
    _pos += 4;
    return v;
  }

  /// Reads a signed 64-bit integer.
  int readInt64([Endian endian = Endian.little]) {
    _need(8);
    final v = _view.getInt64(_pos, _tdEndian(endian));
    _pos += 8;
    return v;
  }

  /// Reads an unsigned 64-bit integer (as [BigInt]).
  BigInt readUInt64([Endian endian = Endian.little]) {
    _need(8);
    var v = BigInt.zero;
    for (var i = 0; i < 8; i++) {
      final index = isLittleEndian(endian) ? _pos + i : _pos + (7 - i);
      v |= BigInt.from(bytes[index]) << (i * 8);
    }
    _pos += 8;
    return v;
  }

  /// Reads a 32-bit float.
  double readSingle([Endian endian = Endian.little]) {
    _need(4);
    final v = _view.getFloat32(_pos, _tdEndian(endian));
    _pos += 4;
    return v;
  }

  /// Reads a 64-bit float.
  double readDouble([Endian endian = Endian.little]) {
    _need(8);
    final v = _view.getFloat64(_pos, _tdEndian(endian));
    _pos += 8;
    return v;
  }

  /// Reads a half-precision float.
  double readFloat16([Endian endian = Endian.little]) =>
      float16FromBits(readUInt16(endian));

  /// Reads an unsigned 24-bit integer.
  int readUInt24([Endian endian = Endian.little]) {
    _need(3);
    final p = _pos;
    _pos += 3;
    if (isLittleEndian(endian)) {
      return bytes[p] | (bytes[p + 1] << 8) | (bytes[p + 2] << 16);
    }
    return bytes[p + 2] | (bytes[p + 1] << 8) | (bytes[p] << 16);
  }

  /// Reads a signed 24-bit integer.
  int readInt24([Endian endian = Endian.little]) {
    final v = readUInt24(endian);
    return v & 0x800000 != 0 ? v - 0x1000000 : v;
  }

  /// Reads an unsigned 48-bit integer.
  BigInt readUInt48([Endian endian = Endian.little]) {
    _need(6);
    var v = BigInt.zero;
    for (var i = 0; i < 6; i++) {
      final index = isLittleEndian(endian) ? _pos + i : _pos + (5 - i);
      v |= BigInt.from(bytes[index]) << (i * 8);
    }
    _pos += 6;
    return v;
  }

  /// Reads a signed 48-bit integer.
  int readInt48([Endian endian = Endian.little]) {
    final v = readUInt48(endian);
    final limit = BigInt.one << 47;
    if (v >= limit) {
      return (v - (BigInt.one << 48)).toInt();
    }
    return v.toInt();
  }

  /// Unsigned LEB128, at most 5 bytes (ScribeFormat.VarUInt32).
  int readVarUInt32() {
    var result = 0;
    var shift = 0;
    for (;;) {
      final byte = readUInt8();
      result = (result | ((byte & 0x7f) << shift)) & 0xffffffff;
      if ((byte & 0x80) == 0) return result;
      shift += 7;
      if (shift > 28) {
        throw const ScribeFormatError('Malformed VarUInt32: more than 5 bytes.');
      }
    }
  }

  /// ZigZag + unsigned LEB128 (ScribeFormat.VarInt32).
  int readVarInt32() {
    final v = readVarUInt32();
    return ((v >> 1) ^ -(v & 1)) | 0;
  }

  /// 7-bit encoded int, BinaryReader-compatible (ScribeFormat.SevenBit).
  int readSevenBitEncodedInt() {
    var result = 0;
    var shift = 0;
    for (var i = 0; i < 5; i++) {
      final byte = readUInt8();
      result |= (byte & 0x7f) << shift;
      // Reinterpret the low 32 bits as a signed int32 (.NET-compatible).
      if ((byte & 0x80) == 0) return (result << 32) >> 32;
      shift += 7;
    }
    throw const ScribeFormatError(
        'Malformed 7-bit encoded int: more than 5 bytes.');
  }

  /// Reads a length/count prefix and enforces the MaxArrayLength cap.
  int readLengthPrefix(LengthPrefixName prefix,
      [Endian endian = Endian.little]) {
    final int count;
    switch (prefix) {
      case LengthPrefixName.varUInt32:
        count = readVarUInt32();
        break;
      case LengthPrefixName.u8:
        count = readUInt8();
        break;
      case LengthPrefixName.u16:
        count = readUInt16(endian);
        break;
      case LengthPrefixName.u32:
        count = readUInt32(endian);
        break;
      case LengthPrefixName.none:
        throw const ScribeFormatError(
            'LengthPrefix.None carries no length on the wire.');
    }
    return checkLength(count);
  }

  /// Enforces the MaxArrayLength cap on a count from elsewhere.
  int checkLength(int count) {
    if (count < 0 || count > maxArrayLength) {
      throw ScribeFormatError(
          'Length $count exceeds the maximum of $maxArrayLength (MaxArrayLength).');
    }
    return count;
  }

  /// Reads a GUID.
  ScribeGuid readGuid() => ScribeGuid(readBytesExact(16));

  /// Reads a decimal value.
  ScribeDecimal readDecimal([Endian endian = Endian.little]) {
    final words = [
      readInt32(endian),
      readInt32(endian),
      readInt32(endian),
      readInt32(endian)
    ];
    return scribeDecimalFromBits(words);
  }

  /// Unix milliseconds as a UTC [DateTime] (WIRE-SPEC section 2).
  DateTime readDateTime([Endian endian = Endian.little]) =>
      DateTime.fromMillisecondsSinceEpoch(readInt64(endian), isUtc: true);

  /// Alias for [readDateTime] (the .NET `ReadDateTimeUtc` extension).
  DateTime readDateTimeUtc([Endian endian = Endian.little]) =>
      readDateTime(endian);

  /// TimeSpan ticks.
  int readTimeSpan([Endian endian = Endian.little]) =>
      readInt64(endian);

  /// Reads a datetime-offset value (clock ticks + offset minutes).
  ScribeDateTimeOffset readDateTimeOffset(
      [Endian endian = Endian.little]) {
    final ticks = readInt64(endian);
    final offsetMinutes = readInt16(endian);
    return ScribeDateTimeOffset(ticks: ticks, offsetMinutes: offsetMinutes);
  }

  /// Alias for [readFloat16] (the .NET `ReadHalf` extension).
  double readHalf([Endian endian = Endian.little]) => readFloat16(endian);

  /// Reads a UTF-8 string with a 1-byte length prefix.
  String readStringU8() {
    final len = readUInt8();
    return len == 0
        ? ''
        : decodeText(readBytesExact(len), ScribeTextEncoding.utf8, Endian.little);
  }

  /// Reads a UTF-8 string with a 2-byte length prefix in [endian].
  String readStringU16([Endian endian = Endian.little]) {
    final len = readUInt16(endian);
    return len == 0
        ? ''
        : decodeText(readBytesExact(len), ScribeTextEncoding.utf8, endian);
  }

  /// Reads a UTF-8 string with a 4-byte length prefix in [endian].
  String readStringU32([Endian endian = Endian.little]) {
    final len = readUInt32(endian);
    if (len > 0x7fffffff) {
      throw ScribeFormatError('String payload $len exceeds max.');
    }
    return len == 0
        ? ''
        : decodeText(readBytesExact(len), ScribeTextEncoding.utf8, endian);
  }

  /// Reads a signed 16-bit integer in big-endian byte order.
  int readInt16BigEndian() => readInt16(Endian.big);

  /// Reads a signed 16-bit integer in little-endian byte order.
  int readInt16LittleEndian() => readInt16(Endian.little);

  /// Reads an unsigned 16-bit integer in big-endian byte order.
  int readUInt16BigEndian() => readUInt16(Endian.big);

  /// Reads an unsigned 16-bit integer in little-endian byte order.
  int readUInt16LittleEndian() => readUInt16(Endian.little);

  /// Reads a signed 32-bit integer in big-endian byte order.
  int readInt32BigEndian() => readInt32(Endian.big);

  /// Reads a signed 32-bit integer in little-endian byte order.
  int readInt32LittleEndian() => readInt32(Endian.little);

  /// Reads an unsigned 32-bit integer in big-endian byte order.
  int readUInt32BigEndian() => readUInt32(Endian.big);

  /// Reads an unsigned 32-bit integer in little-endian byte order.
  int readUInt32LittleEndian() => readUInt32(Endian.little);

  /// Reads a signed 64-bit integer in big-endian byte order.
  int readInt64BigEndian() => readInt64(Endian.big);

  /// Reads a signed 64-bit integer in little-endian byte order.
  int readInt64LittleEndian() => readInt64(Endian.little);

  /// Reads an unsigned 64-bit integer in big-endian byte order.
  BigInt readUInt64BigEndian() => readUInt64(Endian.big);

  /// Reads an unsigned 64-bit integer in little-endian byte order.
  BigInt readUInt64LittleEndian() => readUInt64(Endian.little);

  /// Reads a 32-bit float in big-endian byte order.
  double readSingleBigEndian() => readSingle(Endian.big);

  /// Reads a 32-bit float in little-endian byte order.
  double readSingleLittleEndian() => readSingle(Endian.little);

  /// Reads a 64-bit float in big-endian byte order.
  double readDoubleBigEndian() => readDouble(Endian.big);

  /// Reads a 64-bit float in little-endian byte order.
  double readDoubleLittleEndian() => readDouble(Endian.little);

  /// Reads a signed 16-bit integer in host byte order.
  int readInt16Native() => readInt16(hostEndian);

  /// Reads an unsigned 16-bit integer in host byte order.
  int readUInt16Native() => readUInt16(hostEndian);

  /// Reads a signed 32-bit integer in host byte order.
  int readInt32Native() => readInt32(hostEndian);

  /// Reads an unsigned 32-bit integer in host byte order.
  int readUInt32Native() => readUInt32(hostEndian);

  /// Reads a signed 64-bit integer in host byte order.
  int readInt64Native() => readInt64(hostEndian);

  /// Reads an unsigned 64-bit integer in host byte order.
  BigInt readUInt64Native() => readUInt64(hostEndian);

  /// Reads a 32-bit float in host byte order.
  double readSingleNative() => readSingle(hostEndian);

  /// Reads a 64-bit float in host byte order.
  double readDoubleNative() => readDouble(hostEndian);
}
