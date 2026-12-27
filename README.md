# StreamScribe for Dart

[![CI](https://github.com/mar3ksoftware/StreamScribe.Dart/actions/workflows/test.yml/badge.svg)](https://github.com/mar3ksoftware/StreamScribe.Dart/actions/workflows/test.yml)
[![pub.dev](https://img.shields.io/pub/v/streamscribe)](https://pub.dev/packages/streamscribe)
[![License: GPL-3.0](https://img.shields.io/badge/License-GPL--3.0-blue.svg)](LICENSE)

**Schema-driven binary serialization for Dart — byte-compatible with the .NET implementation.**

Define a model once with `ModelDef`/`FieldDef`, then serialize plain
`Map<String, Object?>` rows to compact bytes and back. The wire format is
shared with [StreamScribe](https://github.com/mar3ksoftware/StreamScribe)
(.NET): a Dart service and a .NET service speaking the same model
exchange identical bytes in both directions. The format contract is
[WIRE-SPEC](https://github.com/mar3ksoftware/StreamScribe/blob/master/docs/WIRE-SPEC.md),
locked by frozen golden vectors (`testdata/golden/`) that this package
decodes and re-encodes byte-identically.

```yaml
dependencies:
  streamscribe: ^3.3.1
```

Requires Dart SDK `>=3.0.0 <4.0.0` (Flutter included). No runtime
dependencies; the test suite uses `package:test` (a dev dependency).

## Contents

- [Quick start](#quick-start)
- [Defining models with your classes](#defining-models-with-your-classes)
  - [Setup: annotations + one build step](#setup-annotations--one-build-step)
  - [Annotating members](#annotating-members)
  - [Type inference](#type-inference)
  - [Enums and unions](#enums-and-unions)
  - [Construction, defaults and absent members](#construction-defaults-and-absent-members)
  - [Evolving a protocol safely](#evolving-a-protocol-safely)
  - [Entry points](#entry-points)
- [Advanced: runtime rows](#advanced-runtime-rows)
- [Member encoding details](#member-encoding-details)
  - [Supported member types](#supported-member-types)
  - [Member options](#member-options)
  - [Integer formats](#integer-formats)
  - [Length framing, fixed size and padding](#length-framing-fixed-size-and-padding)
  - [Bit fields](#bit-fields)
  - [Counts from another field](#counts-from-another-field)
  - [Conditional members with `when`](#conditional-members-with-when)
  - [Protocol versioning with `optional`](#protocol-versioning-with-optional)
  - [Polymorphism with unions](#polymorphism-with-unions)
  - [Protocol handshake with layouts](#protocol-handshake-with-layouts)
  - [String encodings](#string-encodings)
  - [Custom converters](#custom-converters)
  - [Serializing into existing streams](#serializing-into-existing-streams)
  - [Framing a message stream](#framing-a-message-stream)
  - [Tagged envelopes (opt-in)](#tagged-envelopes-opt-in)
  - [Safety limits](#safety-limits)
  - [Diagnostics: baselines and inspection](#diagnostics-baselines-and-inspection)
  - [JSON projection](#json-projection)
  - [Schema IDL](#schema-idl)
  - [Exporting schemas](#exporting-schemas)
  - [Error handling](#error-handling)
- [Runtime values](#runtime-values)
- [Direct stream operations (no models)](#direct-stream-operations-no-models)
  - [Two-object style: `WireWriter` / `WireReader`](#two-object-style-wirewriter--wirereader)
  - [One-object style: `MutableStream` / `ImmutableStream` / `StreamBuilder`](#one-object-style-mutablestream--immutablestream--streambuilder)
  - [Endianness](#endianness)
  - [Checksums](#checksums)
  - [Bit packing and bitwise helpers](#bit-packing-and-bitwise-helpers)
  - [Chunking buffers](#chunking-buffers)
  - [The interactive pointer](#the-interactive-pointer)
  - [Name mapping from .NET](#name-mapping-from-net)
- [Parity with the .NET implementation](#parity-with-the-net-implementation)
- [API summary](#api-summary)
- [3.3.1 additions](#331-additions)
- [3.3.0 additions](#330-additions)
- [Build and test](#build-and-test)
- [Project layout](#project-layout)
- [Part of the StreamScribe family](#part-of-the-streamscribe-family)
- [License](#license)

## Quick start

Annotate ordinary classes and let the companion `streamscribe_generator` package
(`build_runner`) generate the schema and converters. The runtime itself never introspects
— Dart has no mirrors in Flutter/AOT builds — so what you write is what runs:

```yaml
dependencies:
  streamscribe: ^3.3.1

dev_dependencies:
  build_runner: ^2.4.0
  streamscribe_generator: ^3.3.1
```

```Dart
import 'dart:typed_data';

import 'package:streamscribe/streamscribe.dart';

part 'player.scribe.g.dart';

/// Player movement mode; encoded as its int32 ordinal.
enum Mode { slow, fast }

/// A player state message. Wire names default to the field names.
@ScribeModel()
class Player {
  /// Creates a player.
  const Player({
    required this.id,
    required this.name,
    required this.score,
    required this.inventory,
    required this.mode,
    this.homeTown,
    required this.lastSeen,
  });

  /// Player id (uint32 on the wire).
  @ScribeField(order: 0, type: 'uint32')
  final int id;

  /// Display name.
  @ScribeField(order: 1)
  final String name;

  /// Score, varint-encoded.
  @ScribeField(order: 2, format: 'varInt32')
  final int score;

  /// Item names.
  @ScribeField(order: 3)
  final List<String> inventory;

  /// Movement mode.
  @ScribeField(order: 4)
  final Mode mode;

  /// Home town; only present in fast mode.
  @ScribeField(order: 5, when: 'mode == fast')
  final String? homeTown;

  /// Last activity time (UTC).
  @ScribeField(order: 6)
  final DateTime lastSeen;
}

void main() {
  final player = Player(
    id: 7,
    name: 'Ada',
    score: -42,
    inventory: ['sword', 'shield'],
    mode: Mode.fast,
    homeTown: 'Lagos',
    lastSeen: DateTime.utc(2026, 12, 26, 12, 30),
  );

  final bytes = player.toScribeBytes();              // generated extension
  final back = playerFromScribeBytes(bytes);         // generated top-level helper
  assert(back.name == 'Ada' && back.mode == Mode.fast);

  final renamed = player.copyWith(name: 'Grace');    // generated copyWith
}
```

```sh
dart run build_runner build
```

Run the builder once (and whenever annotations change) to generate the
`player.scribe.g.dart` part file. This exact example lives in
[`streamscribe_generator/example/player.dart`](streamscribe_generator/example/player.dart)
in this repository, with its expected generated output checked in.

In .NET the same model is a `[ScribeSerializable]` class — the bytes are interchangeable.

## Defining models with your classes

### Setup: annotations + one build step

The annotation classes (`@ScribeModel`, `@ScribeField`, `@ScribeIgnore`,
`@ScribeConverterAttribute`, `@ScribeEnum`/`@ScribeEnumValue`,
`@ScribeUnionCases`/`@ScribeUnionCase`) ship in this package
(`lib/src/annotations.dart`); the generator is a separate *dev* dependency because code
generation happens at build time only:

1. Add the dependencies above (`streamscribe` runtime, `build_runner` +
   `streamscribe_generator` dev-only).
2. Annotate your class and add `part '<name>.scribe.g.dart';` to its library.
3. The library must import `dart:typed_data` (for `Uint8List`) and
   `package:streamscribe/streamscribe.dart` — generated part files share the library's
   imports.
4. Run `dart run build_runner build` (or `dart run build_runner watch` while iterating).

For each `@ScribeModel` class the builder emits, into the `.scribe.g.dart` part:

- a `<model>ModelDef()` function — the validated `defineModel` schema (wire names are the
  field names exactly as declared);
- `<model>ToRow` / `<model>FromRow` converters between instances and `Map<String, Object?>`
  rows;
- a `<Class>Scribe` extension with `toScribeBytes([ScribeOptions?])` and `copyWith`
  (omitted fields keep current values);
- `<model>FromScribeBytes(bytes, [options])`.

Enums used as field types get an `EnumDef` getter plus value converters (values are the
indices unless `@ScribeEnumValue` overrides; `@ScribeEnum` changes the underlying scalar),
and `@ScribeUnionCases` roots get a union-definition getter, union-value converters, and
freezed-style `when`/`maybeWhen` helpers. Generated bytes are identical to the equivalent
hand-built schema — the generator is a front-end over the same codec, and schema validation
still happens at `defineModel` time. (`streamscribe_generator` lives in this repository —
`streamscribe_generator/` subpackage — and publishes to pub.dev alongside this package;
publish order is `streamscribe` first.)

### Annotating members

`@ScribeModel({name, defaultEndian, defaultLengthPrefix})` sets the stable wire type name
(default: the class name) and model-wide defaults. `@ScribeField(order: ...)` marks a wire
member; `order` is required, unique within the model (shared only inside a bit-field
group), and defines wire position regardless of declaration order. The remaining named
options mirror `FieldDef` exactly:

| Option | Meaning |
|---|---|
| `type` | Wire type override — a scalar wire name (`'uint32'`, `'datetime'`, `'float16'`, …) or `'enum'` / `'array'` / `'string'` / `'bytes'` / `'model'` / `'custom'`; null infers from the Dart field type |
| `endian` | `'little'` / `'big'` for this member (model default otherwise) |
| `format` | Integer encoding by wire name (`'uint24'`, `'varInt32'`, …) |
| `lengthPrefix` | `'varUInt32'` / `'u8'` / `'u16'` / `'u32'` / `'none'` framing |
| `textEncoding` | `'utf8'` / `'ascii'` / `'latin1'` / `'utf16'` (no `utf16be` in this port) |
| `fixedLength` | Exact byte/element count with no prefix |
| `bitOffset` / `bitWidth` | Bit-field packing into the unit shared at this `order` |
| `when` | Presence condition over an earlier member (`'mode == fast'`, `'HasAddress'`, `'Count != 0'`) |
| `countFrom` | Earlier integral member supplying the byte/element count (no prefix written) |
| `optional` | Trailing member that may be absent at end of input |
| `padAfter` | Zero bytes written (and skipped on read) after this member |

`@ScribeIgnore` excludes a field explicitly (unannotated fields are already ignored), and
`@ScribeConverterAttribute('name')` attaches a field to a converter registered at runtime
via `registerConverter` (`'custom'` type). Worked options examples (bit fields,
`countFrom`, `padAfter`, trailing optionals) are in
[Member options](#member-options) and [Bit fields](#bit-fields) below — the annotations
take the same values.

### Type inference

Field types infer by default; `type:` overrides when the Dart type is wider than the wire
type:

| Dart type | Wire type |
|---|---|
| `int` | `int32` (override, e.g. `type: 'uint32'` for ids) |
| `double` | `float64` (override with `type: 'float16'` etc.) |
| `bool` | `bool` |
| `String` | `string` |
| `Uint8List` | `bytes` |
| `BigInt` | `uint64` |
| `DateTime` | `datetime` (UTC milliseconds) |
| `List<T>` | `array` of `T` |
| `T?` | trailing-optional `T` |
| enum | `enum` (ordinal, or `@ScribeEnumValue` / `@ScribeEnum(underlying:)`) |
| nested `@ScribeModel` class | `model` |

### Enums and unions

Plain Dart enums encode as their `int32` ordinal by default:

```Dart
enum Mode { slow, fast } // slow = 0, fast = 1 on the wire

@ScribeEnum(underlying: 'uint16')
enum Rank {
  bronze,
  @ScribeEnumValue(5)
  gold,
}
```

Polymorphic roots are abstract `@ScribeModel` classes carrying `@ScribeUnionCases` with
`ScribeUnionCase(tag, CaseClass)` entries; cases are concrete subclasses with their own
`@ScribeModel`. The generator emits the union definition, converters, and `when`/`maybeWhen`
dispatch on the root:

```Dart
@ScribeModel()
@ScribeUnionCases([
  ScribeUnionCase(1, Circle),
  ScribeUnionCase(2, Square),
])
abstract class Shape {
  const Shape();
}

@ScribeModel()
class Circle extends Shape {
  const Circle({required this.radius});
  @ScribeField(order: 0)
  final double radius;
}
```

A union-typed field references the root type; see
[Polymorphism with unions](#polymorphism-with-unions) for the wire rules.

### Construction, defaults and absent members

Reconstruction calls your model constructor with **named arguments matching the field
names** — use a named-parameter constructor; `when`-gated and nullable fields may be
optional (`this.homeTown` in the example). Rules for absence:

- **`when`-gated members** not written on the wire reconstruct through the optional
  parameter: a nullable field reads `null`… except that generated code passes the wire
  reader's default for non-nullable types (`''` for `String`), because absence is
  indistinguishable from an explicitly-written default in every port. Design invariants
  accordingly: gate on a member that is itself always present.
- **Trailing `optional` members** (including inferred `T?` fields) may be missing at end of
  input — the versioning mechanism. New readers default new trailing fields; old payloads
  still read.
- **`copyWith`** (generated) keeps current values for omitted fields, so "absent" in a
  copy operation means "unchanged", never "reset to default".

### Evolving a protocol safely

- **Append, never renumber.** `order` values and wire names (the Dart field names) are the
  contract. Renaming a Dart field renames the wire member — treat field names as protocol.
- **New fields go last** as trailing optionals or behind a `when` gate.
- **Regenerate and review the diff.** The `.scribe.g.dart` output is checked in like source;
  review generated diffs like protocol diffs, and lock the format with a baseline (see
  [Diagnostics: baselines and inspection](#diagnostics-baselines-and-inspection)).

### Entry points

| Call | Returns | Notes |
|---|---|---|
| `player.toScribeBytes([options])` | `Uint8List` | Generated `<Class>Scribe` extension |
| `playerFromScribeBytes(bytes, [options])` | `Player` | Generated top-level `<model>FromScribeBytes` |
| `playerModelDef()` | `ModelDef` | Generated schema, for layout/schema tooling |
| `playerToRow(player)` / `playerFromRow(row)` | `Map<String, Object?>` / `Player` | Generated row converters, no bytes touched |
| `player.copyWith(name: 'Grace')` | `Player` | Generated; omitted fields keep current values |

## Advanced: runtime rows

The schema-as-data API (`defineModel(ModelDef(...))` with `FieldDef` entries, rows as
`Map<String, Object?>`) remains for dynamic or generated schemas — IDL documents, persisted
definitions, protocol bridges, and tests:

```Dart
final player = defineModel(ModelDef(
  name: 'PlayerState',
  fields: [
    FieldDef(name: 'Id', order: 0, type: 'uint32'),
    FieldDef(name: 'Name', order: 1, type: 'string'),
    FieldDef(name: 'Score', order: 2, type: 'int32', format: IntFormat.varInt32),
  ],
));

final bytes = serialize(player, {'Id': 7, 'Name': 'Ada', 'Score': -42});
final back = deserialize(player, bytes); // Map<String, Object?>
```

`defineModel` validates the schema (duplicate orders outside bit groups, bit-field widths,
`countFrom`/`when` sources, converter shapes) and throws `ScribeFormatException` instead of
producing a broken plan. Members are written in ascending `order`, whatever order the row
map lists them in. The canonical row value for each wire type is documented under
[Runtime values](#runtime-values). For hand-written domain models, annotated classes with
generated converters are the better default — the generator cannot drift from the wire
format, because it emits the very same `ModelDef` this API validates.

## Member encoding details

### Supported member types

`FieldDef.type` / `TypeOptions.type` is a string naming the wire type:

| `type` | Wire type(s) | Extra params |
|---|---|---|
| `'bool'`, `'byte'`, `'sbyte'`, `'int16'`, `'uint16'`, `'char'`, `'int32'`, `'uint32'`, `'int64'`, `'uint64'`, `'float16'`, `'float32'`, `'float64'`, `'guid'`, `'datetime'`, `'timespan'`, `'datetimeoffset'`, `'decimal'` | the scalar itself (member endian applies) | `endian:`, `format:` |
| `'string'` | length-prefixed (or fixed-length) text | `lengthPrefix:`, `textEncoding:`, `fixedLength:` |
| `'bytes'` | length-prefixed (or fixed-length) blob | `lengthPrefix:`, `fixedLength:` |
| `'enum'` | underlying integral of the enum | `enumType:` |
| `'model'` | nested model, inline | `model:` |
| `'union'` | VarUInt32 tag + case payload | `union:` |
| `'array'` | counted collection of the element type | `element: TypeOptions(…)`, `lengthPrefix:` |
| `'custom'` | bytes owned by a `ScribeConverter` | `converter:` |

Enums are plain definitions — no codegen:

```Dart
const kind = EnumDef(
    name: 'ModeKind', underlying: 'int32', values: {'Off': 0, 'On': 1});
FieldDef(name: 'Mode', order: 0, type: 'enum', enumType: kind)
```

`EnumDef(name:, underlying:, values:)` — `values` (name → int) is what
`when` literals resolve against; at runtime an enum member is just its
underlying integral value. Collection flavor matters only to the layout
hash (wire bytes identical): pass `collection: 'list'` on the field to
mirror a .NET `List<T>` member instead of an array — `layoutHash` then
differs exactly as in .NET.

### Member options

`TypeOptions` (shared by fields and array elements): `type:` (required),
`endian:`, `format:`, `lengthPrefix:`, `textEncoding:`, `fixedLength:`,
`model:`, `union:`, `enumType:`, `element:`, `converter:`, `collection:`.

`FieldDef` extends `TypeOptions` with: `name:`, `order:` (required), plus
the per-member options:

| Param | Effect |
|---|---|
| `bitOffset:` / `bitWidth:` | bit-field packing (see [Bit fields](#bit-fields)) |
| `countFrom: 'Length'` | count read/written from a sibling member |
| `when: 'Armed'` | conditional presence (see [`when`](#conditional-members-with-when)) |
| `optional: true` | trailing version-tolerant member |
| `padAfter: 2` | zero bytes after the member |
| `converterName: 'name'` | resolve a converter from the named registry |

`ModelDef` also carries `defaultEndian:` and `defaultLengthPrefix:` for
members without explicit settings (wire defaults: little-endian +
VarUInt32 prefixes).

### Integer formats

`format: IntFormat.…` selects the integer encoding per member, mirroring
.NET's `ScribeFormat`:

| `IntFormat` | Encoding |
|---|---|
| `defaultFormat` (null) | fixed width implied by the scalar type |
| `uint24` / `int24` | unsigned / signed 24-bit |
| `uint48` / `int48` | unsigned / signed 48-bit |
| `varUInt32` | variable-length unsigned 32-bit (7-bit groups) |
| `varInt32` | variable-length signed 32-bit |
| `sevenBit` | .NET 7-bit-encoded int (also used for `char` and length prefixes; −1 is five bytes, like `BinaryWriter`) |

```Dart
FieldDef(name: 'C', order: 2, type: 'uint32', format: IntFormat.varUInt32)
FieldDef(name: 'D', order: 3, type: 'int32', format: IntFormat.int24)
```

### Length framing, fixed size and padding

`lengthPrefix: LengthPrefixName.…`: `varUInt32` (default), `u8` (max
255), `u16` (max 65535, member endian), `u32` (member endian), `none`
(only with `fixedLength:`, or to end of input). Overflow on write throws
`ScribeFormatError` with the standard messages.

`fixedLength: n` writes exactly `n` bytes/elements with no prefix — for
strings the payload is padded/truncated to `n` bytes. On read, a
fixed-length string is cut at the first NUL (first zero code unit for
UTF-16) — **and returns `''` when there is no NUL**, the same quirk as
the TypeScript/Go ports (the .NET/Rust backends use the whole payload
there; documented divergence).

`padAfter: n` writes `n` zero bytes after the member and skips them on
read:

```Dart
final model = defineModel(ModelDef(name: 'GoldenFraming', fields: [
  FieldDef(name: 'Length', order: 0, type: 'uint32'),
  FieldDef(name: 'Payload', order: 1, type: 'bytes', countFrom: 'Length'),
  FieldDef(name: 'Tag', order: 2, type: 'bytes', fixedLength: 4),
  FieldDef(name: 'Check', order: 3, type: 'uint16', padAfter: 2),
]));
```

### Bit fields

Fields sharing one `order` with `bitOffset:`/`bitWidth:` set pack
LSB-first into a single unit:

```Dart
final model = defineModel(ModelDef(name: 'GoldenBits', fields: [
  FieldDef(name: 'Kind', order: 0, type: 'uint32', bitOffset: 0, bitWidth: 2),
  FieldDef(name: 'Flags', order: 0, type: 'uint32', bitOffset: 2, bitWidth: 3),
]));
```

`defineModel` validates widths, overlaps and that bit fields don't mix
with whole members at the same order. Writing a value that doesn't fit
the declared width is an error. Duplicate `order` values are otherwise
rejected — bit groups are the one legal exception.

### Counts from another field

`countFrom: 'Length'` takes the element/byte count from a sibling
integral member instead of a length prefix. On write the count is
verified against the actual collection — a mismatch throws
(`{'Length': 9, 'Payload': Uint8List.fromList([1])}` fails); on read the
named field drives the count. Works for `bytes`, strings and arrays, and
composes with bit fields and `when`.

### Conditional members with `when`

`when: '…'` makes a member present only when the condition holds.
Supported forms (all checked against *earlier* members):

- a bare bool member: `when: 'Armed'`
- boolean literals: `when: 'Armed == true'` / `'Armed != false'`
- enum literals: `when: 'Mode == On'` (the name resolves through the
  enum's `values` map)
- integral comparisons: `'Count != 0'`, `'Kind == 2'`, …

```Dart
final model = defineModel(ModelDef(name: 'ModePacket', fields: [
  FieldDef(
      name: 'Mode',
      order: 0,
      type: 'enum',
      enumType: const EnumDef(
          underlying: 'int32', values: {'Off': 0, 'On': 1})),
  FieldDef(name: 'Extra', order: 1, type: 'string', when: 'Mode == On'),
]));
// {'Mode': 1, 'Extra': 'yes'} round-trips with Extra present;
// {'Mode': 0, 'Extra': 'yes'} writes Extra out and reads back ''.
```

When the condition is false the member is skipped on write and reads back
as the type default (`''`, `0`, …). The condition text is part of the
layout hash (canonicalized — see `canonicalWhen`).

### Protocol versioning with `optional`

`optional: true` marks a trailing member that may be absent at the end of
the payload (older writers). Reading a short payload yields the type
default instead of a truncation error; required members after an optional
one are rejected by `defineModel`. This is the mechanism behind the G6
golden vectors (full vs. short).

### Polymorphism with unions

A union is a VarUInt32 tag followed by the case model's bytes (WIRE-SPEC
§9):

```Dart
final circle = defineModel(ModelDef(name: 'Circle', fields: [
  FieldDef(name: 'Radius', order: 0, type: 'float64'),
]));
final label = defineModel(ModelDef(name: 'Label', fields: [
  FieldDef(name: 'Text', order: 0, type: 'string'),
]));
final shape = UnionDef(name: 'Shape', cases: {1: circle, 2: label});

final bytes = serializeUnion(shape, UnionValue(tag: 2, value: {'Text': 'hi'}));
final back = deserializeUnion(shape, bytes);   // UnionValue(tag: 2, …)
```

- Attach with `FieldDef(..., type: 'union', union: shape)`; values are
  `UnionValue(tag:, value:)` or the equivalent
  `{'tag': 2, 'value': {…}}` map on write.
- `serializeUnion(union, value)` / `deserializeUnion(union, bytes)` are
  the root-level forms.
- Reading an unknown tag throws `ScribeFormatError` ("Unknown union tag")
  — the version-skew signal. Nested unions and a case belonging to two
  unions are rejected at `defineModel` time.

### Protocol handshake with layouts

Every model/union has a stable FNV-1a layout hash — the same fingerprint
every StreamScribe port computes, so peers can refuse mismatched schemas
before exchanging payloads:

```Dart
final mine = fingerprint(player);
ensureCompatible(player, remoteFingerprint);  // throws ScribeHandshakeError
final hash = layoutHash(player);              // 16-hex-digit FNV-1a hash
final text = dumpLayout(player);              // human-readable resolved layout
```

Hash parity with a .NET peer requires the same type *names* .NET would
report (full names such as `'StreamScribe.Tests.Serialization.GoldenPrimitives'`
for models and `'System.Int32'`-style scalar names — the test suite
reproduces all six .NET golden hashes exactly this way). `dumpLayout`
prints orders, types, formats, prefixes, encodings, bit groups,
`when`/`countFrom`/`optional` markers and converter names for debugging.
`stableTypeName(TypeOptions)` exposes the canonical spelling used in
hashes; `canonicalWhen(field, model)` the canonical condition text.

### String encodings

`textEncoding: ScribeTextEncoding.…`: `utf8` (default), `ascii`, `latin1`,
`utf16` (code units in the member endianness, as in .NET). Unmappable
characters become `'?'` on encode (ASCII > 0x7f, Latin-1 > 0xff), like
the .NET fallback encoders; invalid sequences decode to replacement
characters. The low-level helpers are `encodeText`/`decodeText`, and
`decodeFixedText` implements the fixed-length NUL cut described above.

### Custom converters

A converter owns its member's bytes completely (WIRE-SPEC §11). In Dart a
converter is a `ScribeConverter` value — plain function fields, no class
to extend:

```Dart
final addOne = ScribeConverter(
  name: 'test-suite/add-one',
  write: (dynamic writer, Object? value, ConverterContext ctx) {
    (writer as WireWriter).writeUInt32((value as int) + 1, ctx.endian);
  },
  read: (dynamic reader, ConverterContext ctx) {
    return (reader as WireReader).readUInt32(ctx.endian) - 1;
  },
);
```

`ConverterContext` carries the member's effective `Endian` and the
resolved `ResolvedOptions` caps. Attach one inline with
`converter: …` on any field (or `type: 'custom'` with `converter:`):

```Dart
FieldDef(name: 'Data', order: 1, type: 'bytes', countFrom: 'Length')
FieldDef(name: 'Checksum', order: 2, type: 'uint32', converter: crc32Converter)
FieldDef(name: 'Blob', order: 3, type: 'bytes', converter: lz4Converter)
```

Built-ins:

- `crc32Converter` — writes the member, then a CRC-32 of all preceding
  bytes; verifies on read ("CRC32 mismatch" on corruption).
- `lz4Converter` / `makeLz4Converter([maxArrayLength])` — LZ4 block form
  (VarUInt32 original length + VarUInt32 compressed length + raw block;
  empty = two zero prefixes). The raw codec is `encodeLz4Block(bytes)` /
  `decodeLz4Block(source, expectedLength, maxLength)`.
- Brotli: `makeBrotliConverter([maxArrayLength, codec])` where `codec`
  implements the abstract `BrotliCodec` class
  (`Uint8List compress(Uint8List data)`,
  `Uint8List decompress(Uint8List data, int maxOutputLength)`). Dart has
  no bundled Brotli codec, so without one, reads/writes throw a clear
  "Brotli codec unavailable in this runtime" `ScribeFormatError` — supply
  e.g. a WASM-backed codec. The wire form is identical to .NET's
  `ScribeBrotliConverter` (VarUInt32 compressed length + raw stream).

Named converters (process-wide registry, mirroring
`[ScribeConverter("name")]`):

```Dart
registerConverter('test-suite/add-one', addOne, 'int32');
FieldDef(
    name: 'Offset',
    order: 1,
    type: 'int32',
    converterName: 'test-suite/add-one')
```

Rules mirror .NET: names are case-sensitive, duplicates throw, there is
no unregister, and registration must happen before first use. The optional
third argument pins the wire type (`'int32'`) the converter handles — a
member whose type doesn't match exactly fails at serialize time, as does
an unknown name. The name participates in the layout hash and in
`dumpLayout`/`inspect` output. `resolveNamedConverter(name, fieldType,
label)` is also exported.

### Serializing into existing streams

```Dart
final stream = createMutableStream();
stream.writeUInt8(0xee);
writeObject(stream, goldenPrimitives, value);
expect(stream.toBytes().length,
    1 + serializedSize(goldenPrimitives, value));
stream.moveTo(1);
expect(readObject(stream, goldenPrimitives), value);
```

- `serialize(model, value, [options])` / `deserialize(model, bytes,
  [options])` are the one-shot forms returning fresh bytes / a fresh row.
- `writeObject(writer, model, value, [options])` /
  `readObject(reader, model, [options])` accept a `WireWriter`/
  `WireReader` **or** a `MutableStream`/`ImmutableStream` (anything the
  stream layer provides), writing/reading at the current cursor.
- `serializedSize(model, value, [options])` is the encoded length.
- `writeModel`/`readModel` are the `CodecContext`-threaded inner walk
  (what the typed codec uses).

### Framing a message stream

Length-prefixed frames (default: u32 little-endian, byte-identical to the
pre-3.3.0 .NET framing):

```Dart
final w = WireWriter();
writeMessageFrame(w, Uint8List.fromList([1, 2, 3]));
writeMessageFrame(w, Uint8List.fromList(utf8.encode('second')));
final frames = readMessageFrames(w.toBytes());   // [Uint8List, Uint8List]
```

- `writeMessageFrame(writer, payload, [ScribeFramingOptions])`,
  `readMessageFrames(bytes, [options, framing]) -> List<Uint8List>` reads
  to a clean end of input; a truncated frame throws
  `ScribeTruncatedInputError`.
- `ScribeFramingOptions(lengthPrefix:, endian:, compression:)` —
  `ScribeFrameLengthPrefix.u8/u16/u32` (300 bytes into a U8 frame throws; U16
  big-endian encodes 300 as `01 2C`), `Endian.little/big`,
  `ScribeFrameCompression.none/lz4`.
- Per-frame LZ4 (`compression: ScribeFrameCompression.lz4`): each payload is
  wrapped as VarUInt32 original length + VarUInt32 compressed length +
  LZ4 block; the empty payload is `[0, 0]`. Standalone helpers:
  `compressFramePayload(payload, [maxLength])` /
  `decompressFramePayload(payload, [maxLength])` (trailing bytes and
  over-cap declarations are errors).
- Diagnostics: `scanFrames(bytes, [framing]) -> List<ScribeFrameInfo>` never
  throws — `ScribeFrameInfo { index, offset, headerLength, payloadOffset,
  declaredLength, totalLength, isTruncated }`.

**Async framing** runs over chunk streams with any chunking (the tests
round-trip over 1-byte chunks):

```Dart
Future<void> sink(Uint8List chunk) async { chunks.add(chunk); }

await writeMessageAsync(sink, player, {'Id': 1, /* … */});
final got = await readMessagesAsync(
        Stream.fromIterable(chunks), player)
    .toList();
```

- `ChunkSink` is `FutureOr<void> Function(Uint8List)`;
  `ChunkSource` is `Stream<Uint8List>`.
- `writeMessageFrameAsync(sink, payload, [framing])` /
  `writeMessageAsync(sink, model, value, [options, framing])` write one
  frame; `readMessageFrameAsync(source, [options, framing])` reads exactly
  one (clean EOF throws `ScribeTruncatedInputError`);
  `readMessageFramesAsync(source, …)` yields raw frames and
  `readMessagesAsync(source, model, …)` yields deserialized rows until a
  clean end. `ScribeFramingOptions` (incl. LZ4 compression) applies identically;
  cancelling the subscription is the cancellation mechanism.

### Tagged envelopes (opt-in)

WIRE-SPEC §14: strictly-increasing `u32` tag + `u32` length (both
little-endian) + payload. Tag 0 is reserved. This is a distinct opt-in
contract — never a retrofit of the ordered format.

```Dart
final bytes = writeTagged({
  7: Uint8List.fromList([9]),
  1: Uint8List.fromList([1, 2]),
});                                            // sorted on write
final all = readTagged(bytes);                 // {1: [1, 2], 7: [9]}
final known = readTagged(bytes, TaggedOptions(knownTags: [1])); // {1: …} only

final fields = readAllFields(bytes);           // [ScribeTaggedField(1, …), ScribeTaggedField(7, …)]
final rewritten = writeAllFields(fields);      // unknown fields preserved, in order
```

- `writeTagged(Map<int, Uint8List>, {reservedTags:, maxMessageLength:})`
  sorts by tag and validates (tag ≤ 0 and reserved tags throw).
- `readTagged(bytes, [TaggedOptions])` returns a `tag → payload` map:
  `knownTags: null` returns all known tags; unknown and reserved entries
  are validated and skipped. A tag in both `knownTags` and
  `reservedTags` throws, as does tag 0 or out-of-order input.
  `maxMessageLength` caps the whole message when supplied.
- Preservation API: `readAllFields(bytes, {maxMessageLength:}) ->
  List<ScribeTaggedField>` returns *every* field in wire order;
  `writeAllFields(fields, {reservedTags:, maxMessageLength:})` writes in
  the given order (validating strictly-increasing positive tags — it does
  not sort; order is your preservation contract).
- Diagnostics: `scanTaggedFields(bytes) -> List<ScribeTaggedFieldInfo>`
  (`index`, `tag`, `offset`, `headerLength`, `payloadOffset`,
  `declaredLength`, `isTruncated`, `isOutOfOrder`).

### Safety limits

Two caps mirror .NET and apply everywhere a length is read from the wire:

- `ScribeOptions(maxArrayLength:, maxDepth:)` (both nullable) —
  defaults `defaultMaxArrayLength` = **1,000,000** items/bytes per
  prefixed read and `defaultMaxDepth` = **64** nested-model levels,
  resolved by `resolveOptions`.
- Pass options as the trailing argument to `serialize`/`deserialize`/
  `writeObject`/`readObject`/`serializedSize`, or set the cap directly:
  `WireReader(bytes, maxArrayLength)`.

Exceeding a cap throws `ScribeFormatError` — never an allocation attempt.
The test suite fuzzes truncations of the golden payloads: each either
parses or throws a typed StreamScribe error, never a crash.

### Diagnostics: baselines and inspection

```Dart
final baseline = dumpBaseline([doc, shape]);
verifyBaseline(baseline, [doc, shape]);        // throws ScribeFormatError listing drift
baselinesMatch(baseline, baseline);            // true (order/comment-insensitive)

final dump = inspect(player, bytes);           // annotated hex dump (String)
final rows = inspectEntries(player, bytes);    // List<ScribeInspectEntry>
```

- **Baselines** guard member orders as wire contracts: member removals,
  renumbers, union case-set changes and newly-required members fail
  verification; added optional members and new types pass — the identical
  evolution policy and text format as `ScribeDebug.DumpBaseline`.
  `verifyBaseline(text, roots)` throws `ScribeFormatError` listing every
  problem; `baselinesMatch(expected, actual)` compares two baseline texts
  ignoring line order and comments.
- **Inspect** produces the annotated dump: byte spans, decoded previews,
  absent-`when`/truncated markers, capped at 20,000 lines.
  `inspectEntries` returns the structured form — `ScribeInspectEntry { offset,
  endOffset, path, description, preview, isMarker }` (offsets are −1 for
  markers). Marker error text quotes this port's messages (the .NET dump
  quotes its own runtime's); float previews use Dart's formatting.

### JSON projection

`serializeJson(model, value, [JsonSerializeOptions])` /
`deserializeJson(model, json)` implement the shared JSON mapping for
model/union roots (`PlanLike` = `ModelDef | UnionDef`), plus
`serializeJsonUnion(union, value)` / `deserializeJsonUnion(union, json)`:

```Dart
final json = serializeJson(outer, value);
final parsed = jsonDecode(json) as Map<String, dynamic>;
parsed['Blob'];        // 'AQL6' — base64
parsed['Signal'];      // {'tag': 'JsonReading', 'value': {'Value': -7}}
final back = deserializeJson(outer, json) as Map<String, Object?>;
```

Mapping rules mirror `ScribeJson`: member names as keys, enums numeric,
`bytes` as base64, `guid`/`datetime`/`timespan`/`datetimeoffset` as ISO
strings, unions as `{"tag": CaseName, "value": {…}}` (deserializing to
`UnionValue`); `when`-absent members are omitted, `optional` members at
their default are omitted. `JsonSerializeOptions(indented: true)`
pretty-prints with two-space indent. `deserializeJson` accepts a `String`
or `Uint8List`, ignores unknown properties and keeps type defaults for
missing ones; literal `null` JSON yields `null`. Converter members and
non-finite floats are rejected in both directions, as are integers
outside the safe range. JSON `float16` reads back as a widened `double`
(like the other ports besides Rust).

### Schema IDL

`parseIdl(text) -> ScribeIdlDocument` (`models`, `enums`, `unions`) parses the
shared `.scribe` grammar (the same text the .NET CLI's `schema idl`
emits) into definitions that serialize and export like hand-built ones:

```Dart
final doc = parseIdl('''
enum Color : byte { Red = 1, Blue = 2 }
model Inner { 0: string note; 1: float score }
model Ping { 0: int32 seq }
union Signal { 1: Ping }
model Outer {
  0: int32 id
  1: Color kind
  2: bytes blob
  3: Inner inner
  4: Signal signal
  5: list<int32> values
  6: bool armed
  7: uint32 flags (bitOffset=0, bitWidth=3)
  7: uint32 mode (bitOffset=3, bitWidth=5)
  8: int32 extra (when="armed == true")
  9: string tail (optional)
}
''');
final defined = defineModel(doc.models.firstWhere((m) => m.name == 'Outer'));
```

Unknown types, unknown options, duplicate orders and union cases that
aren't declared models are all `ScribeFormatError`s.

### Exporting schemas

The `schema` functions mirror .NET's `ScribeSchema` outputs byte-for-byte.
Every exporter takes a `PlanLike` (`ModelDef` or `UnionDef`) and returns a
`String`:

- `toJsonSchema` — JSON Schema (draft 2020-12) of the JSON projection
- `toTypeScript`, `toPython`, `toGo`, `toRust`, `toDart`, `toKotlin` —
  annotated model definitions in each language
- `toCSharp` — C# classes with `[ScribeField]` attributes (unions emit
  `[ScribeSerializable]` + `[ScribeUnionCase(tag, typeof(Case))]` on an
  abstract partial class)
- `toProto` — protobuf messages
- `toTypeScriptModel`, `toPythonModel`, `toGoModel` — the *annotated
  StreamScribe model* forms for those ecosystems

### Error handling

Failures are thrown, with this taxonomy (note the split — it mirrors
.NET's `ScribeSerializationException` vs `EndOfStreamException`):

| Type | Meaning |
|---|---|
| `ScribeTruncatedInputError` (implements `Exception`, **not** a `ScribeFormatError`) | input ended before the value was complete |
| `ScribeFormatError` (implements `Exception`, has `message`) | malformed data, schema problems, cap violations |
| `ContextNullError extends ScribeFormatError` | stream context required but not provided (e.g. `buildImmutableStream()` with no context) |
| `PointerOverflowError extends ScribeFormatError` | cursor move outside the buffer |
| `ScribeHandshakeError extends ScribeFormatError` | layout fingerprint mismatch (`ensureCompatible`) |

```Dart
try {
  final row = deserialize(player, bytes);
} on ScribeTruncatedInputError catch (e) {
  // incomplete payload — ask the peer to retransmit / read more
} on ScribeFormatError catch (e) {
  // malformed for this schema — e.message mirrors the .NET texts
}
```

Message strings mirror the .NET texts, so cross-port log grepping works.

## Runtime values

Rows are `Map<String, Object?>`. Readers produce these canonical Dart
forms by wire type:

| Wire type | Dart value |
|---|---|
| `bool` | `bool` |
| `byte`, `sbyte`, `int16`, `uint16`, `int32`, `uint32`, `int64`, `char` | `int` (char: one-code-unit `String`) |
| `uint64` | `BigInt` (writes also accept `int`) |
| `float16`, `float32`, `float64` | `double` |
| `string` | `String` |
| `bytes` | `Uint8List` |
| `guid` | `ScribeGuid` (writes also accept the canonical string) |
| `datetime` | UTC `DateTime` (wire: Unix milliseconds — sub-millisecond precision truncates, per WIRE-SPEC §2) |
| `timespan` | `int` (.NET ticks, 100ns units) |
| `datetimeoffset` | `ScribeDateTimeOffset` (clock ticks + offset minutes) |
| `decimal` | `ScribeDecimal` (writes also accept decimal strings/numbers) |
| `enum` | the underlying integral value (`int`, or `BigInt` for `uint64`) |
| `array` | `List` |
| `model` | nested row map |
| `union` | `UnionValue(tag, value)` (writes also accept a `{'tag': …, 'value': …}` map) |
| `custom` | whatever the converter returns (see [Custom converters](#custom-converters)) |

Writers are lenient the other way (any integral `num` where it fits, a
`String` for GUID members, integral/string values for decimals, a Unix-ms
`num` for `datetime`), matching the other ports. Length prefixes,
endianness, integer formats (varint, 24/48-bit, seven-bit), text encodings
(UTF-8/ASCII/Latin-1/UTF-16), bit-field packing, `countFrom`, `when`
conditions, trailing `optional` members, `padAfter`, fixed-length members,
custom/named converters, unions, message framing (configurable
prefix/endian, optional per-frame LZ4, sync **and** async), and tagged
envelopes with unknown-field preservation are all supported — see
[Defining models with your classes](#defining-models-with-your-classes).

## Direct stream operations (no models)

`WireWriter`/`WireReader` give the low-level append/cursor surface (every
primitive write/read, varints, length prefixes, GUID/datetime/timespan/
decimal helpers, `crc32()`/`crc32C()`). `MutableStream` is the fluent
one-cursor read/write stream, `ImmutableStream` the read-only copy, and
`StreamBuilder` the consume-once factory — mirroring the .NET
`IMutableStream`/`IImmutableStream`/`IStreamBuilder` layer. Bit-packing
helpers, bitwise helpers, `InteractivePointer`, and chunk partitioning
round out the low-level surface.

### Two-object style: `WireWriter` / `WireReader`

```Dart
import 'package:streamscribe/streamscribe.dart';

final writer = WireWriter();
writer.writeInt32BigEndian(0x01020304);
writer.writeUInt16LittleEndian(0x0506);
writer.writeInt8(-5);
writer.writeStringU8('hi');
writer.writeStringU16('hé', Endian.big);
writer.writeStringU32('x', Endian.little);
writer.writeHalf(1.5);

final reader = WireReader(writer.toBytes());
expect(reader.readInt32BigEndian(), 0x01020304);
expect(reader.readStringU16(Endian.big), 'hé');
expect(reader.readHalf(), 1.5);
expect(reader.atEnd, isTrue);
expect(reader.tryReadUInt8(), isNull);
```

- **Writer**: `writeBoolean`, `writeUInt8`, `writeInt8`, `writeInt16`/`writeUInt16`, `writeCharCodeUnit`,
  `writeInt32`/`writeUInt32`, `writeInt64`/`writeUInt64` (accept `int` or
  `BigInt`), `writeSingle`/`writeDouble`, `writeFloat16`/`writeHalf`,
  `writeUInt24`/`writeInt24`, `writeUInt48`/`writeInt48`,
  `writeVarUInt32`/`writeVarInt32`, `writeSevenBitEncodedInt`,
  `writeLengthPrefix`, `writeGuid`, `writeDecimal`, `writeDateTime`,
  `writeDateTimeUtc`, `writeTimeSpan`, `writeDateTimeOffset`,
  `writeStringU8/U16/U32` (the .NET caps/messages apply — a 256-char U8
  string throws), `writeBytes`/`writeSpan`, `writeFixedBytes`,
  `writePadding(count, [fill])`, `fillWith(v)` (replace everything written
  so far), `crc32()`/`crc32C()` over the bytes written so far, and
  `length`, `bytesSoFar()`, `toBytes()`. Every multi-byte writer takes an
  optional `Endian` (default little) and has `…BigEndian`/`…LittleEndian`
  suffixed and `…Native` forms.
- **Reader**: the matching `read*` methods, plus `readLengthPrefix`,
  `readGuid`, `readDecimal`, `readDateTime`/`readDateTimeUtc`,
  `readTimeSpan`, `readDateTimeOffset`, `readStringU8/U16/U32`,
  `readBytesExact(n)`, `readFixedBytes(n)`, `byteAt(i)`, `toBytes()` (a
  copy of the whole buffer), `crc32()`/`crc32C()` over the whole buffer,
  and the suffixed/native forms. `length`, `position`, `remaining`,
  `atEnd` are getters.
- **Cursor and bounds**: `position` is a getter/setter (`moveTo`/`moveBy`
  throw `PointerOverflowError` outside the buffer and leave the cursor
  unmoved), `skip(n)`/`skipBytes(n)`, `alignRead(n)` (advances to the next
  `n`-byte boundary and returns how many bytes it skipped),
  `tryReadUInt8()`/`tryReadBytes(n)` are atomic — they return `null` and
  do not advance when too few bytes remain. `readInto(dest)` fills a buffer
  and returns the byte count; `readExactly(dest)` throws the standard
  "Cannot read N bytes…" `ScribeTruncatedInputError` on short input.
  `WireReader(bytes, [maxArrayLength])` bounds length-prefixed reads
  (default 1,000,000, as in .NET); `checkLength(count)` enforces it.

### One-object style: `MutableStream` / `ImmutableStream` / `StreamBuilder`

```Dart
final stream = createMutableStream();
stream.writeUInt32LittleEndian(0x11223344).writeStringU8('Ok');  // fluent: writes return the stream
stream.moveTo(0);
expect(stream.readUInt32LittleEndian(), 0x11223344);
stream.moveTo(0).writeUInt16LittleEndian(0x5566);  // overwrite at the cursor, no insert
expect(stream.toBytes().sublist(0, 2), [0x66, 0x55]);
expect(stream.length, 7);
stream.fillWith(0xee);                              // replace every byte
final copy = stream.clone();                        // independent copy
final slice = stream.slice(2, 2);                   // ImmutableStream over a copy
expect(stream.equals(stream.toBytes()), isTrue);
```

- `MutableStream([initial])` / `createMutableStream()` carry the **entire**
  writer+reader surface above at one cursor: writes overwrite at the
  cursor inside existing content and append at the end; every write
  returns `this` for chaining. `length`, `position` (setter =
  `moveTo`, throws `PointerOverflowError`), `remaining`, `atEnd`,
  `byteAt(i)`, `bytesSoFar()`, `iterateBytes()`, `crc32()`/`crc32C()`
  (over `toBytes()`), `clone()`, `slice(offset, count) -> ImmutableStream`,
  `equals(other)` (stream or bytes), `alignRead`, `skip`/`skipBytes`.
- `ImmutableStream(bytes)` / `createImmutableStream(bytes)` — a private
  **copy** of the bytes, everything readable inherited from `WireReader`,
  plus `slice`/`clone`/`equals`.
- `StreamBuilder.getInstance().withContext(bytes).buildMutableStream()` /
  `buildImmutableStream()` — **consume-once**: rebuilding a mutable stream
  from a spent builder yields an empty one, while `buildImmutableStream()`
  with no context set throws `ContextNullError`. The static factories
  `StreamBuilder.createMutable([initial])` and
  `StreamBuilder.createImmutable(bytes)` mirror .NET's `StreamBuilder`
  statics, and the free functions `createMutableStream`,
  `createImmutableStream`, `createStreamBuilder` are also exported.

### Endianness

Every multi-byte primitive takes an optional `Endian` (default
`Endian.little`, the wire default). The suffixed forms
(`writeInt32BigEndian`, `readUInt64LittleEndian`, … — 16 pairs) and the
`…Native` forms (host order, via the `hostEndian` constant) cover the
.NET extension-method spellings. `parseEndian(name)` maps `'big'` to big
and everything else to little; `isLittleEndian(e)` tests a value.

### Checksums

Free functions `crc32(bytes)` (IEEE) and `crc32c(bytes)` (Castagnoli) —
`crc32(utf8.encode('123456789')) == 0xcbf43926`. They're also methods:
`WireWriter.crc32()`/`crc32C()` over the bytes written so far,
`WireReader.crc32()`/`crc32C()` over the whole buffer, and the same on
the stream types.

### Bit packing and bitwise helpers

LSB-first, mirroring .NET `BitPack` (all range-checked, throwing
`ScribeFormatError`):

```Dart
packUInt32([(5, 3), (3, 2)]);        // 29  — (value, width) pairs
unpackUInt32(29, [3, 2]);            // [5, 3]
getBits(29, 3, 2);                   // 3
setBits(0, 4, 3, 5);                 // 80
maskUInt32(3);                       // 7
getSignedBits(5, 0, 3);              // -3
setSignedBits(0, 0, 3, -3);          // 5
packUInt64([(BigInt.from(5), 3), (BigInt.from(7), 3)]);  // BigInt.from(61)
```

The 64-bit twins (`getBits64`, `setBits64`, `getSignedBits64`,
`setSignedBits64`, `packUInt64`, `unpackUInt64`, `maskUInt64`) work on
`BigInt`. The generic bitwise helpers dispatch on `int` vs `BigInt`:
`clearBit`, `setBit`, `isBitSet`, `extractValue`, `insertValue`,
`hasFlag`, `setFlag`, `clearFlag`, `hasNoFlag` (e.g.
`expect(clearBit(0xff, 1), 0xfd)`, `expect(setBit(BigInt.zero, 40),
BigInt.one << 40)`).

### Chunking buffers

```Dart
final data = Uint8List.fromList([for (var i = 0; i < 10; i++) i]);
final chunks = generateChunks(4, data).toList();
chunks.map((c) => c.position);        // [0, 4, 8] — source offsets
chunks.map((c) => c.data.length);     // [4, 4, 2]
```

- `generateChunks(size, data)` — sync zero-copy views (`Uint8List`
  sublist views) as `MemoryChunk(data:, position:)`.
- `generateChunksAsyncEnumerable(size, Stream<int>)` — streaming version
  for byte streams: yields copied full chunks plus a final partial chunk.
- `generateChunksAsync(size, data)` — collects the sync form into a
  `Future<List<MemoryChunk>>`.
- Size `<= 0` throws `ScribeFormatError` eagerly.

### The interactive pointer

`InteractivePointer(start, stop)` is a bounded integer cursor
(`current`, `start`, `stop` getters): `advance()`, `regress()`,
`setOffset(n)`, `setPosition(n)`, `setBoundaries(a, b)`,
`setStartBoundary(n)`, `setStopBoundary(n)`. Moves outside
`[start, stop]` throw `PointerOverflowError` and leave the cursor unmoved;
shrinking the bounds past the cursor throws `ScribeFormatError`.

### Name mapping from .NET

| .NET | Dart |
|---|---|
| `ScribeSerializer.Serialize/Deserialize` (typed) | `serialize` / `deserialize` (schema rows) |
| `SerializeTo` / span APIs | `serialize` returns a fresh `Uint8List`; `deserialize` accepts any `Uint8List` (sublist views are zero-copy where the reader keeps the view) |
| `IMutableStream` / `IImmutableStream` / `IStreamBuilder` | `MutableStream` / `ImmutableStream` / `StreamBuilder` |
| `IWriteContext` / `IReadContext` extensions | methods on `WireWriter` / `WireReader` |
| `BitPack` / `*BitwiseExtensions` | `packUInt32…` / `clearBit…` (top-level functions) |
| `MemoryPartitioner` / `MemoryChunk` | `generateChunks` (+ async variants) / `MemoryChunk` |
| `IInteractivePointer` | `InteractivePointer` |
| `ScribeDebug` | `debug` functions (`inspect`, `dumpBaseline`, …) + `layout` functions |
| `EndOfStreamException` | `ScribeTruncatedInputError` |

## Parity with the .NET implementation

**Full parity for the wire format and everything built on it.** Every
golden vector (G1–G8, 9 files) decodes and re-encodes byte-identically; all
six .NET golden layout hashes reproduce exactly; baselines use the
identical text format and evolution policy; `inspect` mirrors the .NET
annotated dump; schema exports follow the same contract as `ScribeSchema`.
For the low-level layer, every .NET public type has a Dart counterpart
(see the [name mapping](#name-mapping-from-net)):

| .NET area | Dart status |
|---|---|
| `ScribeSerializer` + schema models | `serialize`/`deserialize` (+ `writeObject`/`readObject`/`serializedSize`, union root forms) — full parity, byte-identical both ways (schema API only; Dart has no reflection backend to mirror) |
| Stream contexts (`IWriteContext`, `IReadContext`, `IMutableStream`, `IImmutableStream`, `StreamBuilder`) | `WireWriter`, `WireReader`, `MutableStream`, `ImmutableStream`, `StreamBuilder` — full parity incl. overwrite-at-cursor, `fillWith`, consume-once builder |
| `ScribeExtensions` (endian-unified, native, 24/48-bit, varints, U8/U16/U32 strings, Half/Guid/DateTime, skip/padding/align, CRC32/CRC32C, `ReadInto`/`ReadExactly`, `Slice`) | methods on the above classes — full parity |
| `BitPack`, `*BitwiseExtensions`, `MemoryPartitioner`/`MemoryChunk`, `IInteractivePointer` | `packUInt32…`, `clearBit…`, `generateChunks…`, `InteractivePointer` — full parity |
| Converters (CRC32, LZ4, Brotli, named registry) | `crc32Converter`, `lz4Converter`, `makeBrotliConverter` (pluggable codec), `registerConverter` — full parity (see codec note below) |
| Framing, tagged envelopes, handshake (`ScribeProtocol`) | sync + async (`Stream`) framing incl. configurable length prefix and LZ4 frames, `writeTagged`/`readTagged` + preservation forms, `layoutHash`/`fingerprint`/`ensureCompatible` — full parity |
| Diagnostics (`ScribeDebug`: layout, hash, baseline, inspect), `ScribeSchema` | `dumpLayout`, `layoutHash`, `dumpBaseline`/`verifyBaseline`/`baselinesMatch`, `inspect`/`inspectEntries`, `scanFrames`/`scanTaggedFields`, `toJsonSchema`/`toTypeScript`/`toPython`/`toGo`/`toRust`/`toDart`/`toKotlin`/`toCSharp`/`toProto` — full parity |
| JSON projection (`ScribeJson`), schema IDL (`ScribeIdl`) | `serializeJson`/`deserializeJson`, `parseIdl` — full parity |
| Source generator + analyzer + code fixes (compile-time layer, SS1001–SS1016) | Partially ported (3.3.1): the `streamscribe_generator` build_runner builder generates model definitions and converters from `@ScribeModel`/`@ScribeField` annotations; there is no analyzer diagnostic layer, and schema validation still happens at `defineModel` time. |
| `streamscribe` CLI tool | **Not ported as a binary** — its operations (inspect/schema/baseline/handshake/IDL) are library functions above; wrap them in your own command/CI step. |
| `IBufferWriter<byte>` / span-pinning fast paths (`SerializeToSpan`, `Deserialize<T>(ReadOnlySpan)`) | **Adapted** — `serialize` returns a fresh `Uint8List`, `deserialize` accepts any `Uint8List` (including `sublistView` slices); chunk views from `generateChunks` are zero-copy. |
| Async framing (`Stream`/`PipeReader`, cancellation tokens) | **Full parity, Dart-style** — `Stream<Uint8List>` sources and chunk sinks; cancelling the subscription is the cancellation mechanism. |
| Legacy reversed string encodings (`WriteStringBigEndian/LittleEndian`, `[Obsolete]` in .NET) | **Adapted** — use `writeStringU16/U32` with an explicit `Endian`. |

Remaining by-platform-shape notes:

- **Brotli** needs an explicit codec: Dart's SDK has none. Pass one to
  `makeBrotliConverter([maxArrayLength, codec])` (e.g. backed by a WASM
  Brotli build). Compressed bytes must be valid Brotli — encoders are not
  byte-identical across implementations, decoders are interoperable both
  ways. The bundled default converter throws clearly when used without a
  codec.
- **LZ4** compression uses a hash-table match finder; compressed bytes
  are valid LZ4 blocks that every StreamScribe decoder reads, but are not
  byte-identical to the .NET encoder's output. (Decoders are byte-exact
  both ways.)
- **`datetime` precision is milliseconds** (the wire form is Unix
  milliseconds, WIRE-SPEC §2): `DateTime` values with microsecond
  components truncate on write. `timespan` values are raw .NET tick
  counts (also accepts `BigInt` on write).
- **Fixed-length strings** without a NUL read back as `''` (the
  TypeScript/Go behavior; .NET/Rust use the whole payload) — see
  [Length framing](#length-framing-fixed-size-and-padding).
- **JSON `float16`** reads back as a widened `double` (the Rust port
  returns canonical bits instead).
- Truncated/malformed marker text in `inspect` quotes this port's error
  messages; float previews use Dart's formatting and may differ in edge
  cases from .NET's.

## API summary

- **Annotated models (3.3.1)**: `@ScribeModel`, `@ScribeField`,
  `@ScribeIgnore`, `@ScribeConverterAttribute`,
  `@ScribeEnum`/`@ScribeEnumValue`,
  `@ScribeUnionCases`/`@ScribeUnionCase` annotation classes; the
  `streamscribe_generator` package turns them into `<model>ModelDef()`,
  row converters and `toScribeBytes()`/`FromScribeBytes` helpers
- **Direct streams**: `WireWriter`, `WireReader`, `MutableStream`,
  `ImmutableStream`, `StreamBuilder`, `createMutableStream`,
  `createImmutableStream`, `createStreamBuilder` (+ the `StreamBuilder`
  static factories)
- **Bit helpers**: `packUInt32`, `packUInt64`, `unpackUInt32`,
  `unpackUInt64`, `getBits`, `getBits64`, `setBits`, `setBits64`,
  `getSignedBits`, `getSignedBits64`, `setSignedBits`, `setSignedBits64`,
  `maskUInt32`, `maskUInt64`; `clearBit`, `setBit`, `isBitSet`,
  `extractValue`, `insertValue`, `hasFlag`, `setFlag`, `clearFlag`,
  `hasNoFlag`
- **Chunks & pointer**: `generateChunks`, `generateChunksAsync`,
  `generateChunksAsyncEnumerable`, `MemoryChunk`, `InteractivePointer`
- **Models (schema)**: `defineModel`, `serialize`, `deserialize`,
  `writeObject`, `readObject`, `serializedSize`, `writeModel`, `readModel`,
  `serializeUnion`, `deserializeUnion`
- **Diagnostics**: `dumpLayout`, `layoutHash`, `fingerprint`,
  `ensureCompatible`, `stableTypeName`, `canonicalWhen`, `dumpBaseline`,
  `verifyBaseline`, `baselinesMatch`, `inspect`, `inspectEntries`
- **Schema export**: `toJsonSchema`, `toTypeScript`, `toPython`, `toGo`,
  `toRust`, `toDart`, `toKotlin`, `toCSharp`, `toProto`,
  `toTypeScriptModel`, `toPythonModel`, `toGoModel`
- **JSON & IDL**: `serializeJson`, `serializeJsonUnion`, `deserializeJson`,
  `deserializeJsonUnion`, `JsonSerializeOptions`, `bytesToBase64`,
  `base64ToBytes`, `parseIdl`, `ScribeIdlDocument`
- **Low-level codecs**: `crc32`, `crc32c`, `encodeLz4Block`,
  `decodeLz4Block`, `float16ToBits`/`float16FromBits`, `ScribeDecimal`,
  `scribeDecimalFromBits`, `ScribeGuid`, `guidToBytes`, `encodeText`/
  `decodeText`, `decodeFixedText`, `hostEndian`
- **Framing**: `writeMessageFrame`, `readMessageFrames`, `scanFrames`,
  `compressFramePayload`, `decompressFramePayload`,
  `writeMessageFrameAsync`, `writeMessageAsync`, `readMessageFrameAsync`,
  `readMessageFramesAsync`, `readMessagesAsync`;
  types `ScribeFramingOptions`, `ScribeFrameLengthPrefix`, `ScribeFrameCompression`,
  `ScribeFrameInfo`, `ChunkSink`, `ChunkSource`
- **Tagged**: `writeTagged`, `readTagged`, `readAllFields`,
  `writeAllFields`, `scanTaggedFields`; types `TaggedOptions`,
  `ScribeTaggedField`, `ScribeTaggedFieldInfo`
- **Converters**: `crc32Converter`, `lz4Converter`, `makeLz4Converter`,
  `makeBrotliConverter`, `BrotliCodec`, `registerConverter`,
  `resolveNamedConverter`, `ScribeConverter`, `ConverterContext`
- **Errors**: `ScribeFormatError`, `ScribeTruncatedInputError`,
  `ContextNullError`, `PointerOverflowError`, `ScribeHandshakeError`,
  `defaultMaxArrayLength`, `defaultMaxDepth`
- **Types**: `ModelDef`, `FieldDef`, `TypeOptions`, `UnionDef`,
  `UnionValue`, `EnumDef`, `Endian`, `LengthPrefixName`, `ScribeTextEncoding`,
  `IntFormat`, `ScribeOptions`, `ResolvedOptions`, `resolveOptions`,
  `PlanLike`, `ScribeDecimal`, `ScribeGuid`, `ScribeDateTimeOffset`

## 3.3.1 additions

- **Annotated models (language-level API)**: `@ScribeModel` /
  `@ScribeField` and friends (see [Annotated
  models](#defining-models-with-your-classes)), with the new
  `streamscribe_generator` build_runner package generating
  `.scribe.g.dart` parts. Runtime unchanged.

## 3.3.0 additions

- **Frame compression**: `ScribeFramingOptions(compression: ScribeFrameCompression.lz4)`
  wraps each frame payload (VarUInt32 original length + VarUInt32
  compressed length + LZ4 block) in the sync and async framing helpers;
  `compressFramePayload`/`decompressFramePayload` are exported. Default
  remains none.
- **JSON projection**: `serializeJson`/`deserializeJson` (+ union variants
  and `JsonSerializeOptions(indented:)`) for model/union roots (member
  names, `when` omitted when false, `optional` omitted at default, unions
  as `{tag, value}`, base64 bytes, ISO string times/guids; converter
  members and non-finite floats error).
- **Schema IDL**: `parseIdl(text)` parses the `.scribe` grammar into an
  `ScribeIdlDocument` whose definitions serialize and feed every exporter.
- **Tagged preservation**: `readAllFields`/`writeAllFields` round-trip
  unknown fields in wire order.

## Build and test

```sh
dart analyze
dart test
```

Requires Dart SDK `>=3.0.0 <4.0.0`; zero runtime dependencies (the test
suite uses `package:test`, a dev dependency — run `dart pub get` first).
The suite (`test/golden_test.dart`, 48 tests) decodes the nine frozen
vectors in `testdata/golden/` (byte-exact copies of the .NET fixtures —
the source of truth for the format) and re-encodes them byte-identically,
then covers layout hashing (including the six .NET golden hashes), schema
export, baselines, inspection, framing (sync, async over 1-byte chunks,
prefix variants, LZ4 frames), tagged envelopes and preservation,
converters (CRC32/LZ4/named registry; Brotli with no codec), the direct
stream operations documented above, the JSON projection, the IDL, and
truncation handling. If a vector ever changes, the protocol changed —
ports never change it independently.

Typical editor settings are committed in `.editorconfig`; see
`CONTRIBUTING.md` for the project standards (documented public API,
golden-vector coverage for wire changes).

## Project layout

Standard pub package layout: the public API is the barrel library
`lib/streamscribe.dart`, which re-exports the implementation modules in
`lib/src/` (one topic per file), with the test suite in `test/` and the
golden vectors in `testdata/`. The package publishes as `streamscribe`
on pub.dev. The code-generation front-end lives in the
`streamscribe_generator/` subpackage of this repo (separate pub.dev
package, published after `streamscribe`): annotation classes for
annotated models are in `lib/src/annotations.dart`.

```
lib/streamscribe.dart   barrel library (re-exports src/)
lib/src/
  types.dart      Endian/LengthPrefixName/ScribeTextEncoding/IntFormat, ModelDef/FieldDef/TypeOptions/UnionDef/EnumDef/UnionValue, ScribeConverter, options
  errors.dart     ScribeFormatError, ScribeTruncatedInputError, ContextNullError, PointerOverflowError, caps
  writer.dart     WireWriter (append-only byte accumulation, all primitive codecs)
  reader.dart     WireReader (bounded sequential reads, cursor movement, try-reads)
  stream.dart     MutableStream / ImmutableStream / StreamBuilder (+ factories)
  primitives.dart scalar member codecs (formats, defaults, value coercion)
  text.dart       string encodings (UTF-8/ASCII/Latin-1/UTF-16) + fixed-text cut
  bitfields.dart  model bit-group packing (wire section 6)
  bitpack.dart    BitPack helpers (pack/unpack/get/set bits, LSB-first)
  bitwise.dart    clear/set/extract/flag helpers (int + BigInt)
  chunks.dart     MemoryChunk + generateChunks (+ async streaming)
  pointer.dart    InteractivePointer (bounded cursor)
  typed.dart      typed-value codec (strings/bytes/collections/nested dispatch)
  when.dart       `when` condition evaluation
  model.dart      defineModel + schema serialize/deserialize walk (+ union entry points)
  unions.dart     serializeUnion/deserializeUnion root forms
  converters.dart CRC32 converter + named registry
  crc32.dart      IEEE CRC-32 and CRC-32C (Castagnoli)
  lz4.dart        LZ4 block codec + converter
  brotli.dart     Brotli converter (pluggable codec)
  framing.dart    sync + async message framing and tagged envelopes
  layout.dart     layoutHash, fingerprint/handshake, dumpLayout, stable names
  schema.dart     JSON Schema + TypeScript/Python/Go/Rust/Dart/Kotlin/C#/proto export
  debug.dart      baselines + inspect (annotated dump)
  json.dart       JSON projection (serializeJson/deserializeJson)
  idl.dart        schema IDL parser (parseIdl)
  annotations.dart @ScribeModel/@ScribeField/... annotation classes (read by streamscribe_generator)
  decimal.dart, float16.dart, guid.dart, times.dart, bytes.dart   leaf codecs
streamscribe_generator/   build_runner generator package (.scribe.g.dart parts; own pubspec/README/example)
test/golden_test.dart     golden vectors + full parity suite (48 tests)
testdata/golden/*.bin     frozen .NET wire vectors
```

## Part of the StreamScribe family

This is the Dart port of [StreamScribe](https://github.com/mar3ksoftware/StreamScribe) (.NET),
developed at [mar3ksoftware/StreamScribe.Dart](https://github.com/mar3ksoftware/StreamScribe.Dart).
This package (`streamscribe`) is published on [pub.dev](https://pub.dev/packages/streamscribe);
the companion generator `streamscribe_generator` is published on
[pub.dev](https://pub.dev/packages/streamscribe_generator) as well (see also the
[generator README](streamscribe_generator/README.md) in this repository).
Each language port lives in its own repository and publishes independently;
the wire format is shared, defined by the WIRE-SPEC and golden vectors in the .NET repo,
and ports never change it independently.

- **.NET** — [StreamScribe](https://github.com/mar3ksoftware/StreamScribe) on
  [NuGet](https://www.nuget.org/packages/StreamScribe) (tool:
  [StreamScribe.Tool](https://www.nuget.org/packages/StreamScribe.Tool))
- **TypeScript** — [StreamScribe.TypeScript](https://github.com/mar3ksoftware/StreamScribe.TypeScript)
  on [npm](https://www.npmjs.com/package/@mar3ksoftware/streamscribe)
- **Python** — [StreamScribe.Python](https://github.com/mar3ksoftware/StreamScribe.Python)
  on [PyPI](https://pypi.org/project/streamscribe/)
- **Go** — [StreamScribe.Go](https://github.com/mar3ksoftware/StreamScribe.Go) on
  [pkg.go.dev](https://pkg.go.dev/github.com/mar3ksoftware/streamscribe-go/v3)
- **Dart** — [StreamScribe.Dart](https://github.com/mar3ksoftware/StreamScribe.Dart) on
  [pub.dev](https://pub.dev/packages/streamscribe) (generator:
  [streamscribe_generator](https://pub.dev/packages/streamscribe_generator))
- **Rust** — [StreamScribe.Rust](https://github.com/mar3ksoftware/StreamScribe.Rust) on
  [crates.io](https://crates.io/crates/streamscribe) (derive macro:
  [streamscribe-derive](https://crates.io/crates/streamscribe-derive), API docs:
  [docs.rs](https://docs.rs/streamscribe))
- **Java** — [StreamScribe.Java](https://github.com/mar3ksoftware/StreamScribe.Java) on
  [Maven Central](https://central.sonatype.com/artifact/io.github.mar3ksoftware/streamscribe)

All ports additionally ship the same 30-case cross-language conformance corpus
(`testdata/conformance/corpus.json`; see `CONFORMANCE.md` / `CONVENTIONS.md` in each repo) and verify byte-identical
output against it.

## License

GPL-3.0-only — see `LICENSE`. (Same license as the .NET implementation;
if that matters for your project, open an issue to discuss.)
