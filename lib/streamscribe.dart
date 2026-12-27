// StreamScribe for Dart: schema-driven binary serialization
// byte-compatible with the .NET implementation (docs/WIRE-SPEC.md).
//
// Define models once with [ModelDef]/[FieldDef], then serialize with
// [serialize] and deserialize with [deserialize]; rows are
// `Map<String, Object?>`.

library;

export 'src/annotations.dart';
export 'src/bitfields.dart';
export 'src/bitpack.dart';
export 'src/bitwise.dart';
export 'src/brotli.dart';
export 'src/bytes.dart';
export 'src/chunks.dart';
export 'src/converters.dart';
export 'src/crc32.dart';
export 'src/debug.dart';
export 'src/decimal.dart';
export 'src/errors.dart';
export 'src/float16.dart';
export 'src/framing.dart';
export 'src/guid.dart';
export 'src/idl.dart';
export 'src/json.dart';
export 'src/layout.dart';
export 'src/lz4.dart';
export 'src/model.dart';
export 'src/options.dart';
export 'src/pointer.dart';
export 'src/primitives.dart';
export 'src/reader.dart';
export 'src/schema.dart';
export 'src/stream.dart';
export 'src/text.dart';
export 'src/times.dart';
export 'src/typed.dart';
export 'src/types.dart';
export 'src/unions.dart';
export 'src/when.dart';
export 'src/writer.dart';
