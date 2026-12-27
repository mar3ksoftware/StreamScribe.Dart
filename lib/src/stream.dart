// Unified read/write streams and their builder — the Dart analogue of
// .NET's IMutableStream / IImmutableStream / IStreamBuilder. One cursor
// serves both directions: writes overwrite at the cursor inside
// existing content and extend at the end; reads advance the same
// cursor. [WireWriter] (write-only) and [WireReader] (read-only)
// remain the narrower building blocks underneath.

import 'dart:typed_data' hide Endian;

import 'crc32.dart' as crc;
import 'errors.dart';
import 'reader.dart';
import 'times.dart';
import 'types.dart';
import 'writer.dart';

/// Creates a fresh scratch [WireWriter], runs [fn], returns its bytes.
Uint8List _scratchBytes(void Function(WireWriter) fn) {
  final w = WireWriter();
  fn(w);
  return w.toBytes();
}

/// A growable stream you can both read and write with one cursor.
/// Write methods return `this` so calls chain fluently.
class MutableStream {
  /// Creates a mutable stream over a copy of [initial] bytes.
  MutableStream([Iterable<int>? initial, this.maxArrayLength = defaultMaxArrayLength]) {
    final src = initial == null ? Uint8List(0) : Uint8List.fromList(initial.toList());
    _backing = Uint8List(src.length > 16 ? src.length : 16);
    _backing.setRange(0, src.length, src);
    _len = src.length;
  }

  /// Cap enforced on length-prefixed reads.
  final int maxArrayLength;

  late Uint8List _backing;
  int _len = 0;
  int _pos = 0;

  /// Number of bytes currently stored.
  int get length => _len;

  /// Current read/write position (0..length).
  int get position => _pos;

  /// Moves the cursor to an absolute position (0..length).
  set position(int value) => moveTo(value);

  /// Bytes remaining from [position] to the end.
  int get remaining => _len - _pos;

  /// Whether the cursor has reached the end of the buffer.
  bool get atEnd => _pos >= _len;

  /// A copy of all bytes currently stored.
  Uint8List toBytes() => Uint8List.fromList(_backing.sublist(0, _len));

  /// Bytes before the cursor (a copy) — what checksumming converters read.
  Uint8List bytesSoFar() => Uint8List.fromList(_backing.sublist(0, _pos));

  /// Byte at an absolute index (0..length-1), cursor-independent.
  int byteAt(int index) {
    if (index < 0 || index >= _len) {
      throw ScribeTruncatedInputError(
          'Index $index is outside the stream (length $_len).');
    }
    return _backing[index];
  }

  /// Iterates over all stored bytes, from index 0.
  Iterable<int> iterateBytes() => toBytes();

  /// Deep copy: same bytes, cursor reset to 0.
  MutableStream clone() => MutableStream(toBytes(), maxArrayLength);

  /// Byte-for-byte comparison against another stream or byte array.
  bool equals(Object other) {
    final Uint8List bytes;
    if (other is Uint8List) {
      bytes = other;
    } else if (other is MutableStream) {
      bytes = other.toBytes();
    } else if (other is ImmutableStream) {
      bytes = other.toBytes();
    } else {
      return false;
    }
    if (bytes.length != _len) return false;
    for (var i = 0; i < _len; i++) {
      if (_backing[i] != bytes[i]) return false;
    }
    return true;
  }

  /// A new immutable stream over a copy of bytes [offset, offset+count).
  ImmutableStream slice(int offset, int count) {
    _checkSlice(offset, count, _len);
    return ImmutableStream(
        Uint8List.fromList(_backing.sublist(offset, offset + count)));
  }

  /// IEEE CRC-32 over all stored bytes.
  int crc32() => crc.crc32(toBytes());

  /// CRC-32C (Castagnoli) over all stored bytes.
  int crc32C() => crc.crc32c(toBytes());

  // -- cursor movement -------------------------------------------------------

