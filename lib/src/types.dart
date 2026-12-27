// Shared type definitions for the StreamScribe describe-once model schema.
// Runtime values and defaults (Endian on members, LengthPrefix resolution)
// follow the .NET attribute semantics (docs/WIRE-SPEC.md).

import 'dart:typed_data' as td;

/// Byte order for multi-byte members: little (default) or big.
enum Endian { little, big }

/// True when the byte order is little-endian (the wire default).
bool isLittleEndian(Endian endian) => endian == Endian.little;

/// Byte order of the host machine (the `*Native` read/write methods use this).
final Endian hostEndian = () {
  final bytes = td.Uint8List(2);
  td.ByteData.view(bytes.buffer).setUint16(0, 1, td.Endian.little);
  return bytes[0] == 1 ? Endian.little : Endian.big;
}();

/// Parses a byte-order name; null/unknown becomes little-endian.
Endian parseEndian(String? name) => name == 'big' ? Endian.big : Endian.little;

/// Length framing for strings, blobs and collections (WIRE-SPEC section 5).
enum LengthPrefixName { varUInt32, u8, u16, u32, none }

/// Text encodings for string members (WIRE-SPEC section 4).
enum ScribeTextEncoding { utf8, ascii, latin1, utf16 }

/// Integer encodings selectable per member (ScribeFormat).
enum IntFormat { defaultFormat, uint24, int24, uint48, int48, varUInt32, varInt32, sevenBit }

/// Definition of an enum member: encoded as its underlying integral type.
class EnumDef {
  /// Creates an enum definition.
  const EnumDef({this.name, required this.underlying, this.values});

  /// Stable (usually .NET full) type name used by layout hashing and
  /// schema export.
  final String? name;

  /// The underlying scalar type name ('int32', 'byte', ...).
  final String underlying;

  /// Optional name -> value map, used to resolve `When` literals like
  /// "Mode == Fast".
  final Map<String, int>? values;
}

/// Runtime options mirroring ScribeSerializerOptions (only the safety caps).
class ScribeOptions {
  /// Creates options; null fields take the .NET defaults.
  const ScribeOptions({this.maxArrayLength, this.maxDepth});

  /// Max items/bytes per prefixed read. Default 1,000,000.
  final int? maxArrayLength;

  /// Max nested-model depth. Default 64.
  final int? maxDepth;
}

/// Runtime options with defaults applied.
class ResolvedOptions {
  /// Creates resolved options.
  const ResolvedOptions({required this.maxArrayLength, required this.maxDepth});

  /// Resolved max array length.
  final int maxArrayLength;

  /// Resolved max depth.
  final int maxDepth;
}

/// Context handed to custom converters.
class ConverterContext {
  /// Creates a converter context.
  const ConverterContext({required this.endian, required this.options});

  /// Effective member byte order.
  final Endian endian;

  /// Resolved serializer options.
  final ResolvedOptions options;
}

/// Writes/reads a member with a custom converter (see converters.dart).
typedef ConverterWrite = void Function(
    dynamic writer, Object? value, ConverterContext ctx);

/// Reads a member with a custom converter (see converters.dart).
typedef ConverterRead = Object? Function(dynamic reader, ConverterContext ctx);

/// A member-level converter: it owns the member's bytes completely
/// (section 11).
class ScribeConverter {
  /// Creates a converter.
  const ScribeConverter({this.name, required this.write, required this.read});

  /// Stable converter name used by layout hashing (built-ins carry their
  /// .NET type names).
  final String? name;

  /// Serializes a member value (owns the member's bytes completely).
  final ConverterWrite write;

  /// Deserializes a member value previously written by [write].
  final ConverterRead read;
}

/// Options shared by a field and by array elements.
class TypeOptions {
  /// Creates type options.
  const TypeOptions({
    required this.type,
    this.endian,
    this.format,
    this.lengthPrefix,
    this.textEncoding,
    this.fixedLength,
    this.model,
    this.union,
    this.enumType,
    this.element,
    this.converter,
    this.collection,
  });

  /// The wire type: a scalar name, 'string', 'bytes', 'enum', 'model',
  /// 'union', 'array' or 'custom'.
  final String type;

  /// Member byte order; null inherits the model default.
  final Endian? endian;

  /// Integer format for integral types; null means the natural width.
  final IntFormat? format;

  /// Length prefix for string/bytes/collections; null inherits.
  final LengthPrefixName? lengthPrefix;

  /// Text encoding for string members; null means UTF-8.
  final ScribeTextEncoding? textEncoding;

  /// Exact byte/element count with no prefix (string/bytes/arrays at
  /// field level).
  final int? fixedLength;

  /// Nested model definition (for type 'model').
  final ModelDef? model;

