// Scalar (fixed-width and formatted-integer) member codecs, including
// ScribeFormat handling (WIRE-SPEC sections 2-3) and CLR-style defaults
// for absent conditional/optional members.

import 'dart:typed_data' hide Endian;

import 'decimal.dart';
import 'errors.dart';
import 'guid.dart';
import 'reader.dart';
import 'times.dart';
import 'types.dart';
import 'writer.dart';

/// Coerces an [int]/[BigInt]/integral double field value to a Dart
/// [int], throwing [ScribeFormatError] otherwise.
int toNumberValue(Object? value, String label) {
  if (value is int) return value;
  if (value is BigInt) {
    if (value > BigInt.from(9007199254740991) ||
        value < BigInt.from(-9007199254740991)) {
      // Dart ints are 64-bit; allow the full signed range here rather
      // than the JavaScript safe range (the writer range-checks).
      if (value > BigInt.from(9223372036854775807) ||
          value < -(BigInt.one << 63)) {
        throw ScribeFormatError(
            '$label value $value exceeds the safe integer range for this encoding.');
      }
    }
    return value.toInt();
  }
  if (value is double && value.isFinite && value == value.truncateToDouble()) {
    return value.toInt();
  }
  throw ScribeFormatError(
      '$label expects a number value, got ${value.runtimeType}.');
}

/// Validates that a 64-bit field value is integral and returns it as a
/// [BigInt]-compatible value ([int] or [BigInt]).
Object toBigValue(Object? value, String label) {
  if (value is BigInt) return value;
  if (value is int) return value;
  if (value is double &&
      value.isFinite &&
      value == value.truncateToDouble()) {
    return value.toInt();
  }
  throw ScribeFormatError(
      '$label expects a number or bigint value, got ${value.runtimeType}.');
}

const Set<String> _signedScalars = {'sbyte', 'int16', 'int32', 'int64'};

/// Whether a scalar type name is one of the signed integer kinds.
bool isSignedScalar(String type) => _signedScalars.contains(type);

/// Whether a scalar type name is an integral kind (the only kinds that
/// accept an integer `format`).
bool isIntegralScalar(String type) =>
    type == 'byte' ||
    type == 'sbyte' ||
    type == 'int16' ||
    type == 'uint16' ||
    type == 'int32' ||
    type == 'uint32' ||
    type == 'int64' ||
    type == 'uint64';

/// The scalar kind a type encodes as (the enum underlying kind for enum
/// types).
String underlyingOf(TypeOptions t) =>
    t.type == 'enum' ? (t.enumType?.underlying ?? 'int32') : t.type;

double _toDouble(Object? value, String label) {
  if (value is num) return value.toDouble();
  if (value is BigInt) return value.toDouble();
  throw ScribeFormatError('$label expects a number value.');
}

/// Writes one scalar (or formatted-integer) value according to its type
/// options.
void writePrimitive(
    WireWriter writer, TypeOptions t, Object? value, Endian endian) {
  final scalar = underlyingOf(t);
  final format = t.format ?? IntFormat.defaultFormat;
  final label = 'member of type $scalar';

  if (format != IntFormat.defaultFormat) {
    if (!isIntegralScalar(scalar)) {
      throw ScribeFormatError(
          "Format '${format.name}' is only valid on integral members, not '$scalar'.");
    }
    final num = toNumberValue(value, label);
    switch (format) {
      case IntFormat.uint24:
        writer.writeUInt24(num, endian);
        return;
      case IntFormat.int24:
        writer.writeInt24(num, endian);
        return;
      case IntFormat.uint48:
        writer.writeUInt48(toBigValue(value, label), endian);
        return;
      case IntFormat.int48:
        writer.writeInt48(toBigValue(value, label), endian);
        return;
      case IntFormat.varUInt32:
        if (num < 0) {
          throw ScribeFormatError(
              'VarUInt32 $label cannot be negative ($num).');
        }
        writer.writeVarUInt32(num);
        return;
      case IntFormat.varInt32:
        writer.writeVarInt32(num);
        return;
      case IntFormat.sevenBit:
        writer.writeSevenBitEncodedInt(num);
        return;
      case IntFormat.defaultFormat:
        break;
    }
  }

  switch (scalar) {
    case 'bool':
      writer.writeBoolean(value == true);
      return;
    case 'byte':
      writer.writeUInt8(toNumberValue(value, label));
      return;
    case 'sbyte':
      writer.writeUInt8(toNumberValue(value, label) & 0xff);
      return;
    case 'int16':
      writer.writeInt16(toNumberValue(value, label), endian);
      return;
    case 'uint16':
      writer.writeUInt16(toNumberValue(value, label), endian);
      return;
    case 'char':
      final int unit;
      if (value is String && value.isNotEmpty) {
        unit = value.codeUnitAt(0);
      } else {
        unit = toNumberValue(value, label) & 0xffff;
      }
      writer.writeCharCodeUnit(unit, endian);
      return;
    case 'int32':
      writer.writeInt32(toNumberValue(value, label), endian);
      return;
    case 'uint32':
      writer.writeUInt32(toNumberValue(value, label), endian);
      return;
    case 'int64':
      writer.writeInt64(toBigValue(value, label), endian);
      return;
    case 'uint64':
      writer.writeUInt64(toBigValue(value, label), endian);
      return;
    case 'float16':
      writer.writeFloat16(_toDouble(value, label), endian);
      return;
    case 'float32':
      writer.writeSingle(_toDouble(value, label), endian);
      return;
    case 'float64':
      writer.writeDouble(_toDouble(value, label), endian);
      return;
    case 'guid':
      writer.writeGuid(value is ScribeGuid ? value : value.toString());
      return;
    case 'datetime':
      final int ms;
      if (value is DateTime) {
        ms = value.millisecondsSinceEpoch;
      } else if (value is num) {
        ms = value.toInt();
      } else {
        throw ScribeFormatError(
            'datetime expects a DateTime (or Unix-ms number), got $value.');
      }
      writer.writeInt64(ms, endian);
      return;
    case 'timespan':
      writer.writeTimeSpan(toBigValue(value, label), endian);
      return;
    case 'datetimeoffset':
      if (value is ScribeDateTimeOffset) {
        writer.writeDateTimeOffset(value, endian);
        return;
      }
      if (value is Map) {
        final ticks = value['ticks'];
        final offsetMinutes = value['offsetMinutes'];
        if (ticks is Object && offsetMinutes is int) {
          writer.writeDateTimeOffset(
              ScribeDateTimeOffset(
                  ticks: bigIntValue(ticks, label).toInt(),
                  offsetMinutes: offsetMinutes),
              endian);
          return;
        }
      }
      throw const ScribeFormatError(
          'datetimeoffset expects a ScribeDateTimeOffset.');
    case 'decimal':
      writer.writeDecimal(value is ScribeDecimal ? value : value.toString(), endian);
      return;
    default:
      throw ScribeFormatError("Unsupported scalar type '$scalar'.");
  }
}