  /// Moves the cursor to an absolute position (0..length).
  MutableStream moveTo(int position) {
    if (position < 0 || position > _len) {
      throw PointerOverflowError(
          'Value of $_pos has to be contained within the range of 0..$_len.');
    }
    _pos = position;
    return this;
  }

  /// Moves the cursor by a signed offset.
  MutableStream moveBy(int offset) => moveTo(_pos + offset);

  /// Skips [count] bytes ahead. Throws [ScribeTruncatedInputError] past the end.
  MutableStream skip(int count) {
    if (count < 0) {
      throw ScribeFormatError('Cannot skip a negative number of bytes ($count).');
    }
    if (_pos + count > _len) {
      throw ScribeTruncatedInputError(
          'Truncated input: wanted $count byte(s) at offset $_pos (length $_len).');
    }
    _pos += count;
    return this;
  }

  /// Alias for [skip].
  MutableStream skipBytes(int count) => skip(count);

  /// Advances to the next [alignment] boundary; returns bytes skipped.
  int alignRead(int alignment) {
    if (alignment <= 0) {
      throw ScribeFormatError('Alignment must be > 0, got $alignment.');
    }
    final skipped = (alignment - (_pos % alignment)) % alignment;
    if (skipped > 0) skip(skipped);
    return skipped;
  }

  /// Overwrites every stored byte with [value] and leaves the cursor
  /// at the end. On an empty stream this is a no-op.
  MutableStream fillWith(int value) {
    if (value < 0 || value > 0xff) {
      throw ScribeFormatError('byte value $value is out of range (0..255).');
    }
    _backing.fillRange(0, _len, value);
    _pos = _len;
    return this;
  }

  // -- delegation plumbing -----------------------------------------------------

  void _ensureCapacity(int needed) {
    if (needed <= _backing.length) return;
    var capacity = _backing.length * 2;
    if (capacity < 16) capacity = 16;
    while (capacity < needed) {
      capacity *= 2;
    }
    final grown = Uint8List(capacity);
    grown.setRange(0, _len, _backing);
    _backing = grown;
  }

  MutableStream _writeWith(void Function(WireWriter) fn) {
    final bytes = _scratchBytes(fn);
    if (bytes.isNotEmpty) {
      _ensureCapacity(_pos + bytes.length);
      _backing.setRange(_pos, _pos + bytes.length, bytes);
      _pos += bytes.length;
      if (_pos > _len) _len = _pos;
    }
    return this;
  }

  T _readWith<T>(T Function(WireReader) fn) {
    final view = Uint8List.sublistView(_backing, _pos, _len);
    final reader = WireReader(view, maxArrayLength);
    final value = fn(reader);
    _pos += reader.position;
    return value;
  }

  // -- writes (fluent: every method returns this) ------------------------------

  /// Writes raw bytes at the cursor.
  MutableStream writeBytes(Uint8List bytes) => _writeWith((w) => w.writeBytes(bytes));

  /// Writes bytes from a span at the cursor.
  MutableStream writeSpan(Uint8List bytes) => _writeWith((w) => w.writeSpan(bytes));

  /// Writes bytes zero-padded/truncated to exactly [fixedLength].
  MutableStream writeFixedBytes(Uint8List bytes, int fixedLength) =>
      _writeWith((w) => w.writeFixedBytes(bytes, fixedLength));

  /// Writes [count] padding bytes filled with [fill] (default 0).
  MutableStream writePadding(int count, [int fill = 0]) =>
      _writeWith((w) => w.writePadding(count, fill));

  /// Writes an unsigned 8-bit integer (byte) at the cursor.
  MutableStream writeUInt8(int value) => _writeWith((w) => w.writeUInt8(value));

  /// Writes a signed 8-bit integer at the cursor.
  MutableStream writeInt8(int value) => _writeWith((w) => w.writeInt8(value));

  /// Writes a boolean at the cursor.
  MutableStream writeBoolean(bool value) => _writeWith((w) => w.writeBoolean(value));

  /// Writes a signed 16-bit integer at the cursor.
  MutableStream writeInt16(int value, [Endian endian = Endian.little]) =>
      _writeWith((w) => w.writeInt16(value, endian));

