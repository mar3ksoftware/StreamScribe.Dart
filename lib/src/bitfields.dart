// Bit-packed field groups (WIRE-SPEC section 6): members sharing one
// order pack into a single 8/16/32/64-bit unit at their offsets.

import 'errors.dart';
import 'primitives.dart';
import 'reader.dart';
import 'types.dart';
import 'writer.dart';

/// Packs a group of same-order bit fields into one 8/16/32/64-bit unit
/// and writes it, range-checking each member.
void writeBitGroup(WireWriter writer, List<FieldDef> group,
    Map<String, Object?> value, ModelDef model) {
  final endian = resolveEndian(group[0], model);
  var maxEnd = 0;
  for (final f in group) {
    final end = (f.bitOffset ?? 0) + (f.bitWidth ?? 0);
    if (end > maxEnd) maxEnd = end;
  }
  final unitBits = maxEnd <= 8 ? 8 : maxEnd <= 16 ? 16 : maxEnd <= 32 ? 32 : 64;
  var unit = BigInt.zero;
  for (final field in group) {
    final width = field.bitWidth ?? 0;
    final offset = field.bitOffset ?? 0;
    BigInt raw;
    if (field.type == 'bool') {
      raw = value[field.name] == true ? BigInt.one : BigInt.zero;
    } else {
      final scalar = underlyingOf(field);
      raw = toBigIntField(value[field.name], field.name);
      if (isSignedScalar(scalar)) {
        final min = -(BigInt.one << (width - 1));
        final max = (BigInt.one << (width - 1)) - BigInt.one;
        if (raw < min || raw > max) {
          throw ScribeFormatError(
              "Bit field '${field.name}' value $raw does not fit in $width signed bit(s).");
        }
      } else {
        final max = (BigInt.one << width) - BigInt.one;
        if (raw < BigInt.zero || raw > max) {
          throw ScribeFormatError(
              "Bit field '${field.name}' value $raw does not fit in $width unsigned bit(s).");
        }
      }
    }
    unit |= ((raw & ((BigInt.one << width) - BigInt.one)) << offset);
  }
  switch (unitBits) {
    case 8:
      writer.writeUInt8(unit.toInt());
      return;
    case 16:
      writer.writeUInt16(unit.toInt(), endian);
      return;
    case 32:
      writer.writeUInt32(unit.toInt(), endian);
      return;
    default:
      writer.writeUInt64(unit, endian);
      return;
  }
}

/// Reads one packed bit-field unit and distributes its members into
/// [obj], sign-extending signed members.
void readBitGroup(WireReader reader, List<FieldDef> group, ModelDef model,
    Map<String, Object?> obj) {
  final endian = resolveEndian(group[0], model);
  var maxEnd = 0;
  for (final f in group) {
    final end = (f.bitOffset ?? 0) + (f.bitWidth ?? 0);
    if (end > maxEnd) maxEnd = end;
  }
  final unitBits = maxEnd <= 8 ? 8 : maxEnd <= 16 ? 16 : maxEnd <= 32 ? 32 : 64;
  final BigInt unit;
  switch (unitBits) {
    case 8:
      unit = BigInt.from(reader.readUInt8());
      break;
    case 16:
      unit = BigInt.from(reader.readUInt16(endian));
      break;
    case 32:
      unit = BigInt.from(reader.readUInt32(endian));
      break;
    default:
      unit = reader.readUInt64(endian);
      break;
  }
  for (final field in group) {
    final width = field.bitWidth ?? 0;
    final offset = field.bitOffset ?? 0;
    var raw = (unit >> offset) & ((BigInt.one << width) - BigInt.one);
    final scalar = underlyingOf(field);
    if (field.type != 'bool' &&
        isSignedScalar(scalar) &&
        width >= 1 &&
        raw >= (BigInt.one << (width - 1))) {
      raw -= BigInt.one << width;
    }
    if (field.type == 'bool') {
      obj[field.name] = raw != BigInt.zero;
    } else if (scalar == 'uint64') {
      obj[field.name] = raw;
    } else {
      obj[field.name] = raw.toInt();
    }
  }
}

/// Validates a bit-field member's offset/width and option combination.
void validateBitField(FieldDef field, String modelName) {
  final width = field.bitWidth ?? 0;
  final offset = field.bitOffset ?? 0;
  if (width < 1 || offset < 0 || offset + width > 64) {
    throw ScribeFormatError(
        "Bit field '${field.name}' in model '$modelName' has invalid offset/width ($offset+$width).");
  }
  if (field.type == 'bool' && width != 1) {
    throw ScribeFormatError(
        "Bit field '${field.name}' in model '$modelName': bool bit fields are exactly 1 bit.");
  }
  if (field.optional ||
      field.countFrom != null ||
      field.when != null ||
      (field.padAfter ?? 0) != 0) {
    throw ScribeFormatError(
        "Bit field '${field.name}' in model '$modelName' takes no optional/CountFrom/When/PadAfter options.");
  }
}