/// Reads one scalar (or formatted-integer) value written by
/// [writePrimitive].
Object? readPrimitive(WireReader reader, TypeOptions t, Endian endian) {
  final scalar = underlyingOf(t);
  final format = t.format ?? IntFormat.defaultFormat;

  if (format != IntFormat.defaultFormat) {
    if (!isIntegralScalar(scalar)) {
      throw ScribeFormatError(
          "Format '${format.name}' is only valid on integral members, not '$scalar'.");
    }
    switch (format) {
      case IntFormat.uint24:
        return reader.readUInt24(endian);
      case IntFormat.int24:
        return reader.readInt24(endian);
      case IntFormat.uint48:
        return reader.readUInt48(endian);
      case IntFormat.int48:
        return reader.readInt48(endian);
      case IntFormat.varUInt32:
        return reader.readVarUInt32();
      case IntFormat.varInt32:
        return reader.readVarInt32();
      case IntFormat.sevenBit:
        return reader.readSevenBitEncodedInt();
      case IntFormat.defaultFormat:
        break;
    }
  }

  switch (scalar) {
    case 'bool':
      return reader.readBoolean();
    case 'byte':
      return reader.readUInt8();
    case 'sbyte':
      return reader.readInt8();
    case 'int16':
      return reader.readInt16(endian);
    case 'uint16':
      return reader.readUInt16(endian);
    case 'char':
      return String.fromCharCode(reader.readCharCodeUnit(endian));
    case 'int32':
      return reader.readInt32(endian);
    case 'uint32':
      return reader.readUInt32(endian);
    case 'int64':
      return reader.readInt64(endian);
    case 'uint64':
      return reader.readUInt64(endian);
    case 'float16':
      return reader.readFloat16(endian);
    case 'float32':
      return reader.readSingle(endian);
    case 'float64':
      return reader.readDouble(endian);
    case 'guid':
      return reader.readGuid();
    case 'datetime':
      return reader.readDateTime(endian);
    case 'timespan':
      return reader.readTimeSpan(endian);
    case 'datetimeoffset':
      return reader.readDateTimeOffset(endian);
    case 'decimal':
      return reader.readDecimal(endian);
    default:
      throw ScribeFormatError("Unsupported scalar type '$scalar'.");
  }
}

/// The CLR-style default for a member type, used for absent `when`-gated
/// and trailing optional members.
Object? defaultValueFor(TypeOptions t) {
  switch (t.type) {
    case 'bool':
      return false;
    case 'byte':
    case 'sbyte':
    case 'int16':
    case 'uint16':
    case 'int32':
    case 'uint32':
    case 'int64':
    case 'float16':
    case 'float32':
    case 'float64':
      return 0;
    case 'uint64':
    case 'timespan':
      return t.type == 'uint64' ? BigInt.zero : 0;
    case 'char':
      return '\x00';
    case 'guid':
      return ScribeGuid.zero;
    case 'datetime':
      return DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    case 'datetimeoffset':
      return ScribeDateTimeOffset.zero;
    case 'decimal':
      return ScribeDecimal.zero;
    case 'string':
      return '';
    case 'bytes':
      return Uint8List(0);
    case 'array':
      return <Object?>[];
    case 'enum':
      final u = t.enumType?.underlying;
      return u == 'uint64' ? BigInt.zero : 0;
    default:
      return t.type == 'custom' ? null : null;
  }
}

/// Coerces a bit-field value to [BigInt], throwing [ScribeFormatError]
/// for non-integer values.
BigInt toBigIntField(Object? value, String label) {
  if (value is BigInt) return value;
  if (value is int) return BigInt.from(value);
  throw ScribeFormatError(
      "Bit field '$label' expects an integer value, got $value.");
}