  /// Writes an unsigned 16-bit integer at the cursor.
  MutableStream writeUInt16(int value, [Endian endian = Endian.little]) =>
      _writeWith((w) => w.writeUInt16(value, endian));

  /// Writes a UTF-16 code unit (char) at the cursor.
  MutableStream writeCharCodeUnit(int value, [Endian endian = Endian.little]) =>
      _writeWith((w) => w.writeCharCodeUnit(value, endian));

  /// Writes a signed 32-bit integer at the cursor.
  MutableStream writeInt32(int value, [Endian endian = Endian.little]) =>
      _writeWith((w) => w.writeInt32(value, endian));

  /// Writes an unsigned 32-bit integer at the cursor.
  MutableStream writeUInt32(int value, [Endian endian = Endian.little]) =>
      _writeWith((w) => w.writeUInt32(value, endian));

  /// Writes a signed 64-bit integer at the cursor.
  MutableStream writeInt64(Object value, [Endian endian = Endian.little]) =>
      _writeWith((w) => w.writeInt64(value, endian));

  /// Writes an unsigned 64-bit integer at the cursor.
  MutableStream writeUInt64(Object value, [Endian endian = Endian.little]) =>
      _writeWith((w) => w.writeUInt64(value, endian));

  /// Writes a 32-bit float at the cursor.
  MutableStream writeSingle(double value, [Endian endian = Endian.little]) =>
      _writeWith((w) => w.writeSingle(value, endian));

  /// Writes a 64-bit float at the cursor.
  MutableStream writeDouble(double value, [Endian endian = Endian.little]) =>
      _writeWith((w) => w.writeDouble(value, endian));

  /// Writes a half-precision float at the cursor.
  MutableStream writeFloat16(double value, [Endian endian = Endian.little]) =>
      _writeWith((w) => w.writeFloat16(value, endian));

  /// Writes a half-precision float at the cursor.
  MutableStream writeHalf(double value, [Endian endian = Endian.little]) =>
      _writeWith((w) => w.writeHalf(value, endian));

  /// Writes an unsigned 24-bit integer at the cursor.
  MutableStream writeUInt24(int value, [Endian endian = Endian.little]) =>
      _writeWith((w) => w.writeUInt24(value, endian));

  /// Writes a signed 24-bit integer at the cursor.
  MutableStream writeInt24(int value, [Endian endian = Endian.little]) =>
      _writeWith((w) => w.writeInt24(value, endian));

  /// Writes an unsigned 48-bit integer at the cursor.
  MutableStream writeUInt48(Object value, [Endian endian = Endian.little]) =>
      _writeWith((w) => w.writeUInt48(value, endian));

  /// Writes a signed 48-bit integer at the cursor.
  MutableStream writeInt48(Object value, [Endian endian = Endian.little]) =>
      _writeWith((w) => w.writeInt48(value, endian));

  /// Writes an unsigned LEB128 varint (VarUInt32) at the cursor.
  MutableStream writeVarUInt32(int value) =>
      _writeWith((w) => w.writeVarUInt32(value));

  /// Writes a zigzag varint (VarInt32) at the cursor.
  MutableStream writeVarInt32(int value) =>
      _writeWith((w) => w.writeVarInt32(value));

  /// Writes a seven-bit-encoded integer at the cursor.
  MutableStream writeSevenBitEncodedInt(int value) =>
      _writeWith((w) => w.writeSevenBitEncodedInt(value));

  /// Writes a length prefix at the cursor.
  MutableStream writeLengthPrefix(int count, LengthPrefixName prefix,
          [Endian endian = Endian.little]) =>
      _writeWith((w) => w.writeLengthPrefix(count, prefix, endian));

  /// Writes a GUID at the cursor.
  MutableStream writeGuid(Object value) => _writeWith((w) => w.writeGuid(value));

  /// Writes a decimal value at the cursor.
  MutableStream writeDecimal(Object value, [Endian endian = Endian.little]) =>
      _writeWith((w) => w.writeDecimal(value, endian));

