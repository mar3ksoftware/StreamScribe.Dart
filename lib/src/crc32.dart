// IEEE CRC-32 and CRC-32C (WIRE-SPEC section 11).

import 'dart:typed_data';

Uint32List? _crcTable;
Uint32List? _crc32cTable;

Uint32List _getCrcTable() {
  final existing = _crcTable;
  if (existing != null) return existing;
  final table = Uint32List(256);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xedb88320 ^ (c >> 1) : c >> 1;
    }
    table[n] = c & 0xffffffff;
  }
  _crcTable = table;
  return table;
}

/// IEEE CRC-32 of the given bytes, returned as an unsigned 32-bit number.
int crc32(Uint8List data) {
  final table = _getCrcTable();
  var crc = 0xffffffff;
  for (final b in data) {
    crc = table[(crc ^ b) & 0xff] ^ (crc >> 8);
  }
  return (crc ^ 0xffffffff) & 0xffffffff;
}

Uint32List _getCrc32cTable() {
  final existing = _crc32cTable;
  if (existing != null) return existing;
  final table = Uint32List(256);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0x82f63b78 ^ (c >> 1) : c >> 1;
    }
    table[n] = c & 0xffffffff;
  }
  _crc32cTable = table;
  return table;
}

/// CRC-32C (Castagnoli) of the given bytes.
int crc32c(Uint8List data) {
  final table = _getCrc32cTable();
  var crc = 0xffffffff;
  for (final b in data) {
    crc = table[(crc ^ b) & 0xff] ^ (crc >> 8);
  }
  return (crc ^ 0xffffffff) & 0xffffffff;
}

/// Alias for [crc32c].
int crc32Castagnoli(Uint8List data) => crc32c(data);
