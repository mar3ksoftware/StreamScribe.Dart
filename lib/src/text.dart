// Text encodings for string members (WIRE-SPEC section 4). Lengths are
// always byte counts of the encoded payload; UTF-16 uses the member
// endianness (as in .NET). Unmappable characters become '?' on encode,
// like the .NET fallback encoders.

import 'dart:convert';
import 'dart:typed_data' hide Endian;

import 'types.dart';

/// Encodes text to bytes in the given encoding (.NET-compatible
/// fallbacks: '?' for unmappable).
Uint8List encodeText(String text, ScribeTextEncoding encoding, Endian endian) {
  switch (encoding) {
    case ScribeTextEncoding.utf8:
      return utf8.encode(text);
    case ScribeTextEncoding.ascii:
      final out = Uint8List(text.length);
      for (var i = 0; i < text.length; i++) {
        final c = text.codeUnitAt(i);
        out[i] = c <= 0x7f ? c : 0x3f; // '?'
      }
      return out;
    case ScribeTextEncoding.latin1:
      final out = Uint8List(text.length);
      for (var i = 0; i < text.length; i++) {
        final c = text.codeUnitAt(i);
        out[i] = c <= 0xff ? c : 0x3f; // '?'
      }
      return out;
    case ScribeTextEncoding.utf16:
      final out = Uint8List(text.length * 2);
      final le = isLittleEndian(endian);
      for (var i = 0; i < text.length; i++) {
        final c = text.codeUnitAt(i);
        if (le) {
          out[i * 2] = c & 0xff;
          out[i * 2 + 1] = (c >> 8) & 0xff;
        } else {
          out[i * 2] = (c >> 8) & 0xff;
          out[i * 2 + 1] = c & 0xff;
        }
      }
      return out;
  }
}

/// Decodes bytes in the given encoding (invalid sequences are replaced,
/// as in .NET).
String decodeText(Uint8List bytes, ScribeTextEncoding encoding, Endian endian) {
  switch (encoding) {
    case ScribeTextEncoding.utf8:
      return utf8.decode(bytes, allowMalformed: true);
    case ScribeTextEncoding.ascii:
      final out = StringBuffer();
      for (final b in bytes) {
        out.writeCharCode(b <= 0x7f ? b : 0x3f);
      }
      return out.toString();
    case ScribeTextEncoding.latin1:
      final out = StringBuffer();
      for (final b in bytes) {
        out.writeCharCode(b);
      }
      return out.toString();
    case ScribeTextEncoding.utf16:
      final le = isLittleEndian(endian);
      final units = bytes.length ~/ 2;
      final codes = List<int>.filled(units, 0);
      for (var i = 0; i < units; i++) {
        codes[i] = le
            ? bytes[i * 2] | (bytes[i * 2 + 1] << 8)
            : (bytes[i * 2] << 8) | bytes[i * 2 + 1];
      }
      return String.fromCharCodes(codes);
  }
}

/// Decodes a fixed-size string payload the way the .NET backend does: the
/// payload is cut at the first NUL byte (UTF-16: first zero code unit), so
/// zero padding written by the encoder is not part of the string.
String decodeFixedText(Uint8List bytes, ScribeTextEncoding encoding, Endian endian) {
  if (encoding == ScribeTextEncoding.utf16) {
    var end = bytes.length & ~1;
    for (var i = 0; i + 1 < bytes.length; i += 2) {
      if (bytes[i] == 0 && bytes[i + 1] == 0) {
        end = i;
        break;
      }
    }
    if (end == 0) return '';
    return decodeText(Uint8List.sublistView(bytes, 0, end), encoding, endian);
  }
  final cut = bytes.indexOf(0);
  if (cut <= 0) return '';
  return decodeText(Uint8List.sublistView(bytes, 0, cut), encoding, endian);
}