  /// Writes a datetime (Unix milliseconds) at the cursor.
  MutableStream writeDateTime(DateTime value, [Endian endian = Endian.little]) =>
      _writeWith((w) => w.writeDateTime(value, endian));

  /// Writes a UTC datetime (Unix milliseconds) at the cursor.
  MutableStream writeDateTimeUtc(DateTime value,
          [Endian endian = Endian.little]) =>
      _writeWith((w) => w.writeDateTimeUtc(value, endian));

  /// Writes a timespan (in .NET ticks) at the cursor.
  MutableStream writeTimeSpan(Object ticks, [Endian endian = Endian.little]) =>
      _writeWith((w) => w.writeTimeSpan(ticks, endian));

  /// Writes a datetime-offset value at the cursor.
  MutableStream writeDateTimeOffset(ScribeDateTimeOffset value,
          [Endian endian = Endian.little]) =>
      _writeWith((w) => w.writeDateTimeOffset(value, endian));

  /// Writes a U8-length-prefixed string at the cursor.
  MutableStream writeStringU8(String value) =>
      _writeWith((w) => w.writeStringU8(value));

  /// Writes a U16-length-prefixed string at the cursor.
  MutableStream writeStringU16(String value, [Endian endian = Endian.little]) =>
      _writeWith((w) => w.writeStringU16(value, endian));

  /// Writes a U32-length-prefixed string at the cursor.
  MutableStream writeStringU32(String value, [Endian endian = Endian.little]) =>
      _writeWith((w) => w.writeStringU32(value, endian));

  /// Writes a signed 16-bit integer in big-endian byte order at the cursor.
  MutableStream writeInt16BigEndian(int value) =>
      _writeWith((w) => w.writeInt16BigEndian(value));

  /// Writes a signed 16-bit integer in little-endian byte order at the cursor.
  MutableStream writeInt16LittleEndian(int value) =>
      _writeWith((w) => w.writeInt16LittleEndian(value));

  /// Writes an unsigned 16-bit integer in big-endian byte order at the cursor.
  MutableStream writeUInt16BigEndian(int value) =>
      _writeWith((w) => w.writeUInt16BigEndian(value));

  /// Writes an unsigned 16-bit integer in little-endian byte order at the cursor.
  MutableStream writeUInt16LittleEndian(int value) =>
      _writeWith((w) => w.writeUInt16LittleEndian(value));

  /// Writes a signed 32-bit integer in big-endian byte order at the cursor.
  MutableStream writeInt32BigEndian(int value) =>
      _writeWith((w) => w.writeInt32BigEndian(value));

  /// Writes a signed 32-bit integer in little-endian byte order at the cursor.
  MutableStream writeInt32LittleEndian(int value) =>
      _writeWith((w) => w.writeInt32LittleEndian(value));

  /// Writes an unsigned 32-bit integer in big-endian byte order at the cursor.
  MutableStream writeUInt32BigEndian(int value) =>
      _writeWith((w) => w.writeUInt32BigEndian(value));

  /// Writes an unsigned 32-bit integer in little-endian byte order at the cursor.
  MutableStream writeUInt32LittleEndian(int value) =>
      _writeWith((w) => w.writeUInt32LittleEndian(value));

  /// Writes a signed 64-bit integer in big-endian byte order at the cursor.
  MutableStream writeInt64BigEndian(Object value) =>
      _writeWith((w) => w.writeInt64BigEndian(value));

  /// Writes a signed 64-bit integer in little-endian byte order at the cursor.
  MutableStream writeInt64LittleEndian(Object value) =>
      _writeWith((w) => w.writeInt64LittleEndian(value));

  /// Writes an unsigned 64-bit integer in big-endian byte order at the cursor.
  MutableStream writeUInt64BigEndian(Object value) =>
      _writeWith((w) => w.writeUInt64BigEndian(value));

  /// Writes an unsigned 64-bit integer in little-endian byte order at the cursor.
  MutableStream writeUInt64LittleEndian(Object value) =>
      _writeWith((w) => w.writeUInt64LittleEndian(value));

