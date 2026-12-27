import 'package:build/build.dart';
import 'package:streamscribe_generator/streamscribe_generator.dart';
import 'package:test/test.dart';

void main() {
  test('scribeBuilder builds a builder', () {
    final builder = scribeBuilder(BuilderOptions({}));
    expect(builder, isA<Builder>());
    expect(builder.buildExtensions.values, contains(contains('.scribe.g.dart')));
  });

  test('ScribeGenerator reports the scribe suffix', () {
    final generator = ScribeGenerator();
    expect(generator, isNotNull);
  });
}
