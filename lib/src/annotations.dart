// Language-level annotations for the Dart port (the `[ScribeSerializable]`
// analogue). These are const annotation classes read by the
// `streamscribe_generator` build_runner builder at compile time; the
// runtime itself never introspects them (Dart has no mirrors in
// Flutter/AOT builds). See the "Annotated models" README section.

/// Marks a class as a StreamScribe model. The generator emits a
/// `<model>ModelDef()` function, row converters and a
/// `<Class>Scribe` extension into the library's `.scribe.g.dart` part.
class ScribeModel {
  /// Stable wire type name (layout hashing / schema export). Null
  /// means the class name.
  final String? name;

  /// Model-wide default byte order by wire name (`"little"`/`"big"`).
  final String? defaultEndian;

  /// Model-wide default length framing by wire name (`"varUInt32"`,
  /// `"u8"`, `"u16"`, `"u32"`, `"none"`).
  final String? defaultLengthPrefix;

  /// Creates a model annotation.
  const ScribeModel({this.name, this.defaultEndian, this.defaultLengthPrefix});
}

/// Marks a field as a serialized member and describes its wire encoding.
class ScribeField {
  /// Zero-based wire position, unique within the model (shared only
  /// inside a bit-field group).
  final int order;

  /// Wire type override: a scalar wire name (`"int32"`, `"uint32"`,
  /// `"datetime"`, …) or `"enum"` / `"array"` / `"string"` / `"bytes"` /
  /// `"model"` / `"custom"`. Null infers from the Dart field type.
  final String? type;

  /// Member byte order by wire name (`"little"` / `"big"`).
  final String? endian;

  /// Integer encoding by wire name (`"uint24"`, `"varInt32"`, …).
  final String? format;

  /// Length framing by wire name (`"varUInt32"`, `"u8"`, `"u16"`,
  /// `"u32"`, `"none"`).
  final String? lengthPrefix;

  /// Text encoding by wire name (`"utf8"`, `"ascii"`, `"latin1"`,
  /// `"utf16"`).
  final String? textEncoding;

  /// Exact byte/element count with no prefix; null means prefixed mode.
  final int? fixedLength;

  /// Bit offset within the shared storage unit (from the least
  /// significant bit, 0). Only used with [bitWidth].
  final int? bitOffset;

  /// Bit width; 1 or more turns the member into a bit field packed
  /// with the other members sharing this [order].
  final int? bitWidth;

  /// Presence condition over an earlier member (`"HasAddress"`,
  /// `"Mode == Fast"`, `"Count != 0"`).
  final String? when;

  /// Name of an earlier integral member supplying the byte/element count.
  final String? countFrom;

  /// Trailing member that may be absent at end of input.
  final bool optional;

  /// Zero bytes written (and skipped on read) after this member.
  final int? padAfter;

  /// Creates a field annotation.
  const ScribeField({
    required this.order,
    this.type,
    this.endian,
    this.format,
    this.lengthPrefix,
    this.textEncoding,
    this.fixedLength,
    this.bitOffset,
    this.bitWidth,
    this.when,
    this.countFrom,
    this.optional = false,
    this.padAfter,
  });
}

/// Excludes a field from serialization even inside a [ScribeModel]
/// class. Unannotated fields are already ignored; this documents intent.
class ScribeIgnore {
  /// Creates an ignore annotation.
  const ScribeIgnore();
}

/// Attaches a field to a registered converter by name (the
/// `[ScribeConverter("name")]` analogue; resolution happens through
/// `registerConverter` at runtime). The `Attribute` suffix avoids
/// clashing with the runtime `ScribeConverter` class.
class ScribeConverterAttribute {
  /// The registered converter name.
  final String name;

  /// Creates a converter annotation.
  const ScribeConverterAttribute(this.name);
}

/// Declares the integral scalar a Dart enum is encoded as. Member
/// values are the enum indices unless a constant carries
/// [ScribeEnumValue].
class ScribeEnum {
  /// Underlying integral wire type name (default `"int32"`).
  final String? underlying;

  /// Creates an enum annotation.
  const ScribeEnum({this.underlying});
}

/// Gives an enum constant an explicit wire value instead of its index.
class ScribeEnumValue {
  /// The wire value of the annotated enum constant.
  final int value;

  /// Creates an enum value annotation.
  const ScribeEnumValue(this.value);
}

/// One case of a polymorphic union: discriminator [tag] plus the
/// concrete case [caseType] deriving from the annotated root.
class ScribeUnionCase {
  /// Discriminator tag (greater than or equal to 0).
  final int tag;

  /// The concrete case type.
  final Type caseType;

  /// Creates a union case declaration.
  const ScribeUnionCase(this.tag, this.caseType);
}

/// Declares the cases of a polymorphic union on an abstract
/// [ScribeModel] root class (the `[ScribeUnionCase]` analogue).
class ScribeUnionCases {
  /// The declared cases.
  final List<ScribeUnionCase> cases;

  /// Creates a union declaration.
  const ScribeUnionCases(this.cases);
}
