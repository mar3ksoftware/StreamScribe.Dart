// Hex <-> bytes helpers.

import 'dart:typed_data';

import 'errors.dart';

/// Decodes a hex string (with or without 0x prefix / separators) to bytes.
Uint8List hexToBytes(String hex) {
  var clean = hex.replaceFirst(RegExp('0x', caseSensitive: false), '');
  clean = clean.replaceAll(RegExp(r'[\s:_-]'), '');
  if (clean.length % 2 != 0 || RegExp(r'[^0-9a-fA-F]').hasMatch(clean)) {
    throw ScribeFormatError(
        'Invalid hex string: ${hex.length > 40 ? hex.substring(0, 40) : hex}');
  }
  final bytes = Uint8List(clean.length ~/ 2);
  for (var i = 0; i < bytes.length; i++) {
    bytes[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return bytes;
}

/// Encodes bytes as lowercase hex.
String bytesToHex(Uint8List bytes) {
  final out = StringBuffer();
  for (final b in bytes) {
    out.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return out.toString();
}
