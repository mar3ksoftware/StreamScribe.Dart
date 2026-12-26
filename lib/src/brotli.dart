// Brotli member converter (WIRE-SPEC section 11), mirroring
// ScribeBrotliConverter in .NET: VarUInt32 compressed length + raw
// Brotli stream (no original-length prefix). Both lengths are capped
// at maxArrayLength (default 1,000,000).
//
// Dart has no bundled Brotli codec, so compression is delegated to a
// caller-supplied synchronous [BrotliCodec] (e.g. backed by a WASM
// build or an FFI binding). Compressed bytes need only be decodable by
// any Brotli decoder — .NET-produced streams decode here and vice versa.

import 'dart:typed_data' hide Endian;

import 'errors.dart';
import 'reader.dart';
import 'types.dart';
import 'writer.dart';

/// Synchronous Brotli codec (e.g. backed by a WASM Brotli build).
abstract class BrotliCodec {
  /// Compresses the data and returns the Brotli bytes.
  Uint8List compress(Uint8List data);

  /// Decompresses, throwing when the output would exceed
  /// [maxOutputLength] bytes.
  Uint8List decompress(Uint8List data, int maxOutputLength);
}

/// Creates the ScribeBrotliConverter field converter for `bytes`
/// members: VarUInt32 compressed length, then the raw Brotli stream.
/// [codec] must be supplied (Dart has no bundled Brotli codec); lengths
/// are capped at [maxArrayLength] (default 1,000,000).
ScribeConverter makeBrotliConverter(
    [int maxArrayLength = 1000000, BrotliCodec? codec]) {
  BrotliCodec resolveCodec() {
    final resolved = codec;
    if (resolved == null) {
      throw const ScribeFormatError(
          'Brotli codec unavailable in this runtime. '
          'Pass a codec to makeBrotliConverter(maxArrayLength, codec), e.g. backed by a WASM Brotli build.');
    }
    return resolved;
  }

  return ScribeConverter(
    name: 'StreamScribe.Serialization.ScribeBrotliConverter',
    write: (dynamic writer, Object? value, ConverterContext ctx) {
      final w = writer as WireWriter;
      final payload = value == null
          ? Uint8List(0)
          : value is Uint8List
              ? value
              : Uint8List.fromList((value as List).cast<int>());
      final compressed = resolveCodec().compress(payload);
      w.writeVarUInt32(compressed.length);
      if (compressed.length > 0) w.writeBytes(compressed);
    },
    read: (dynamic reader, ConverterContext ctx) {
      final r = reader as WireReader;
      final length = r.readVarUInt32();
      if (length > maxArrayLength) {
        throw ScribeFormatError(
            'Compressed payload declares $length bytes, which exceeds the maximum of $maxArrayLength.');
      }
      final compressed = r.readBytesExact(length);
      Uint8List out;
      try {
        out = resolveCodec().decompress(compressed, maxArrayLength + 1);
      } catch (err) {
        throw ScribeFormatError('Brotli decompression failed: $err');
      }
      if (out.length > maxArrayLength) {
        throw ScribeFormatError(
            'Decompressed payload exceeds the maximum of $maxArrayLength bytes.');
      }
      return out;
    },
  );
}

/// Default Brotli converter instance (1,000,000 caps). Requires a codec:
/// use [makeBrotliConverter] to supply one.
final ScribeConverter brotliConverter = makeBrotliConverter();
