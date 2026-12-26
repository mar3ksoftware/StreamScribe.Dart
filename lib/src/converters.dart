// Built-in member converters (WIRE-SPEC section 11).

import 'crc32.dart' as crc;
import 'errors.dart';
import 'reader.dart';
import 'types.dart';
import 'writer.dart';

/// Built-in converter: IEEE CRC32 of all preceding bytes, stored as uint32.
final ScribeConverter crc32Converter = ScribeConverter(
  name: 'StreamScribe.Serialization.ScribeCrc32Converter',
  write: (dynamic writer, Object? value, ConverterContext ctx) {
    (writer as WireWriter).writeUInt32(
        crc.crc32(writer.bytesSoFar()), ctx.endian);
  },
  read: (dynamic reader, ConverterContext ctx) {
    final r = reader as WireReader;
    final computed = crc.crc32(r.bytesSoFar());
    final stored = r.readUInt32(ctx.endian);
    if (stored != computed) {
      throw ScribeFormatError(
          'CRC32 mismatch: stored $stored, computed $computed.');
    }
    return stored;
  },
);

class _NamedEntry {
  const _NamedEntry(this.converter, this.valueType);
  final ScribeConverter converter;
  final String? valueType;
}

final Map<String, _NamedEntry> _namedConverters = {};

/// Registers a converter under a process-wide name for use via
/// `converterName` on fields. [valueType] optionally pins the field
/// type the converter handles (checked at resolve time). Names are
/// case-sensitive; duplicates throw; there is no unregister.
void registerConverter(String name, ScribeConverter converter,
    [String? valueType]) {
  if (name.trim().isEmpty) {
    throw const ScribeFormatError(
        'Inline converter name must not be null, empty or whitespace.');
  }
  if (_namedConverters.containsKey(name)) {
    throw ScribeFormatError(
        "Inline converter '$name' is already registered. Converter names are process-wide; use a unique name (e.g. with a type prefix).");
  }
  _namedConverters[name] = _NamedEntry(converter, valueType);
}

/// Resolves a registered named converter (used by the typed codec and inspect).
ScribeConverter resolveNamedConverter(
    String name, String? fieldType, String label) {
  final entry = _namedConverters[name];
  if (entry == null) {
    throw ScribeFormatError(
        "Member '$label' names unknown inline converter '$name'. Register it with registerConverter before serializing.");
  }
  if (entry.valueType != null &&
      fieldType != null &&
      entry.valueType != fieldType) {
    throw ScribeFormatError(
        "Member '$label' has type '$fieldType' but inline converter '$name' handles '${entry.valueType}'. They must match exactly.");
  }
  return entry.converter;
}
