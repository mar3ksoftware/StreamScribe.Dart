# Changelog

All notable changes to `streamscribe_generator` are recorded here.
Version numbers track the StreamScribe family; the wire format is
frozen — see docs/WIRE-SPEC.md in the .NET repo.

## 3.3.1

Initial release: a `build_runner` builder (`scribeBuilder`, a
`PartBuilder` emitting `.scribe.g.dart` parts) over the
`@ScribeModel` / `@ScribeField` annotations from
`package:streamscribe/streamscribe.dart`. For every annotated class
it generates a `<model>ModelDef()` schema function, `<model>ToRow` /
`<model>FromRow` converters, a `<Class>Scribe` extension with
`toScribeBytes()`, and `<model>FromScribeBytes()`. Enums used as
field types get `<enum>EnumDef()` / value converters (underlying
scalar from `@ScribeEnum`, explicit values from `@ScribeEnumValue`);
`@ScribeUnionCases` roots get `<root>UnionDef()` / union-value
converters. Generated code runs over the existing `streamscribe`
codec and is byte-identical to the equivalent hand-built
`defineModel` schema; no wire-format changes.

Dependency pinning: `analyzer >=8.1.1 <9.0.0` with `source_gen ^4.2.0`
(the previous `source_gen` 3.1.0 pairing with analyzer 8.4 does not
compile — it calls an analyzer internal that 8.4 removed), and the
generator targets the current `element.dart` / `Element` API. The
builder is a `PartBuilder` emitting `.scribe.g.dart` directly:
source_gen 4's `SharedPartBuilder` emits `.g.part` snippets that only
become `.g.dart` through a separate combining step, which would change
the part-file name consumers declare.
