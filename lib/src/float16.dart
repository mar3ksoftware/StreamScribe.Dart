// Half-precision floats (IEEE-754 binary16, WIRE-SPEC section 2).

import 'dart:math' as math;
import 'dart:typed_data';

/// Decodes one IEEE-754 binary16 value from its 16 bits.
double float16FromBits(int bits) {
  final sign = (bits & 0x8000) != 0 ? -1.0 : 1.0;
  final exp = (bits >> 10) & 0x1f;
  final frac = bits & 0x3ff;
  if (exp == 0) return sign * (frac / 1024) * math.pow(2, -14); // subnormal (also signed zero)
  if (exp == 0x1f) return frac == 0 ? sign * double.infinity : double.nan;
  return sign * (1 + frac / 1024) * math.pow(2, exp - 15);
}

final ByteData _f32Scratch = ByteData(4);

/// Encodes a number as IEEE-754 binary16 bits (round-to-nearest-even).
int float16ToBits(double value) {
  if (value.isNaN) return 0x7e00;
  _f32Scratch.setFloat32(0, value, Endian.little);
  final bits32 = _f32Scratch.getUint32(0, Endian.little);
  final sign = (bits32 >> 16) & 0x8000;
  var exp = (bits32 >> 23) & 0xff;
  var frac = bits32 & 0x7fffff;
  if (exp == 0xff) return sign | 0x7c00 | (frac != 0 ? 0x0200 : 0);
  exp += 15 - 127;
  if (exp >= 31) return sign | 0x7c00;
  if (exp <= 0) {
    if (exp < -10) return sign;
    frac |= 0x800000;
    final shift = 14 - exp;
    final half = 1 << (shift - 1);
    var target = frac >> shift;
    final remainder = frac & ((1 << shift) - 1);
    if (remainder > half || (remainder == half && (target & 1) == 1)) target++;
    return sign | target;
  }
  const half = 0x1000;
  final remainder = frac & 0x1fff;
  var h = sign | (exp << 10) | (frac >> 13);
  if (remainder > half || (remainder == half && (h & 1) == 1)) h++;
  return h & 0xffff;
}