  /// Writes a 32-bit float in big-endian byte order at the cursor.
  MutableStream writeSingleBigEndian(double value) =>
      _writeWith((w) => w.writeSingleBigEndian(value));

  /// Writes a 32-bit float in little-endian byte order at the cursor.
  MutableStream writeSingleLittleEndian(double value) =>
      _writeWith((w) => w.writeSingleLittleEndian(value));

  /// Writes a 64-bit float in big-endian byte order at the cursor.
  MutableStream writeDoubleBigEndian(double value) =>
      _writeWith((w) => w.writeDoubleBigEndian(value));

  /// Writes a 64-bit float in little-endian byte order at the cursor.
  MutableStream writeDoubleLittleEndian(double value) =>
      _writeWith((w) => w.writeDoubleLittleEndian(value));

  /// Writes a signed 16-bit integer in host byte order at the cursor.
  MutableStream writeInt16Native(int value) =>
      _writeWith((w) => w.writeInt16Native(value));

  /// Writes an unsigned 16-bit integer in host byte order at the cursor.
  MutableStream writeUInt16Native(int value) =>
      _writeWith((w) => w.writeUInt16Native(value));

  /// Writes a signed 32-bit integer in host byte order at the cursor.
  MutableStream writeInt32Native(int value) =>
      _writeWith((w) => w.writeInt32Native(value));

  /// Writes an unsigned 32-bit integer in host byte order at the cursor.
  MutableStream writeUInt32Native(int value) =>
      _writeWith((w) => w.writeUInt32Native(value));

  /// Writes a signed 64-bit integer in host byte order at the cursor.
  MutableStream writeInt64Native(Object value) =>
      _writeWith((w) => w.writeInt64Native(value));

  /// Writes an unsigned 64-bit integer in host byte order at the cursor.
  MutableStream writeUInt64Native(Object value) =>
      _writeWith((w) => w.writeUInt64Native(value));

  /// Writes a 32-bit float in host byte order at the cursor.
  MutableStream writeSingleNative(double value) =>
      _writeWith((w) => w.writeSingleNative(value));

  /// Writes a 64-bit float in host byte order at the cursor.
  MutableStream writeDoubleNative(double value) =>
      _writeWith((w) => w.writeDoubleNative(value));

  // -- reads -------------------------------------------------------------------

  /// Reads raw bytes at the cursor.
  Uint8List readBytes(int count) => _readWith((r) => r.readBytes(count));

  /// Reads exactly [count] bytes or throws [ScribeTruncatedInputError].
  Uint8List readBytesExact(int count) =>
      _readWith((r) => r.readBytesExact(count));

  /// Reads [count] bytes as a view.
  Uint8List readBytesMemory(int count) =>
      _readWith((r) => r.readBytesMemory(count));

  /// Reads exactly [count] bytes.
  Uint8List readFixedBytes(int count) =>
      _readWith((r) => r.readFixedBytes(count));

  /// Tries to read an unsigned 8-bit integer; returns null when too few
  /// bytes remain.
  int? tryReadUInt8() => _readWith((r) => r.tryReadUInt8());

  /// Tries to read raw bytes; returns null when too few bytes remain.
  Uint8List? tryReadBytes(int count) => _readWith((r) => r.tryReadBytes(count));

  /// Reads as many bytes as fit into [destination], returning the count.
  int readInto(Uint8List destination) => _readWith((r) => r.readInto(destination));

  /// Reads exactly `destination.length` bytes into [destination].
  void readExactly(Uint8List destination) =>
      _readWith<void>((r) => r.readExactly(destination));

  /// Reads an unsigned 8-bit integer (byte) at the cursor.
  int readUInt8() => _readWith((r) => r.readUInt8());

  /// Reads a signed 8-bit integer at the cursor.
  int readInt8() => _readWith((r) => r.readInt8());

  /// Reads a boolean at the cursor.
  bool readBoolean() => _readWith((r) => r.readBoolean());

