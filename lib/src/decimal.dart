// .NET decimal (WIRE-SPEC section 2): four int32 words from
// decimal.GetBits - 96-bit mantissa plus sign/scale flags.

import 'errors.dart';

/// A .NET decimal value: ±mantissa × 10^-scale with a 96-bit mantissa.
/// This is the runtime value type for `decimal` members (the binary
/// codec also accepts decimal strings and integers on write).
class ScribeDecimal {
  /// Creates a decimal from mantissa/scale/sign parts.
  const ScribeDecimal(this.mantissa, this.scale, this.negative);

  /// The decimal zero.
  static final ScribeDecimal zero = ScribeDecimal(BigInt.zero, 0, false);

  /// 96-bit unsigned mantissa.
  final BigInt mantissa;

  /// Scale 0..28.
  final int scale;

  /// True when negative.
  final bool negative;

  /// The four .NET GetBits int32 words.
  List<int> toWords() => scribeDecimalToBits(this);

  /// Parses an exact decimal string (no exponents).
  factory ScribeDecimal.parse(String text) {
    final words = decimalToBits(text);
    return scribeDecimalFromBits(words);
  }

  @override
  String toString() => decimalFromBits(toWords());

  @override
  bool operator ==(Object other) =>
      other is ScribeDecimal &&
      other.mantissa == mantissa &&
      other.scale == scale &&
      other.negative == negative;

  @override
  int get hashCode => Object.hash(mantissa, scale, negative);
}

/// Formats .NET decimal bits (lo, mid, hi, flags as int32 words) as an
/// exact decimal string. Flags: bit 31 = sign, bits 16-23 = scale (0-28).
String decimalFromBits(List<int> words) {
  if (words.length != 4) throw const ScribeFormatError('Decimal needs 4 words.');
  final lo = words[0];
  final mid = words[1];
  final hi = words[2];
  final flags = words[3];
  final mantissa = (BigInt.from(hi & 0xffffffff) << 64) |
      (BigInt.from(mid & 0xffffffff) << 32) |
      BigInt.from(lo & 0xffffffff);
  final scale = (flags >>> 16) & 0xff;
  var digits = mantissa.toString();
  if (scale > 0) {
    if (digits.length <= scale) {
      digits = '0' * (scale - digits.length + 1) + digits;
    }
    digits =
        '${digits.substring(0, digits.length - scale)}.${digits.substring(digits.length - scale)}';
  }
  return '${(flags & 0x80000000) != 0 ? '-' : ''}$digits';
}

/// Parses an exact decimal string to .NET decimal bits (int32 words).
/// Exponents are rejected.
List<int> decimalToBits(String text) {
  final match = RegExp(r'^(-?)(\d+)(?:\.(\d+))?$').firstMatch(text.trim());
  if (match == null) throw ScribeFormatError('Invalid decimal string: $text');
  final frac = match.group(3) ?? '';
  if (frac.length > 28) {
    throw ScribeFormatError('Decimal scale ${frac.length} exceeds 28: $text');
  }
  final mantissa = BigInt.parse(match.group(2)! + frac);
  if (mantissa > (BigInt.one << 96) - BigInt.one) {
    throw ScribeFormatError('Decimal mantissa overflows 96 bits: $text');
  }
  int at(int shift) =>
      ((mantissa >> shift) & BigInt.from(0xffffffff)).toInt() | 0;
  final flags =
      (((match.group(1) == '-' ? 1 : 0) << 31) | (frac.length << 16)) | 0;
  return [at(0), at(32), at(64), flags];
}

/// Builds a [ScribeDecimal] from .NET decimal bits.
ScribeDecimal scribeDecimalFromBits(List<int> words) {
  if (words.length != 4) throw const ScribeFormatError('Decimal needs 4 words.');
  final mantissa = (BigInt.from(words[2] & 0xffffffff) << 64) |
      (BigInt.from(words[1] & 0xffffffff) << 32) |
      BigInt.from(words[0] & 0xffffffff);
  return ScribeDecimal(
      mantissa, (words[3] >>> 16) & 0xff, (words[3] & 0x80000000) != 0);
}

/// Converts a [ScribeDecimal] to .NET decimal bits.
List<int> scribeDecimalToBits(ScribeDecimal value) {
  int at(int shift) =>
      ((value.mantissa >> shift) & BigInt.from(0xffffffff)).toInt() | 0;
  final flags =
      (((value.negative ? 1 : 0) << 31) | (value.scale << 16)) | 0;
  return [at(0), at(32), at(64), flags];
}
