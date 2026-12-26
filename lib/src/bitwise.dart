// Width-specific bitwise helpers — the Dart analogue of .NET's
// UInt8/Int8/UInt16/... BitwiseExtensions classes. Each helper
// dispatches on the input kind: pass a [BigInt] for 64-bit behaviour,
// an [int] for 32-bit behaviour. Unlike BitPack these validate only
// the bit position.
//
// .NET's ClearFlag takes a `ref` parameter and mutates in place; Dart
// has no by-reference integers, so [clearFlag] returns the new value —
// assign the result: `value = clearFlag(value, flag)`.

import 'errors.dart';

void _assertPosition(int position, int bits) {
  if (position < 0 || position > bits - 1) {
    throw ScribeFormatError(
        'Bit position $position is out of range (0..${bits - 1}).');
  }
}

int _mask32(int amount) => amount >= 32 ? -1 : (1 << amount) - 1;

BigInt _mask64(int amount) =>
    amount >= 64 ? (BigInt.one << 64) - BigInt.one : (BigInt.one << amount) - BigInt.one;

/// Returns [value] with the bit at [position] cleared.
dynamic clearBit(Object value, int position) {
  if (value is BigInt) {
    _assertPosition(position, 64);
    return value & ~(BigInt.one << position);
  }
  _assertPosition(position, 32);
  return (value as int) & ~(1 << position);
}

/// Returns [value] with the bit at [position] set.
dynamic setBit(Object value, int position) {
  if (value is BigInt) {
    _assertPosition(position, 64);
    return value | (BigInt.one << position);
  }
  _assertPosition(position, 32);
  return (value as int) | (1 << position);
}

/// True when the bit at [position] is set in [value].
bool isBitSet(Object value, int position) {
  if (value is BigInt) {
    _assertPosition(position, 64);
    return (value & (BigInt.one << position)) != BigInt.zero;
  }
  _assertPosition(position, 32);
  return ((value as int) & (1 << position)) != 0;
}

/// Extracts [amount] bits starting at [position], right-aligned.
dynamic extractValue(Object value, int position, int amount) {
  if (value is BigInt) {
    _assertPosition(position, 64);
    return (value >> position) & _mask64(amount);
  }
  _assertPosition(position, 32);
  return ((value as int) >> position) & _mask32(amount);
}

/// Inserts [field] at [position] (bits outside the field are preserved).
dynamic insertValue(Object value, int position, Object field) {
  if (value is BigInt) {
    _assertPosition(position, 64);
    return value | ((field as BigInt) << position);
  }
  _assertPosition(position, 32);
  return (value as int) | ((field as int) << position);
}

/// True when every flag bit in [flag] is set in [value].
bool hasFlag(Object value, Object flag) {
  if (value is BigInt || flag is BigInt) {
    final v = value is BigInt ? value : BigInt.from(value as int);
    final f = flag is BigInt ? flag : BigInt.from(flag as int);
    return (v & f) == f;
  }
  return ((value as int) & (flag as int)) == flag;
}

/// Returns [value] with all bits of [flag] set.
dynamic setFlag(Object value, Object flag) {
  if (value is BigInt || flag is BigInt) {
    final v = value is BigInt ? value : BigInt.from(value as int);
    final f = flag is BigInt ? flag : BigInt.from(flag as int);
    return v | f;
  }
  return (value as int) | (flag as int);
}

/// Returns [value] with all bits of [flag] cleared (assign the result;
/// Dart has no `ref`).
dynamic clearFlag(Object value, Object flag) {
  if (value is BigInt || flag is BigInt) {
    final v = value is BigInt ? value : BigInt.from(value as int);
    final f = flag is BigInt ? flag : BigInt.from(flag as int);
    return v & ~f;
  }
  return (value as int) & ~(flag as int);
}

/// True when no flag bit in [flag] is set in [value] (convenience
/// inverse of [hasFlag]).
bool hasNoFlag(Object value, Object flag) {
  if (value is BigInt || flag is BigInt) {
    final v = value is BigInt ? value : BigInt.from(value as int);
    final f = flag is BigInt ? flag : BigInt.from(flag as int);
    return (v & f) == BigInt.zero;
  }
  return ((value as int) & (flag as int)) == 0;
}
