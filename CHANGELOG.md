# Changelog

All notable changes to the Dart port are recorded here. Version
numbers track the StreamScribe family (.NET source of truth); the
wire format is frozen — see docs/WIRE-SPEC.md in the .NET repo.

## 3.3.1

- **Breaking (naming alignment, see `CONVENTIONS.md`):** public types renamed to the canonical cross-language names: `FrameCompression` → `ScribeFrameCompression`, `FrameInfo` → `ScribeFrameInfo`, `FrameLengthPrefix` → `ScribeFrameLengthPrefix`, `FramingOptions` → `ScribeFramingOptions`, `IdlDocument` → `ScribeIdlDocument`, `InspectEntry` → `ScribeInspectEntry`, `TaggedField` → `ScribeTaggedField`, `TaggedFieldInfo` → `ScribeTaggedFieldInfo`, `TextEncoding` → `ScribeTextEncoding`, `TruncatedInputError` → `ScribeTruncatedInputError`. The 3.3.0 names no longer exist; update references.

Language-level annotations (new): `@ScribeModel` / `@ScribeField`
(with `type`, `endian`, `format`, `lengthPrefix`, `textEncoding`,
`fixedLength`, `bitOffset`/`bitWidth`, `when`, `countFrom`,
`optional`, `padAfter`), `@ScribeIgnore`,
`@ScribeConverterAttribute`, `@ScribeEnum` / `@ScribeEnumValue`, and
`@ScribeUnionCases` / `@ScribeUnionCase` annotation classes in
`lib/src/annotations.dart`. The companion `streamscribe_generator`
package (in this repo, published alongside) turns them into
`.scribe.g.dart` parts at `build_runner` time: a
`<model>ModelDef()` function, `<model>ToRow` / `<model>FromRow`
converters, a `<Class>Scribe` extension with `toScribeBytes()`, and
`<model>FromScribeBytes()` — over the existing codec, byte-identical
to the equivalent hand-built `defineModel` schema. Runtime unchanged;
no wire-format changes.

## 3.3.0

Initial Dart port, byte-compatible with StreamScribe 3.3.0 (.NET):

- Full model codec (`serialize`/`deserialize`/`writeObject`/`readObject`,
  `defineModel` validation, bit fields, `when`, `CountFrom`, trailing
  `optional`, `PadAfter`, fixed lengths, all `ScribeFormat` integer
  encodings, unions, custom and named converters incl. CRC-32 and LZ4).
- Direct stream surface: `WireWriter`/`WireReader`, `MutableStream`,
  `ImmutableStream`, `StreamBuilder`, BitPack/bitwise helpers,
  `InteractivePointer`, chunk partitioners.
- Framing: configurable length prefixes, LZ4 frame compression,
  async stream framing, tagged envelopes with unknown-field
  preservation (`readAllFields`/`writeAllFields`), frame/tag scanners.
- Layout fingerprinting (`layoutHash`/`fingerprint`, parity with
  .NET golden hashes), `dumpLayout`, wire baselines, `inspect`/
  `inspectEntries`.
- Schema export (JSON Schema, TypeScript/Python/Go/Rust/Dart/Kotlin,
  C#, proto3) plus annotated model generators
  (`toTypeScriptModel`/`toPythonModel`/`toGoModel`).
- JSON projection (`serializeJson`/`deserializeJson`) and the schema
  IDL parser (`parseIdl`).
- Brotli members via a caller-supplied `BrotliCodec`
  (`makeBrotliConverter`); Dart has no bundled Brotli codec.
