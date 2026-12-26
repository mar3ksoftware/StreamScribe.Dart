// BitPack: carve small flag/value fields out of packed integers and
// pack them back — the Dart analogue of .NET's static `BitPack` class.
// Bit 0 is the least significant bit of the unit; fields pack
// least-significant-first. The `32` helpers operate on a 32-bit unit
// (returned unsigned), the `64` helpers on a [BigInt] unit. Every
// method validates arguments and throws [ScribeFormatError] on misuse.

import 'errors.dart';

/// Mask (32-bit) with the lowest [count] bits set. Count must be 0..32.
int maskUInt32(int count) {
  if (count < 0 || count > 32) {
    throw ScribeFormatError('Count must be in 0..32, got $count.');
  }
  return count >= 32 ? 0xffffffff : (1 << count) - 1;
}

/// Mask (64-bit) with the lowest [count] bits set. Count must be 0..64.
BigInt maskUInt64(int count) {
  if (count < 0 || count > 64) {
    throw ScribeFormatError('Count must be in 0..64, got $count.');
  }
  return count >= 64 ? (BigInt.one << 64) - BigInt.one : (BigInt.one << count) - BigInt.one;
}

void _checkRange(int unitBits, int offset, int count) {
  if (offset < 0 || offset > unitBits - 1) {
    throw ScribeFormatError('Offset must be in 0..${unitBits - 1}, got $offset.');
  }
  if (count < 1 || offset + count > unitBits) {
    throw ScribeFormatError(
        'Count must be >= 1 with offset + count <= $unitBits, got $count.');
  }
}

void _checkFits32(int field, int count) {
  if ((field & 0xffffffff) & ~maskUInt32(count) != 0) {
    throw ScribeFormatError('Value does not fit in $count bits.');
  }
}

void _checkFits64(BigInt field, int count) {
  if ((field & ~maskUInt64(count)) != BigInt.zero) {
    throw ScribeFormatError('Value does not fit in $count bits.');
  }
}

void _checkSignedFits(BigInt field, int count) {
  if (count >= 64) return;
  final min = -(BigInt.one << (count - 1));
  final max = (BigInt.one << (count - 1)) - BigInt.one;
  if (field < min || field > max) {
    throw ScribeFormatError(
        'Value does not fit in the signed $count-bit range [$min, $max].');
  }
}

/// Extracts [count] bits at [offset] from a 32-bit value, right-aligned.
int getBits(int raw, int offset, int count) {
  _checkRange(32, offset, count);
  return ((raw & 0xffffffff) >> offset) & maskUInt32(count);
}

/// Extracts [count] bits at [offset] from a 64-bit value, right-aligned.
BigInt getBits64(BigInt raw, int offset, int count) {
  _checkRange(64, offset, count);
  return (raw >> offset) & maskUInt64(count);
}

/// Replaces [count] bits at [offset] in a 32-bit value; [field] must fit.
int setBits(int raw, int offset, int count, int field) {
  _checkRange(32, offset, count);
  _checkFits32(field, count);
  final mask = maskUInt32(count) << offset;
  return (((raw & 0xffffffff) & ~mask) | ((field << offset) & mask)) & 0xffffffff;
}

/// Replaces [count] bits at [offset] in a 64-bit value; [field] must fit.
BigInt setBits64(BigInt raw, int offset, int count, BigInt field) {
  _checkRange(64, offset, count);
  _checkFits64(field, count);
  final mask = maskUInt64(count) << offset;
  return (raw & ~mask) | ((field << offset) & mask);
}

/// Extracts a signed (two's complement, sign-extended) field from a
/// 32-bit value.
int getSignedBits(int raw, int offset, int count) {
  _checkRange(32, offset, count);
  var field = ((raw & 0xffffffff) >> offset) & maskUInt32(count);
  if (count < 32 && (field & (1 << (count - 1))) != 0) {
    field |= ~maskUInt32(count);
  }
  // Reinterpret as a signed 32-bit value.
  field &= 0xffffffff;
  return field >= 0x80000000 ? field - 0x100000000 : field;
}

/// Extracts a signed (two's complement, sign-extended) field from a
/// 64-bit value.
BigInt getSignedBits64(BigInt raw, int offset, int count) {
  _checkRange(64, offset, count);
  var field = (raw >> offset) & maskUInt64(count);
  if (count < 64 && (field & (BigInt.one << (count - 1))) != BigInt.zero) {
    field |= ~maskUInt64(count);
  }
  return field;
}

/// Replaces a signed field in a 32-bit value; [field] must fit the
/// signed range.
int setSignedBits(int raw, int offset, int count, int field) {
  _checkRange(32, offset, count);
  _checkSignedFits(BigInt.from(field), count);
  final mask = maskUInt32(count) << offset;
  return (((raw & 0xffffffff) & ~mask) |
          (((field & maskUInt32(count)) << offset) & mask)) &
      0xffffffff;
}

/// Replaces a signed field in a 64-bit value; [field] must fit the
/// signed range.
BigInt setSignedBits64(BigInt raw, int offset, int count, BigInt field) {
  _checkRange(64, offset, count);
  _checkSignedFits(field, count);
  final mask = maskUInt64(count) << offset;
  return (raw & ~mask) | (((field & maskUInt64(count)) << offset) & mask);
}

/// Packs consecutive unsigned fields into a 32-bit value, first field
/// at bit 0. Each field is a (value, width) pair.
int packUInt32(List<(int, int)> fields) {
  var packed = 0;
  var offset = 0;
  for (final (value, width) in fields) {
    if (width < 0 || offset + width > 32) {
      throw ScribeFormatError(
          'Field width $width at offset $offset exceeds the 32-bit unit.');
    }
    _checkFits32(value, width);
    packed |= (value << offset) & 0xffffffff;
    offset += width;
  }
  return packed & 0xffffffff;
}

/// Packs consecutive unsigned fields into a 64-bit value, first field
/// at bit 0. Each field is a (value, width) pair.
BigInt packUInt64(List<(BigInt, int)> fields) {
  var packed = BigInt.zero;
  var offset = 0;
  for (final (value, width) in fields) {
    if (width < 0 || offset + width > 64) {
      throw ScribeFormatError(
          'Field width $width at offset $offset exceeds the 64-bit unit.');
    }
    _checkFits64(value, width);
    packed |= value << offset;
    offset += width;
  }
  return packed;
}

/// Unpacks consecutive unsigned fields from a 32-bit value, first
/// width at bit 0.
List<int> unpackUInt32(int raw, List<int> widths) {
  final values = <int>[];
  var offset = 0;
  for (final width in widths) {
    if (width < 0 || offset + width > 32) {
      throw ScribeFormatError(
          'Field width $width at offset $offset exceeds the 32-bit unit.');
    }
    values.add(width == 0 ? 0 : getBits(raw, offset, width) & maskUInt32(width));
    offset += width;
  }
  return values;
}

/// Unpacks consecutive unsigned fields from a 64-bit value, first
/// width at bit 0.
List<BigInt> unpackUInt64(BigInt raw, List<int> widths) {
  final values = <BigInt>[];
  var offset = 0;
  for (final width in widths) {
    if (width < 0 || offset + width > 64) {
      throw ScribeFormatError(
          'Field width $width at offset $offset exceeds the 64-bit unit.');
    }
    values.add(width == 0 ? BigInt.zero : getBits64(raw, offset, width));
    offset += width;
  }
  return values;
}