  /// Reads a signed 16-bit integer at the cursor.
  int readInt16([Endian endian = Endian.little]) =>
      _readWith((r) => r.readInt16(endian));

  /// Reads an unsigned 16-bit integer at the cursor.
  int readUInt16([Endian endian = Endian.little]) =>
      _readWith((r) => r.readUInt16(endian));

  /// Reads a UTF-16 code unit (char) at the cursor.
  int readCharCodeUnit([Endian endian = Endian.little]) =>
      _readWith((r) => r.readCharCodeUnit(endian));

  /// Reads a signed 32-bit integer at the cursor.
  int readInt32([Endian endian = Endian.little]) =>
      _readWith((r) => r.readInt32(endian));

  /// Reads an unsigned 32-bit integer at the cursor.
  int readUInt32([Endian endian = Endian.little]) =>
      _readWith((r) => r.readUInt32(endian));

  /// Reads a signed 64-bit integer at the cursor.
  int readInt64([Endian endian = Endian.little]) =>
      _readWith((r) => r.readInt64(endian));

  /// Reads an unsigned 64-bit integer at the cursor.
  BigInt readUInt64([Endian endian = Endian.little]) =>
      _readWith((r) => r.readUInt64(endian));

  /// Reads a 32-bit float at the cursor.
  double readSingle([Endian endian = Endian.little]) =>
      _readWith((r) => r.readSingle(endian));

  /// Reads a 64-bit float at the cursor.
  double readDouble([Endian endian = Endian.little]) =>
      _readWith((r) => r.readDouble(endian));

  /// Reads a half-precision float at the cursor.
  double readFloat16([Endian endian = Endian.little]) =>
      _readWith((r) => r.readFloat16(endian));

  /// Reads a half-precision float at the cursor.
  double readHalf([Endian endian = Endian.little]) =>
      _readWith((r) => r.readHalf(endian));

  /// Reads an unsigned 24-bit integer at the cursor.
  int readUInt24([Endian endian = Endian.little]) =>
      _readWith((r) => r.readUInt24(endian));

  /// Reads a signed 24-bit integer at the cursor.
  int readInt24([Endian endian = Endian.little]) =>
      _readWith((r) => r.readInt24(endian));

  /// Reads an unsigned 48-bit integer at the cursor.
  BigInt readUInt48([Endian endian = Endian.little]) =>
      _readWith((r) => r.readUInt48(endian));

  /// Reads a signed 48-bit integer at the cursor.
  int readInt48([Endian endian = Endian.little]) =>
      _readWith((r) => r.readInt48(endian));

  /// Reads an unsigned LEB128 varint (VarUInt32) at the cursor.
  int readVarUInt32() => _readWith((r) => r.readVarUInt32());

  /// Reads a zigzag varint (VarInt32) at the cursor.
  int readVarInt32() => _readWith((r) => r.readVarInt32());

  /// Reads a seven-bit-encoded integer at the cursor.
  int readSevenBitEncodedInt() => _readWith((r) => r.readSevenBitEncodedInt());

  /// Reads a length prefix at the cursor.
  int readLengthPrefix(LengthPrefixName prefix,
          [Endian endian = Endian.little]) =>
      _readWith((r) => r.readLengthPrefix(prefix, endian));

  /// Validates [count] against the maximum array length cap.
  int checkLength(int count) => _readWith((r) => r.checkLength(count));

  /// Reads a GUID at the cursor.
  Object readGuid() => _readWith((r) => r.readGuid());

  /// Reads a decimal value at the cursor.
  Object readDecimal([Endian endian = Endian.little]) =>
      _readWith((r) => r.readDecimal(endian));

  /// Reads a datetime (UTC) at the cursor.
  DateTime readDateTime([Endian endian = Endian.little]) =>
      _readWith((r) => r.readDateTime(endian));

  /// Reads a UTC datetime at the cursor.
  DateTime readDateTimeUtc([Endian endian = Endian.little]) =>
      _readWith((r) => r.readDateTimeUtc(endian));

