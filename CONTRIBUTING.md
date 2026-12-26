# Contributing to StreamScribe for Dart

StreamScribe for Dart is the Dart port of the StreamScribe wire format. The
format contract is the .NET implementation's `docs/WIRE-SPEC.md` plus the
frozen golden vectors in `testdata/golden/` — **the bytes are frozen**. Any
change that alters encoded output must keep every golden vector byte-identical
and re-encode to the exact same bytes.

## Standards

- **Zero runtime dependencies.** `pubspec.yaml` must not gain runtime
  dependencies; tests may use `package:test` (dev dependency only).
- **Document every public member** with Dart doc comments (`///`). CI treats
  undocumented public API as a review failure.
- **Format and analyze before committing:**

  ```sh
  dart format .
  dart analyze
  dart test
  ```

- **Golden coverage:** new wire-affecting behavior needs a test in
  `test/golden_test.dart` (transliterated from the TypeScript suite) and,
  where the .NET tests pin bytes, the exact fixture files.
- **Versioning:** versions are lockstep with the StreamScribe family
  (currently 3.3.0) and published versions are immutable — never re-publish
  an existing version; bump `pubspec.yaml` and `CHANGELOG.md` together.
- **Parity:** feature-for-feature with the .NET/TS/Python/Go ports except the
  documented platform differences (pluggable Brotli codec; no CLI binary and
  no Roslyn-style generator — generation is replaced by the schema API).

## Pull requests

Keep changes focused, describe any wire-format implication explicitly, and
paste the `dart analyze && dart test` output.