  /// Union definition (for type 'union').
  final UnionDef? union;

  /// Enum definition (for type 'enum').
  final EnumDef? enumType;

  /// Element type (for type 'array').
  final TypeOptions? element;

  /// Custom converter (for type 'custom'; also usable on
  /// scalar/string/bytes fields).
  final ScribeConverter? converter;

  /// Collection flavor for layout hashing: 'array' (default) or 'list'
  /// (mirrors the .NET List<T> plan kind; wire bytes are identical).
  final String? collection;
}

/// One model member. Members serialize in ascending [order].
class FieldDef extends TypeOptions {
  /// Creates a field definition.
  const FieldDef({
    required this.name,
    required this.order,
    required super.type,
    super.endian,
    super.format,
    super.lengthPrefix,
    super.textEncoding,
    super.fixedLength,
    super.model,
    super.union,
    super.enumType,
    super.element,
    super.converter,
    super.collection,
    this.bitOffset,
    this.bitWidth,
    this.countFrom,
    this.when,
    this.optional = false,
    this.padAfter,
    this.converterName,
  });

  /// Member (row key) name.
  final String name;

  /// Wire position; members serialize in ascending order.
  final int order;

  /// Bit-field packing: members sharing an order with [bitWidth] set
  /// form one unit.
  final int? bitOffset;

  /// Bit-field width; see [bitOffset].
  final int? bitWidth;

  /// Name of an earlier integral member supplying the byte/element count.
  final String? countFrom;

  /// Condition grammar: `Member`, `Member == literal`, `Member != literal`.
  final String? when;

  /// Trailing member that may be absent at end of input (section 10).
  final bool optional;

  /// Zero bytes written (and skipped on read) after this member.
  final int? padAfter;

  /// Name of a converter registered via registerConverter (mirrors
  /// [ScribeConverter("name")]).
  final String? converterName;
}

/// A serializable model definition (the [ScribeSerializable] class analogue).
class ModelDef {
  /// Creates a model definition.
  const ModelDef({
    required this.name,
    required this.fields,
    this.defaultEndian,
    this.defaultLengthPrefix,
  });

  /// Stable model name (used by layout hashing and schema export).
  final String name;

  /// Members in any order; [defineModel] sorts them by order.
  final List<FieldDef> fields;

  /// Byte order applied to members without an explicit endian.
  final Endian? defaultEndian;

  /// Length prefix applied to string/bytes/collection members without
  /// an explicit prefix.
  final LengthPrefixName? defaultLengthPrefix;
}

/// A polymorphic union root: VarUInt32 tag + case payload (WIRE-SPEC
/// section 9).
class UnionDef {
  /// Creates a union definition (tag -> case model).
  const UnionDef({required this.name, required this.cases});

  /// Stable union name.
  final String name;

  /// Case models by wire tag.
  final Map<int, ModelDef> cases;
}

/// Runtime value of a union member.
class UnionValue {
  /// Creates a union value.
  const UnionValue({required this.tag, required this.value});

  /// Case tag.
  final int tag;

  /// Case payload (a row map).
  final Map<String, Object?> value;

  @override
  String toString() => 'UnionValue(tag: $tag, value: $value)';
}

/// Resolves a member's effective endianness (member, else model default,
/// else little).
Endian resolveEndian(TypeOptions t, ModelDef model) =>
    t.endian ?? model.defaultEndian ?? Endian.little;

/// Resolves a member's effective length prefix (member, else model
/// default, else VarUInt32).
LengthPrefixName resolvePrefix(TypeOptions t, ModelDef model) =>
    t.lengthPrefix ?? model.defaultLengthPrefix ?? LengthPrefixName.varUInt32;

/// Runtime context threaded through (de)serialization recursion.
class CodecContext {
  /// Creates a codec context.
  const CodecContext({required this.options, required this.depth});

  /// Resolved serializer options.
  final ResolvedOptions options;

  /// Current nesting depth.
  final int depth;
}

/// Writes a nested model value into a writer (see model.dart).
typedef WriteModelFn = void Function(
    dynamic writer, ModelDef model, Map<String, Object?> value, CodecContext ctx);

/// Reads a nested model value from a reader (see model.dart).
typedef ReadModelFn = Map<String, Object?> Function(
    dynamic reader, ModelDef model, CodecContext ctx);

/// Hooks the typed-value codec uses for nested models, supplied by the
/// model engine (keeps the typed codec and the model walker decoupled).
class ModelHooks {
  /// Creates model hooks.
  const ModelHooks({required this.writeModel, required this.readModel});

  /// Writes a nested model value.
  final WriteModelFn writeModel;

  /// Reads a nested model value.
  final ReadModelFn readModel;
}
