# Changelog

All notable changes to the Dart port are recorded here. Version
numbers track the StreamScribe family (.NET source of truth); the
wire format is frozen — see docs/WIRE-SPEC.md in the .NET repo.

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
