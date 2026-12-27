/// build_runner builder for StreamScribe annotated Dart models.
///
/// Add `streamscribe_generator` (and `build_runner`) to dev
/// dependencies, annotate model classes with `@ScribeModel` /
/// `@ScribeField` from `package:streamscribe/streamscribe.dart`, add a
/// `part 'file.scribe.g.dart';` directive, and run
/// `dart run build_runner build`.
library;

import 'package:build/build.dart';
import 'package:source_gen/source_gen.dart';

import 'src/scribe_generator.dart';

export 'src/scribe_generator.dart' show ScribeGenerator;

/// The builder factory referenced from this package's `build.yaml`.
/// Emits one `.scribe.g.dart` part file per annotated library via
/// [PartBuilder] (source_gen 4's [SharedPartBuilder] emits `.g.part`
/// snippets that need a separate combining step to become `.g.dart`;
/// a standalone `.scribe.g.dart` part keeps usage to a single
/// `part 'file.scribe.g.dart';` directive).
Builder scribeBuilder(BuilderOptions options) =>
    PartBuilder([ScribeGenerator()], '.scribe.g.dart');
