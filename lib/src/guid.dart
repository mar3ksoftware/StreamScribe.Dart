// Guids in .NET Guid.ToByteArray order (WIRE-SPEC section 2).

import 'dart:typed_data';

import 'bytes.dart';
import 'errors.dart';

final RegExp _guidRe = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$');

/// A GUID value, stored as the 16 .NET wire bytes (first three groups
/// little-endian). Parses and formats the canonical string form.
class ScribeGuid {
  /// Creates a guid from its 16 wire bytes.
  ScribeGuid(this.bytes) {
    if (bytes.length != 16) {
      throw ScribeFormatError('Guid needs 16 bytes, got ${bytes.length}.');
    }
  }

  /// Parses a canonical Guid string ("xxxxxxxx-xxxx-...").
  factory ScribeGuid.parse(String guid) =>
      ScribeGuid(guidToBytes(guid));

  /// The zero guid.
  static final ScribeGuid zero = ScribeGuid(Uint8List(16));

  /// The 16 wire-order bytes.
  final Uint8List bytes;

  @override
  String toString() => guidFromBytes(bytes);

  @override
  bool operator ==(Object other) =>
      other is ScribeGuid && bytesToHex(bytes) == bytesToHex(other.bytes);

  @override
  int get hashCode => bytesToHex(bytes).hashCode;
}

/// Parses a canonical Guid string into the 16 .NET wire bytes.
Uint8List guidToBytes(String guid) {
  if (!_guidRe.hasMatch(guid)) {
    throw ScribeFormatError('Invalid Guid string: $guid');
  }
  final hex = guid.replaceAll('-', '').toLowerCase();
  final out = Uint8List(16);
  void put(int hexIndex, int byteIndex) {
    out[byteIndex] = int.parse(hex.substring(hexIndex, hexIndex + 2), radix: 16);
  }

  // .NET stores the first three groups little-endian, the rest as-is.
  put(0, 3);
  put(2, 2);
  put(4, 1);
  put(6, 0);
  put(8, 5);
  put(10, 4);
  put(12, 7);
  put(14, 6);
  for (var i = 0; i < 8; i++) {
    put(16 + i * 2, 8 + i);
  }
  return out;
}

/// Formats 16 .NET wire bytes as a canonical lowercase Guid string.
String guidFromBytes(Uint8List bytes) {
  if (bytes.length != 16) {
    throw ScribeFormatError('Guid needs 16 bytes, got ${bytes.length}.');
  }
  final hex = bytesToHex(bytes);
  String le(String part) {
    final pairs = [for (var i = 0; i < part.length; i += 2) part.substring(i, i + 2)];
    return pairs.reversed.join();
  }

  final g = '${le(hex.substring(0, 8))}-${le(hex.substring(8, 12))}-'
      '${le(hex.substring(12, 16))}-${hex.substring(16, 20)}-${hex.substring(20)}';
  return g;
}
