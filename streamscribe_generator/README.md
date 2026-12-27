# StreamScribe Generator for Dart

[![License: GPL-3.0](https://img.shields.io/badge/License-GPL--3.0-blue.svg)](LICENSE)

**build_runner code generation for [StreamScribe](https://pub.dev/packages/streamscribe) annotated models.**

Annotate your classes with `@ScribeModel` / `@ScribeField` (from
`package:streamscribe/streamscribe.dart`) and this builder generates a
`.scribe.g.dart` part per library containing, for every annotated class:

- a `<model>ModelDef()` function returning the validated `ModelDef`
  schema (usable wherever a hand-built `defineModel(...)` schema works),
- `<model>ToRow` / `<model>FromRow` converters between your class and
  the runtime row map,
- a `<Class>Scribe` extension with `toScribeBytes([ScribeOptions?])` and a
  `copyWith(...)` over the serialized fields (omitted fields keep their
  current values; like freezed without a sentinel, nullable fields cannot
  be reset to null through it),
- a top-level `<model>FromScribeBytes(bytes, [options])` function.

Enums used as field types get `<enum>EnumDef()`, `<enum>EnumToValue`
and `<enum>EnumFromValue`. Union roots annotated with
`@ScribeUnionCases` get `<root>UnionDef()`, `<root>ToUnionValue`,
`<root>FromUnionValue`, plus freezed-style `when`/`maybeWhen` helpers
on the root (`extension <Root>When`). The generated `<Class>Scribe`
extension also carries a `copyWith` over the serialized fields
(omitted fields keep current values). The generated code runs over the ordinary
`streamscribe` codec, so bytes are identical to the equivalent
hand-built schema — the wire format is the shared StreamScribe format
(byte-compatible with the .NET implementation).

## Setup

```yaml
dependencies:
  streamscribe: ^3.3.1

dev_dependencies:
  build_runner: ^2.4.0
  streamscribe_generator: ^3.3.1
```

Annotate a model class, add the part directive, and build:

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
  final bytes = player.toScribeBytes();
  final back = playerFromScribeBytes(bytes);
  assert(back.name == 'Ada' && back.mode == Mode.fast);
}
```

```sh
dart run build_runner build
dart run example/player.dart   # after saving the snippet as example/player.dart
```

## Rules and constraints

- **Part files share the library's imports.** The generated code uses
  `Uint8List` (`dart:typed_data`) and the `streamscribe` types
  (`ModelDef`, `FieldDef`, `ScribeOptions`, `ScribeFormatError`, …), so
  the annotated library must import both. This is the usual part-file
  rule, not a generator requirement.
- **Named-parameter constructor.** `FromRow` reconstruction calls the
  model constructor with named arguments matching the field names, so
  construct models with a named-parameter constructor whose parameter
  names equal the field names (nullable/`when`-gated fields may be
  optional parameters).
- **Every serialized field needs `@ScribeField(order: …)`;**
  unannotated fields are ignored, `@ScribeIgnore()` documents intent.
  Wire names default to the Dart field names (exactly as declared).
- **Field type inference:** `int` → `int32`, `double` → `float64`,
  `bool`, `String`, `Uint8List` → `bytes`, `BigInt` → `uint64`,
  `DateTime` → `datetime`, `ScribeDecimal`, `ScribeGuid`,
  `ScribeDateTimeOffset`, `List<T>`/`Iterable<T>` → `array`,
  `T?` → trailing `optional`, enums → `enum`, other `@ScribeModel`
  classes → nested `model`, `@ScribeUnionCases` roots → `union`.
  Override with `type:` (a scalar wire name such as `'uint32'` or
  `'float16'`, or `'enum'`/`'array'`/`'string'`/`'bytes'`/`'model'`/
  `'custom'`). A `float16` field is a Dart `double` with
  `type: 'float16'`. A `type: 'datetime'` override on an `int` field
  stores Unix milliseconds.
- **`@ScribeField` options:** `endian` (`'little'`/`'big'`),
  `format` (`'uint24'`, `'varInt32'`, …), `lengthPrefix`
  (`'varUInt32'`, `'u8'`, `'u16'`, `'u32'`, `'none'`), `textEncoding`
  (`'utf8'`, `'ascii'`, `'latin1'`, `'utf16'` — the Dart port has no
  `utf16be`), `fixedLength`, `bitOffset`/`bitWidth`, `when`,
  `countFrom`, `optional`, `padAfter`. `@ScribeModel` accepts `name`,
  `defaultEndian` and `defaultLengthPrefix`.
- **Enums:** values are the enum indices unless a constant carries
  `@ScribeEnumValue(n)`; `@ScribeEnum(underlying: 'uint32')` changes
  the integral scalar (default `int32`).
- **Custom converters:** `type: 'custom'` plus
  `@ScribeConverterAttribute('name')` layers a runtime-registered
  converter (`registerConverter`) over the inferred base type; the
  generated field carries `converterName: 'name'`.
- **Unions:** annotate the abstract root with `@ScribeModel()` and
  `@ScribeUnionCases([ScribeUnionCase(tag, CaseType), …])`; case
  classes are ordinary `@ScribeModel` classes deriving from the root.
- Superclass fields annotated with `@ScribeField` are included.
  Schema validation (duplicate orders, bit widths, `when`/`countFrom`
  sources) still happens at `defineModel` time when the generated
  `ModelDef` is built, exactly as for hand-built schemas.

## Build and test

```sh
dart analyze
dart test
dart run build_runner build --delete-conflicting-outputs
dart example/player.dart
```

The example's checked-in `player.scribe.g.dart` is the expected
generator output; regenerating must leave it unchanged in content and
the example prints `ok` after round-tripping a player.

## Part of the StreamScribe family

StreamScribe is schema-driven binary serialization with one frozen
wire format shared by .NET (source of truth), TypeScript, Python, Go,
Dart, Rust and Java ports. This package is the Dart code-generation
front-end; the runtime is
[`streamscribe`](https://pub.dev/packages/streamscribe).

## License

GPL-3.0-only. See [LICENSE](LICENSE).