  /// Reads a timespan (in .NET ticks) at the cursor.
  int readTimeSpan([Endian endian = Endian.little]) =>
      _readWith((r) => r.readTimeSpan(endian));

  /// Reads a datetime-offset value at the cursor.
  Object readDateTimeOffset([Endian endian = Endian.little]) =>
      _readWith((r) => r.readDateTimeOffset(endian));

  /// Reads a U8-length-prefixed string at the cursor.
  String readStringU8() => _readWith((r) => r.readStringU8());

  /// Reads a U16-length-prefixed string at the cursor.
  String readStringU16([Endian endian = Endian.little]) =>
      _readWith((r) => r.readStringU16(endian));

  /// Reads a U32-length-prefixed string at the cursor.
  String readStringU32([Endian endian = Endian.little]) =>
      _readWith((r) => r.readStringU32(endian));

  /// Reads a signed 16-bit integer in big-endian byte order at the cursor.
  int readInt16BigEndian() => _readWith((r) => r.readInt16BigEndian());

  /// Reads a signed 16-bit integer in little-endian byte order at the cursor.
  int readInt16LittleEndian() => _readWith((r) => r.readInt16LittleEndian());

  /// Reads an unsigned 16-bit integer in big-endian byte order at the cursor.
  int readUInt16BigEndian() => _readWith((r) => r.readUInt16BigEndian());

  /// Reads an unsigned 16-bit integer in little-endian byte order at the cursor.
  int readUInt16LittleEndian() => _readWith((r) => r.readUInt16LittleEndian());

  /// Reads a signed 32-bit integer in big-endian byte order at the cursor.
  int readInt32BigEndian() => _readWith((r) => r.readInt32BigEndian());

  /// Reads a signed 32-bit integer in little-endian byte order at the cursor.
  int readInt32LittleEndian() => _readWith((r) => r.readInt32LittleEndian());

  /// Reads an unsigned 32-bit integer in big-endian byte order at the cursor.
  int readUInt32BigEndian() => _readWith((r) => r.readUInt32BigEndian());

  /// Reads an unsigned 32-bit integer in little-endian byte order at the cursor.
  int readUInt32LittleEndian() => _readWith((r) => r.readUInt32LittleEndian());

  /// Reads a signed 64-bit integer in big-endian byte order at the cursor.
  int readInt64BigEndian() => _readWith((r) => r.readInt64BigEndian());

  /// Reads a signed 64-bit integer in little-endian byte order at the cursor.
  int readInt64LittleEndian() => _readWith((r) => r.readInt64LittleEndian());

  /// Reads an unsigned 64-bit integer in big-endian byte order at the cursor.
  BigInt readUInt64BigEndian() => _readWith((r) => r.readUInt64BigEndian());

  /// Reads an unsigned 64-bit integer in little-endian byte order at the cursor.
  BigInt readUInt64LittleEndian() =>
      _readWith((r) => r.readUInt64LittleEndian());

  /// Reads a 32-bit float in big-endian byte order at the cursor.
  double readSingleBigEndian() => _readWith((r) => r.readSingleBigEndian());

  /// Reads a 32-bit float in little-endian byte order at the cursor.
  double readSingleLittleEndian() =>
      _readWith((r) => r.readSingleLittleEndian());

  /// Reads a 64-bit float in big-endian byte order at the cursor.
  double readDoubleBigEndian() => _readWith((r) => r.readDoubleBigEndian());

  /// Reads a 64-bit float in little-endian byte order at the cursor.
  double readDoubleLittleEndian() =>
      _readWith((r) => r.readDoubleLittleEndian());

  /// Reads a signed 16-bit integer in host byte order at the cursor.
  int readInt16Native() => _readWith((r) => r.readInt16Native());

  /// Reads an unsigned 16-bit integer in host byte order at the cursor.
  int readUInt16Native() => _readWith((r) => r.readUInt16Native());

  /// Reads a signed 32-bit integer in host byte order at the cursor.
  int readInt32Native() => _readWith((r) => r.readInt32Native());

  /// Reads an unsigned 32-bit integer in host byte order at the cursor.
  int readUInt32Native() => _readWith((r) => r.readUInt32Native());

  /// Reads a signed 64-bit integer in host byte order at the cursor.
  int readInt64Native() => _readWith((r) => r.readInt64Native());

  /// Reads an unsigned 64-bit integer in host byte order at the cursor.
  BigInt readUInt64Native() => _readWith((r) => r.readUInt64Native());

  /// Reads a 32-bit float in host byte order at the cursor.
  double readSingleNative() => _readWith((r) => r.readSingleNative());

  /// Reads a 64-bit float in host byte order at the cursor.
  double readDoubleNative() => _readWith((r) => r.readDoubleNative());
}

void _checkSlice(int offset, int count, int length) {
  if (offset < 0 || count < 0 || offset + count > length) {
    throw ScribeFormatError('Slice [$offset,${offset + count}) outside length $length.');
  }
}

/// A read-only stream over a private copy of the given bytes. Everything
/// readable is inherited from [WireReader]; this adds slice/clone/equals.
class ImmutableStream extends WireReader {
  /// Creates an immutable stream over a copy of [bytes].
  ImmutableStream(Iterable<int> bytes, [int? maxArrayLength])
      : super(Uint8List.fromList(bytes.toList()), maxArrayLength ?? defaultMaxArrayLength);

  /// A new immutable stream over a copy of bytes [offset, offset+count).
  ImmutableStream slice(int offset, int count) {
    _checkSlice(offset, count, length);
    return ImmutableStream(toBytes().sublist(offset, offset + count));
  }

  /// Copy with the cursor reset to 0.
  ImmutableStream clone() => ImmutableStream(toBytes());

  /// Byte-for-byte comparison against another stream or byte array.
  bool equals(Object other) {
    final Uint8List bytes;
    if (other is Uint8List) {
      bytes = other;
    } else if (other is MutableStream) {
      bytes = other.toBytes();
    } else if (other is ImmutableStream) {
      bytes = other.toBytes();
    } else {
      return false;
    }
    final mine = toBytes();
    if (bytes.length != mine.length) return false;
    for (var i = 0; i < mine.length; i++) {
      if (mine[i] != bytes[i]) return false;
    }
    return true;
  }
}

/// Factory/builder for streams. The `withContext(...).build...()` form
/// is consume-once: building takes the context, so a second build
/// starts empty (mutable) or throws [ContextNullError] (immutable).
class StreamBuilder {
  Uint8List? _context;

  /// A new builder.
  static StreamBuilder getInstance() => StreamBuilder();

  /// A fresh empty mutable stream.
  static MutableStream createMutable([Iterable<int>? initial]) =>
      MutableStream(initial);

  /// A read-only stream over a copy of [bytes].
  static ImmutableStream createImmutable(Iterable<int> bytes) =>
      ImmutableStream(bytes);

  /// Sets the initial bytes for the next build; returns this builder.
  StreamBuilder withContext(Iterable<int> context) {
    _context = Uint8List.fromList(context.toList());
    return this;
  }

  /// Builds a mutable stream over the context bytes (consumes them),
  /// or an empty one.
  MutableStream buildMutableStream() {
    final context = _context;
    _context = null;
    return context == null ? MutableStream() : MutableStream(context);
  }

  /// Builds an immutable stream over the context bytes (consumes
  /// them). Throws when no context was set.
  ImmutableStream buildImmutableStream() {
    final context = _context;
    if (context == null) {
      throw const ContextNullError(
          'IImmutableStream requires initial Context of Uint8Array to be provided.');
    }
    _context = null;
    return ImmutableStream(context);
  }
}

/// Creates an empty (or pre-filled) mutable stream.
MutableStream createMutableStream([Iterable<int>? initial]) =>
    MutableStream(initial);

/// Creates a read-only stream over a copy of [bytes].
ImmutableStream createImmutableStream(Iterable<int> bytes) =>
    ImmutableStream(bytes);

/// Creates a stream builder.
StreamBuilder createStreamBuilder() => StreamBuilder();
