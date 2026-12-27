// Golden-vector and feature tests. The .bin vectors in
// testdata/golden/ are copies of the frozen .NET wire vectors (the
// source of truth, docs/WIRE-SPEC.md): decode them and re-encode
// byte-identically.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:streamscribe/streamscribe.dart';
import 'package:test/test.dart';

Uint8List vector(String name) =>
    Uint8List.fromList(File('testdata/golden/$name').readAsBytesSync());

bool bytesEqual(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

final goldenPrimitives = defineModel(ModelDef(name: 'GoldenPrimitives', fields: [
  FieldDef(name: 'A', order: 0, type: 'int32'),
  FieldDef(name: 'B', order: 1, type: 'uint16', endian: Endian.big),
  FieldDef(name: 'C', order: 2, type: 'uint32', format: IntFormat.varUInt32),
  FieldDef(name: 'D', order: 3, type: 'int32', format: IntFormat.int24),
  FieldDef(name: 'E', order: 4, type: 'string'),
  FieldDef(name: 'F', order: 5, type: 'bool'),
]));

void main() {
  group('golden vectors', () {
    test('G1 primitives: decode values and re-encode byte-identically', () {
      final bytes = vector('G1_Primitives.bin');
      final value = deserialize(goldenPrimitives, bytes);
      expect(value['A'], 0x01020304);
      expect(value['B'], 0x0506);
      expect(value['C'], 300);
      expect(value['D'], -1);
      expect(value['E'], 'Hi');
      expect(value['F'], true);
      expect(bytesEqual(serialize(goldenPrimitives, value), bytes), isTrue);
    });

    test('G2 collections: decode values and re-encode byte-identically', () {
      final model = defineModel(ModelDef(name: 'GoldenCollections', fields: [
        FieldDef(
            name: 'Numbers',
            order: 0,
            type: 'array',
            element: const TypeOptions(type: 'int32')),
        FieldDef(
            name: 'Words',
            order: 1,
            type: 'array',
            lengthPrefix: LengthPrefixName.u16,
            element: const TypeOptions(type: 'string')),
      ]));
      final bytes = vector('G2_Collections.bin');
      final value = deserialize(model, bytes);
      expect(value['Numbers'], [1, 2]);
      expect(value['Words'], ['a', 'bc']);
      expect(bytesEqual(serialize(model, value), bytes), isTrue);
    });

    test('G3 bits: decode values and re-encode byte-identically', () {
      final model = defineModel(ModelDef(name: 'GoldenBits', fields: [
        FieldDef(name: 'Kind', order: 0, type: 'uint32', bitOffset: 0, bitWidth: 2),
        FieldDef(name: 'Flags', order: 0, type: 'uint32', bitOffset: 2, bitWidth: 3),
      ]));
      final bytes = vector('G3_Bits.bin');
      final value = deserialize(model, bytes);
      expect(value['Kind'], 3);
      expect(value['Flags'], 5);
      expect(bytesEqual(serialize(model, value), bytes), isTrue);
    });

    test('G4 framing: CountFrom, fixed padding and PadAfter round-trip', () {
      final model = defineModel(ModelDef(name: 'GoldenFraming', fields: [
        FieldDef(name: 'Length', order: 0, type: 'uint32'),
        FieldDef(name: 'Payload', order: 1, type: 'bytes', countFrom: 'Length'),
        FieldDef(name: 'Tag', order: 2, type: 'bytes', fixedLength: 4),
        FieldDef(name: 'Check', order: 3, type: 'uint16', padAfter: 2),
      ]));
      final bytes = vector('G4_Framing.bin');
      final value = deserialize(model, bytes);
      expect(value['Length'], 3);
      expect(value['Payload'], [0xaa, 0xbb, 0xcc]);
      expect(value['Tag'], [0x01, 0x02, 0x00, 0x00]);
      expect(value['Check'], 0x1234);
      expect(bytesEqual(serialize(model, value), bytes), isTrue);
    });

    test('G5 crc: decode values, verify checksum, re-encode byte-identically', () {
      final model = defineModel(ModelDef(name: 'GoldenCrc', fields: [
        FieldDef(name: 'Length', order: 0, type: 'uint32'),
        FieldDef(name: 'Data', order: 1, type: 'bytes', countFrom: 'Length'),
        FieldDef(name: 'Checksum', order: 2, type: 'uint32', converter: crc32Converter),
      ]));
      final bytes = vector('G5_Crc.bin');
      final value = deserialize(model, bytes);
      expect(value['Length'], 3);
      expect(value['Data'], [0x61, 0x62, 0x63]);
      expect(bytesEqual(serialize(model, value), bytes), isTrue);
      final corrupted = Uint8List.fromList(bytes);
      corrupted[5] ^= 0xff;
      expect(() => deserialize(model, corrupted),
          throwsA(isA<ScribeFormatError>()));
    });

    test('G6 optional: full vector round-trips, short vector keeps the default', () {
      final model = defineModel(ModelDef(name: 'GoldenOptional', fields: [
        FieldDef(name: 'Name', order: 0, type: 'string'),
        FieldDef(name: 'Level', order: 1, type: 'int32', optional: true),
      ]));
      final full = vector('G6_OptionalFull.bin');
      final value = deserialize(model, full);
      expect(value['Name'], 'Z');
      expect(value['Level'], 7);
      expect(bytesEqual(serialize(model, value), full), isTrue);
      final short = deserialize(model, vector('G6_OptionalShort.bin'));
      expect(short['Name'], 'Z');
      expect(short['Level'], 0);
    });

    test('G8 when: true carries the member, false skips it (and reads the default)', () {
      final model = defineModel(ModelDef(name: 'GoldenWhen', fields: [
        FieldDef(name: 'Armed', order: 0, type: 'bool'),
        FieldDef(name: 'Yield', order: 1, type: 'int32', when: 'Armed'),
      ]));
      final armedBytes = vector('G8_WhenTrue.bin');
      final armed = deserialize(model, armedBytes);
      expect(armed['Armed'], true);
      expect(armed['Yield'], 42);
      expect(bytesEqual(serialize(model, armed), armedBytes), isTrue);
      final disarmedBytes = vector('G8_WhenFalse.bin');
      final disarmed = deserialize(model, disarmedBytes);
      expect(disarmed['Armed'], false);
      expect(disarmed['Yield'], 0);
      expect(bytesEqual(serialize(model, disarmed), disarmedBytes), isTrue);
    });

    test('truncated input throws ScribeTruncatedInputError', () {
      final bytes = vector('G1_Primitives.bin');
      expect(
          () => deserialize(
              goldenPrimitives, bytes.sublist(0, bytes.length - 1)),
          throwsA(isA<ScribeTruncatedInputError>()));
      expect(() => deserialize(goldenPrimitives, Uint8List(0)),
          throwsA(isA<ScribeTruncatedInputError>()));
    });
  });

  group('wire helpers', () {
    test('crc32 matches the standard check value', () {
      expect(crc32(utf8.encode('123456789')), 0xcbf43926);
      expect(crc32c(utf8.encode('123456789')), 0xe3069283);
    });

    test('varint encodings round-trip', () {
      final w = WireWriter();
      w.writeVarUInt32(300);
      w.writeVarUInt32(0xffffffff);
      w.writeVarInt32(-1);
      w.writeVarInt32(123456);
      w.writeSevenBitEncodedInt(-1);
      final r = WireReader(w.toBytes());
      expect(r.readVarUInt32(), 300);
      expect(r.readVarUInt32(), 0xffffffff);
      expect(r.readVarInt32(), -1);
      expect(r.readVarInt32(), 123456);
      expect(r.readSevenBitEncodedInt(), -1);
      expect(r.atEnd, isTrue);
    });

    test('seven-bit -1 is five bytes (BinaryWriter-compatible)', () {
      final w = WireWriter()..writeSevenBitEncodedInt(-1);
      expect(w.toBytes(), [0xff, 0xff, 0xff, 0xff, 0x0f]);
    });

    test('48-bit ints round-trip at the edges', () {
      final w = WireWriter();
      w.writeInt48(-(1 << 47));
      w.writeUInt48((BigInt.one << 48) - BigInt.one);
      w.writeInt48(123456789, Endian.big);
      final r = WireReader(w.toBytes());
      expect(r.readInt48(), -(1 << 47));
      expect(r.readUInt48(), (BigInt.one << 48) - BigInt.one);
      expect(r.readInt48(Endian.big), 123456789);
      expect(() => WireWriter().writeInt48(1 << 47),
          throwsA(isA<ScribeFormatError>()));
    });

    test('float16 round-trips common values', () {
      for (final v in [
        0.0,
        1.5,
        -2.0,
        65504.0,
        0.00006103515625,
        -0.000000059604644775390625
      ]) {
        final w = WireWriter()..writeFloat16(v);
        expect(WireReader(w.toBytes()).readFloat16(), v);
      }
      final w = WireWriter()..writeFloat16(double.infinity);
      expect(WireReader(w.toBytes()).readFloat16(), double.infinity);
    });

    test('guid bytes follow the .NET mixed-endian layout', () {
      const guid = '00112233-4455-6677-8899-aabbccddeeff';
      final bytes = guidToBytes(guid);
      expect(bytes, [
        0x33, 0x22, 0x11, 0x00, 0x55, 0x44, 0x77, 0x66, //
        0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff
      ]);
      expect(guidFromBytes(bytes), guid);
    });

    test('decimal bits round-trip exact strings', () {
      for (final s in [
        '0',
        '1.5',
        '-123.4500',
        '79228162514264337593543950335',
        '0.001'
      ]) {
        expect(decimalFromBits(decimalToBits(s)), s);
      }
      expect(decimalToBits('1.5'), [15, 0, 0, 1 << 16]);
    });

    test('lz4: literal block round-trips and match decoding works', () {
      final payload = utf8.encode('the quick brown fox jumps over the lazy dog ' * 4);
      final block = encodeLz4Block(Uint8List.fromList(payload));
      expect(decodeLz4Block(block, payload.length), payload);
      final matchBlock = Uint8List.fromList([0x20, 0x61, 0x62, 0x02, 0x00, 0x00]);
      expect(utf8.decode(decodeLz4Block(matchBlock, 6)), 'ababab');
      expect(() => decodeLz4Block(Uint8List.fromList([0x10, 0x61]), 5),
          throwsA(isA<ScribeFormatError>()));
    });

    test('lz4 encoder compresses repetitive payloads', () {
      final repetitive = Uint8List(10000)..fillRange(0, 10000, 7);
      final encoded = encodeLz4Block(repetitive);
      expect(encoded.length, lessThan(100));
      expect(decodeLz4Block(encoded, repetitive.length), repetitive);
    });

    test('lz4 converter field round-trips through a model (incl. empty)', () {
      final model = defineModel(ModelDef(name: 'Lz4Packet', fields: [
        FieldDef(name: 'Blob', order: 0, type: 'bytes', converter: lz4Converter),
      ]));
      final value = <String, Object?>{
        'Blob': Uint8List.fromList(
            utf8.encode('compressible compressible compressible'))
      };
      final back = deserialize(model, serialize(model, value));
      expect(back['Blob'], value['Blob']);
      final emptyBack = deserialize(
          model, serialize(model, {'Blob': Uint8List(0)}));
      expect((emptyBack['Blob'] as Uint8List).length, 0);
    });

    test('direct WireWriter/WireReader operations without a model', () {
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
      expect(reader.readUInt16LittleEndian(), 0x0506);
      expect(reader.readInt8(), -5);
      expect(reader.readStringU8(), 'hi');
      expect(reader.readStringU16(Endian.big), 'hé');
      expect(reader.readStringU32(Endian.little), 'x');
      expect(reader.readHalf(), 1.5);
      expect(reader.atEnd, isTrue);
      expect(reader.tryReadUInt8(), isNull);

      final a = WireWriter()
        ..writeInt64BigEndian(9)
        ..writeDoubleLittleEndian(2.5);
      final b = WireWriter()
        ..writeInt64(9, Endian.big)
        ..writeDouble(2.5, Endian.little);
      expect(a.toBytes(), b.toBytes());
      expect(() => WireWriter().writeStringU8('x' * 256),
          throwsA(isA<ScribeFormatError>()));

      final r2 = WireReader(Uint8List.fromList([1, 2, 3, 4, 5]));
      expect(r2.alignRead(4), 0);
      r2.moveBy(1);
      expect(r2.alignRead(4), 3);
      expect(r2.tryReadBytes(2), isNull);
      expect(r2.position, 4);
      r2.moveTo(0);
      expect(r2.tryReadBytes(2), [1, 2]);
      expect(() => r2.moveTo(6), throwsA(isA<PointerOverflowError>()));
      expect(() => r2.moveBy(-3), throwsA(isA<PointerOverflowError>()));
    });
  });

  group('framing', () {
    test('message framing round-trips and truncated frames throw', () {
      final w = WireWriter();
      writeMessageFrame(w, Uint8List.fromList([1, 2, 3]));
      writeMessageFrame(w, Uint8List.fromList(utf8.encode('second')));
      final frames = readMessageFrames(w.toBytes());
      expect(frames.length, 2);
      expect(frames[0], [1, 2, 3]);
      expect(utf8.decode(frames[1]), 'second');
      expect(
          () => readMessageFrames(Uint8List.fromList([5, 0, 0, 0, 1])),
          throwsA(isA<ScribeTruncatedInputError>()));
    });

    test('framing length prefix is configurable (u8/u16, both endians)', () {
      final w8 = WireWriter();
      writeMessageFrame(w8, Uint8List.fromList([1, 2, 3]),
          const ScribeFramingOptions(lengthPrefix: ScribeFrameLengthPrefix.u8));
      expect(w8.toBytes(), [3, 1, 2, 3]);
      expect(
          readMessageFrames(w8.toBytes(), null,
              const ScribeFramingOptions(lengthPrefix: ScribeFrameLengthPrefix.u8))[0],
          [1, 2, 3]);
      expect(
          () => writeMessageFrame(WireWriter(), Uint8List(300),
              const ScribeFramingOptions(lengthPrefix: ScribeFrameLengthPrefix.u8)),
          throwsA(isA<ScribeFormatError>()));

      final w16 = WireWriter();
      final payload300 = Uint8List(300)..fillRange(0, 300, 7);
      writeMessageFrame(
          w16,
          payload300,
          const ScribeFramingOptions(
              lengthPrefix: ScribeFrameLengthPrefix.u16, endian: Endian.big));
      final b16 = w16.toBytes();
      expect([b16[0], b16[1]], [0x01, 0x2c]);
    });

    test('lz4-compressed frames round-trip and match the [0,0] empty form', () {
      const framing = ScribeFramingOptions(compression: ScribeFrameCompression.lz4);
      final payload = Uint8List.fromList(
          utf8.encode('compressible compressible compressible payload payload'));
      final w = WireWriter();
      writeMessageFrame(w, payload, framing);
      writeMessageFrame(w, Uint8List(0), framing);
      final frames = readMessageFrames(w.toBytes(), null, framing);
      expect(frames.length, 2);
      expect(frames[0], payload);
      expect(frames[1], isEmpty);
      expect(compressFramePayload(Uint8List(0)), [0, 0]);
      expect(decompressFramePayload(Uint8List.fromList([0, 0])), isEmpty);
      expect(() => decompressFramePayload(Uint8List.fromList([0, 0, 9])),
          throwsA(isA<ScribeFormatError>()));
      expect(() => decompressFramePayload(compressFramePayload(payload), 4),
          throwsA(isA<ScribeFormatError>()));
    });

    test('lz4-compressed async frames round-trip', () async {
      const framing = ScribeFramingOptions(compression: ScribeFrameCompression.lz4);
      final chunks = <Uint8List>[];
      Future<void> sink(Uint8List chunk) async {
        chunks.add(Uint8List.fromList(chunk));
      }

      await writeMessageAsync(
          sink,
          goldenPrimitives,
          {'A': 42, 'B': 5, 'C': 300, 'D': -1, 'E': 'Hi', 'F': true},
          null,
          framing);
      await writeMessageAsync(
          sink,
          goldenPrimitives,
          {'A': 1, 'B': 2, 'C': 3, 'D': 4, 'E': 'again again again', 'F': false},
          null,
          framing);
      final got = await readMessagesAsync(
              Stream.fromIterable(chunks), goldenPrimitives, null, framing)
          .toList();
      expect(got.length, 2);
      expect(got[0]['A'], 42);
      expect(got[1]['E'], 'again again again');
    });

    test('async framing round-trips over 1-byte chunks', () async {
      final chunks = <Uint8List>[];
      Future<void> sink(Uint8List chunk) async {
        chunks.add(Uint8List.fromList(chunk));
      }

      await writeMessageAsync(sink, goldenPrimitives,
          {'A': 1, 'B': 2, 'C': 3, 'D': 4, 'E': 'x', 'F': true});
      await writeMessageAsync(sink, goldenPrimitives,
          {'A': 5, 'B': 6, 'C': 7, 'D': 8, 'E': 'yy', 'F': false});
      final all = Uint8List.fromList(chunks.expand((c) => c).toList());
      Stream<Uint8List> oneByte(Uint8List data) =>
          Stream.fromIterable(
              [for (var i = 0; i < data.length; i++) data.sublist(i, i + 1)]);
      final got =
          await readMessagesAsync(oneByte(all), goldenPrimitives).toList();
      expect(got[0], {'A': 1, 'B': 2, 'C': 3, 'D': 4, 'E': 'x', 'F': true});
      expect(got[1], {'A': 5, 'B': 6, 'C': 7, 'D': 8, 'E': 'yy', 'F': false});
    });

    test('scanFrames reports offsets/lengths and flags truncation', () {
      Uint8List frame(List<int> payload) {
        final w = WireWriter();
        writeMessageFrame(w, Uint8List.fromList(payload));
        return w.toBytes();
      }

      final both = Uint8List.fromList(
          [...frame([1, 2, 3]), ...frame([4])]);
      final frames = scanFrames(both);
      expect(frames.length, 2);
      expect(frames[0].offset, 0);
      expect(frames[0].declaredLength, 3);
      expect(frames[0].isTruncated, isFalse);
      expect(frames[1].offset, 7);
      final cutPayload = scanFrames(both.sublist(0, 6));
      expect(cutPayload[0].isTruncated, isTrue);
      expect(cutPayload[0].declaredLength, 3);
      const be = ScribeFramingOptions(
          lengthPrefix: ScribeFrameLengthPrefix.u16, endian: Endian.big);
      final beFrames = scanFrames(
          Uint8List.fromList([0x00, 0x03, 9, 8, 7]), be);
      expect(beFrames[0].headerLength, 2);
      expect(beFrames[0].declaredLength, 3);
      expect(scanFrames(Uint8List(0)), isEmpty);
    });
  });

  group('tagged envelopes', () {
    test('tagged envelopes sort, skip unknown/reserved and reject tag 0', () {
      final bytes = writeTagged({
        7: Uint8List.fromList([9]),
        1: Uint8List.fromList([1, 2]),
      });
      final all = readTagged(bytes);
      expect(all[1], [1, 2]);
      expect(all[7], [9]);
      final known = readTagged(bytes, TaggedOptions(knownTags: [1]));
      expect(known.length, 1);
      expect(known.containsKey(7), isFalse);
      expect(() => writeTagged({0: Uint8List.fromList([1])}),
          throwsA(isA<ScribeFormatError>()));
      expect(
          () => writeTagged({3: Uint8List.fromList([1])},
              reservedTags: [3]),
          throwsA(isA<ScribeFormatError>()));
    });

    test('tagged preservation reads and rewrites unknown fields in order', () {
      final bytes = writeTagged({
        2: Uint8List.fromList([20]),
        1: Uint8List.fromList([10, 11]),
        9: Uint8List.fromList([90]),
      });
      final fields = readAllFields(bytes);
      expect(fields.map((f) => f.tag).toList(), [1, 2, 9]);
      expect(fields[0].payload, [10, 11]);
      final rewritten = writeAllFields([
        ScribeTaggedField(tag: 1, payload: Uint8List.fromList([10, 11])),
        ScribeTaggedField(tag: 2, payload: Uint8List.fromList([21])),
        ScribeTaggedField(tag: 9, payload: Uint8List.fromList([90])),
      ]);
      expect(readTagged(rewritten)[2], [21]);
      expect(
          () => writeAllFields([
                ScribeTaggedField(tag: 2, payload: Uint8List(0)),
                ScribeTaggedField(tag: 1, payload: Uint8List(0)),
              ]),
          throwsA(isA<ScribeFormatError>()));
      expect(
          () => writeAllFields(
              [ScribeTaggedField(tag: 0, payload: Uint8List(0))]),
          throwsA(isA<ScribeFormatError>()));
    });

    test('scanTaggedFields reports tags/spans and flags out-of-order', () {
      final bytes = writeTagged({
        1: Uint8List.fromList([0xaa]),
        3: Uint8List.fromList([0xbb, 0xcc]),
      });
      final fields = scanTaggedFields(bytes);
      expect(fields.length, 2);
      expect(fields[0].tag, 1);
      expect(fields[1].tag, 3);
      expect(fields[1].offset, 9);
      final w = WireWriter();
      w.writeUInt32(3, Endian.little);
      w.writeUInt32(1, Endian.little);
      w.writeUInt8(7);
      w.writeUInt32(2, Endian.little);
      w.writeUInt32(1, Endian.little);
      w.writeUInt8(8);
      final oo = scanTaggedFields(w.toBytes());
      expect(oo.length, 2);
      expect(oo[1].isOutOfOrder, isTrue);
    });
  });

  group('unions and when', () {
    test('unions round-trip by tag and reject unknown tags', () {
      final circle = defineModel(ModelDef(name: 'Circle', fields: [
        FieldDef(name: 'Radius', order: 0, type: 'float64'),
      ]));
      final label = defineModel(ModelDef(name: 'Label', fields: [
        FieldDef(name: 'Text', order: 0, type: 'string'),
      ]));
      final shape = UnionDef(name: 'Shape', cases: {1: circle, 2: label});
      final bytes = serializeUnion(
          shape, UnionValue(tag: 2, value: {'Text': 'hi'}));
      final back = deserializeUnion(shape, bytes);
      expect(back.tag, 2);
      expect(back.value['Text'], 'hi');
      expect(() => deserializeUnion(shape, Uint8List.fromList([9])),
          throwsA(isA<ScribeFormatError>()));
    });

    test('When with an enum literal gates the member', () {
      final model = defineModel(ModelDef(name: 'ModePacket', fields: [
        FieldDef(
            name: 'Mode',
            order: 0,
            type: 'enum',
            enumType: const EnumDef(
                underlying: 'int32', values: {'Off': 0, 'On': 1})),
        FieldDef(name: 'Extra', order: 1, type: 'string', when: 'Mode == On'),
      ]));
      final on = serialize(model, {'Mode': 1, 'Extra': 'yes'});
      final onBack = deserialize(model, on);
      expect(onBack['Mode'], 1);
      expect(onBack['Extra'], 'yes');
      final off = serialize(model, {'Mode': 0, 'Extra': 'yes'});
      final offBack = deserialize(model, off);
      expect(offBack['Extra'], '');
    });

    test('CountFrom mismatch on write throws', () {
      final model = defineModel(ModelDef(name: 'GoldenFraming2', fields: [
        FieldDef(name: 'Length', order: 0, type: 'uint32'),
        FieldDef(name: 'Payload', order: 1, type: 'bytes', countFrom: 'Length'),
      ]));
      expect(
          () => serialize(model,
              {'Length': 9, 'Payload': Uint8List.fromList([1])}),
          throwsA(isA<ScribeFormatError>()));
    });
  });

  group('layout hash goldens (parity with .NET)', () {
    const ns = 'StreamScribe.Tests.Serialization.';
    ModelDef hashModel(String name, List<FieldDef> fields) =>
        ModelDef(name: '$ns$name', fields: fields);

    test('layout hash matches the .NET golden values', () {
      final primitives = hashModel('GoldenPrimitives', [
        FieldDef(name: 'A', order: 0, type: 'int32'),
        FieldDef(name: 'B', order: 1, type: 'uint16', endian: Endian.big),
        FieldDef(
            name: 'C', order: 2, type: 'uint32', format: IntFormat.varUInt32),
        FieldDef(name: 'D', order: 3, type: 'int32', format: IntFormat.int24),
        FieldDef(name: 'E', order: 4, type: 'string'),
        FieldDef(name: 'F', order: 5, type: 'bool'),
      ]);
      final bits = hashModel('GoldenBits', [
        FieldDef(name: 'Kind', order: 0, type: 'uint32', bitWidth: 2),
        FieldDef(
            name: 'Flags', order: 0, type: 'uint32', bitOffset: 2, bitWidth: 3),
      ]);
      final crc = hashModel('GoldenCrc', [
        FieldDef(name: 'Length', order: 0, type: 'uint32'),
        FieldDef(name: 'Data', order: 1, type: 'bytes', countFrom: 'Length'),
        FieldDef(
            name: 'Checksum',
            order: 2,
            type: 'uint32',
            converter: crc32Converter),
      ]);
      final whenModel = hashModel('GoldenWhen', [
        FieldDef(name: 'Armed', order: 0, type: 'bool'),
        FieldDef(name: 'Yield', order: 1, type: 'int32', when: 'Armed'),
      ]);
      final framingModel = hashModel('GoldenFraming', [
        FieldDef(name: 'Length', order: 0, type: 'uint32'),
        FieldDef(name: 'Payload', order: 1, type: 'bytes', countFrom: 'Length'),
        FieldDef(name: 'Tag', order: 2, type: 'bytes', fixedLength: 4),
        FieldDef(name: 'Check', order: 3, type: 'uint16', padAfter: 2),
      ]);
      expect(layoutHash(primitives), '125efb6934e78486');
      expect(layoutHash(bits), '563edc108ec328cd');
      expect(layoutHash(crc), '4d80503106e2898a');
      expect(layoutHash(whenModel), '6256d2ecf581bd43');
      expect(layoutHash(framingModel), 'ec201b9ca927f975');
      expect(fingerprint(bits), layoutHash(bits));
      expect(layoutHash(bits), isNot(layoutHash(primitives)));
    });

    test('dumpLayout describes framing, bits and converters', () {
      final bits = ModelDef(name: 'GoldenBits', fields: [
        FieldDef(name: 'Kind', order: 0, type: 'uint32', bitWidth: 2),
        FieldDef(
            name: 'Flags', order: 0, type: 'uint32', bitOffset: 2, bitWidth: 3),
      ]);
      expect(dumpLayout(bits), contains('bits 2+3 of 8 (Little)'));
      expect(() => ensureCompatible(bits, '0000000000000000'),
          throwsA(isA<ScribeHandshakeError>()));
      ensureCompatible(bits, layoutHash(bits));
    });

    test('list collection kind hashes differently from array', () {
      final asArray = ModelDef(name: 'Bag', fields: [
        FieldDef(
            name: 'Items',
            order: 0,
            type: 'array',
            element: const TypeOptions(type: 'int32'))
      ]);
      final asList = ModelDef(name: 'Bag', fields: [
        FieldDef(
            name: 'Items',
            order: 0,
            type: 'array',
            collection: 'list',
            element: const TypeOptions(type: 'int32'))
      ]);
      expect(layoutHash(asArray), isNot(layoutHash(asList)));
      expect(dumpLayout(asArray), dumpLayout(asList));
    });
  });

  group('schema export', () {
    test('json schema / language exports spot checks', () {
      final customer = ModelDef(name: 'SchemaCustomer', fields: [
        FieldDef(name: 'Name', order: 0, type: 'string'),
        FieldDef(name: 'Level', order: 1, type: 'int32', optional: true),
      ]);
      final order = defineModel(ModelDef(name: 'SchemaOrder', fields: [
        FieldDef(name: 'Id', order: 0, type: 'int32'),
        FieldDef(name: 'Customer', order: 1, type: 'model', model: customer),
        FieldDef(name: 'Raw', order: 2, type: 'bytes', countFrom: 'Id'),
        FieldDef(name: 'HasNote', order: 3, type: 'bool'),
        FieldDef(name: 'Note', order: 4, type: 'string', when: 'HasNote'),
      ]));
      final schema = toJsonSchema(order);
      expect(schema, contains('"title":"SchemaOrder"'));
      expect(schema, contains('"Id":{"type":"integer"}'));
      expect(schema,
          contains('"Customer":{"\$ref":"#/\$defs/SchemaCustomer"}'));
      expect(schema, contains('"required":["Id","Customer","Raw","HasNote"]'));
      expect(toTypeScript(order), contains('Note?: string;'));
      expect(toPython(order), contains('Note: Optional[str]'));
      expect(toGo(order), contains('Note *string'));
      expect(toDart(order), contains('final String? Note;'));
      expect(toKotlin(order), contains('val Note: String? = null,'));
      expect(toCSharp(order),
          contains('[ScribeField(2, CountFrom = nameof(Id))]'));
      expect(toProto(order), contains('string Note = 5; // present when HasNote'));
      expect(toTypeScriptModel(order),
          contains("{ name: 'Id', order: 0, type: 'int32' }"));
      expect(toPythonModel(order),
          contains('Raw: bytes = scribe_field(order = 2, count_from = "Id")'));
      expect(toGoModel(order), contains('`scribe:"2,countfrom=Id"`'));
    });
  });

  group('inspect', () {
    test('inspect annotates spans, values, absent members and truncation', () {
      final bytes = serialize(goldenPrimitives,
          {'A': 0x01020304, 'B': 0x0506, 'C': 300, 'D': -1, 'E': 'Hi', 'F': true});
      final dump = inspect(goldenPrimitives, bytes);
      expect(dump, contains('.A : Int32 (Little) = 16909060'));
      expect(dump, contains('.B : UInt16 (Big) = 1286'));
      expect(dump, contains('.E : string (Utf8, prefix VarUInt32) = "Hi"'));
      expect(dump, contains('0000..0004'));
      expect(inspect(goldenPrimitives, bytes.sublist(0, 5)),
          contains('<truncated:'));
      final entries = inspectEntries(goldenPrimitives, bytes);
      final a = entries.firstWhere((e) => e.path.endsWith('.A'));
      expect(a.offset, 0);
      expect(a.endOffset, 4);
      expect(a.preview, '16909060');
      expect(a.isMarker, isFalse);
    });
  });

  group('streams', () {
    test('MutableStream/ImmutableStream/StreamBuilder mirror the stream layer', () {
      final stream = createMutableStream();
      stream.writeUInt32LittleEndian(0x11223344).writeStringU8('Ok');
      expect(stream.length, 7);
      expect(stream.position, 7);
      stream.moveTo(0);
      expect(stream.readUInt32LittleEndian(), 0x11223344);
      stream.moveTo(0).writeUInt16LittleEndian(0x5566);
      expect(stream.toBytes().sublist(0, 2), [0x66, 0x55]);
      expect(stream.length, 7);
      stream.fillWith(0xee);
      expect(stream.position, 7);
      final copy = stream.clone();
      copy.moveTo(0).writeUInt8(1);
      expect(stream.byteAt(0), 0xee);
      final slice = stream.slice(2, 2);
      expect(slice, isA<ImmutableStream>());
      expect(slice.length, 2);
      expect(stream.equals(stream.toBytes()), isTrue);

      final builder =
          StreamBuilder.getInstance().withContext(Uint8List.fromList([1, 2, 3]));
      final mutable = builder.buildMutableStream();
      expect(mutable.length, 3);
      expect(builder.buildMutableStream().length, 0);
      expect(() => builder.buildImmutableStream(),
          throwsA(isA<ContextNullError>()));
      final immutable = StreamBuilder.createImmutable(Uint8List.fromList([7, 8]));
      expect(immutable.readUInt8(), 7);
    });

    test('writeObject/readObject operate on existing streams', () {
      final value = <String, Object?>{
        'A': 1,
        'B': 2,
        'C': 3,
        'D': 4,
        'E': 'x',
        'F': true
      };
      final stream = createMutableStream();
      stream.writeUInt8(0xee);
      writeObject(stream, goldenPrimitives, value);
      expect(stream.toBytes().length,
          1 + serializedSize(goldenPrimitives, value));
      stream.moveTo(1);
      expect(readObject(stream, goldenPrimitives), value);
    });
  });

  group('bitpack/bitwise/pointer/chunks', () {
    test('BitPack packs and extracts fields least-significant-bit first', () {
      final packed = packUInt32([(5, 3), (3, 2)]);
      expect(packed, 29);
      expect(unpackUInt32(packed, [3, 2]), [5, 3]);
      expect(getBits(packed, 3, 2), 3);
      expect(setBits(0, 4, 3, 5), 80);
      expect(maskUInt32(3), 7);
      expect(maskUInt32(32), 0xffffffff);
      expect(maskUInt64(64), (BigInt.one << 64) - BigInt.one);
      expect(getSignedBits(5, 0, 3), -3);
      expect(setSignedBits(0, 0, 3, -3), 5);
      expect(getSignedBits64(BigInt.from(5), 0, 3), -BigInt.from(3));
      final packed64 =
          packUInt64([(BigInt.from(5), 3), (BigInt.from(7), 3)]);
      expect(packed64, BigInt.from(61));
      expect(unpackUInt64(packed64, [3, 3]),
          [BigInt.from(5), BigInt.from(7)]);
      expect(() => getBits(0, 31, 2), throwsA(isA<ScribeFormatError>()));
      expect(() => setBits(0, 0, 3, 8), throwsA(isA<ScribeFormatError>()));
    });

    test('bitwise helpers operate on int and BigInt values', () {
      expect(clearBit(0xff, 1), 0xfd);
      expect(setBit(0, 5), 32);
      expect(isBitSet(32, 5), isTrue);
      expect(isBitSet(32, 4), isFalse);
      expect(extractValue(54, 2, 3), 5);
      expect(insertValue(0, 4, 3), 48);
      expect(hasFlag(6, 4), isTrue);
      expect(setFlag(4, 1), 5);
      expect(clearFlag(7, 2), 5);
      expect(setBit(BigInt.zero, 40), BigInt.one << 40);
      expect(() => clearBit(0, 32), throwsA(isA<ScribeFormatError>()));
    });

    test('InteractivePointer enforces its boundaries', () {
      final pointer = InteractivePointer(0, 3);
      expect(pointer.current, 0);
      pointer.advance();
      pointer.setOffset(2);
      expect(pointer.current, 3);
      expect(() => pointer.advance(), throwsA(isA<PointerOverflowError>()));
      pointer.regress();
      pointer.setPosition(0);
      expect(pointer.current, 0);
      expect(() => pointer.setBoundaries(2, 5),
          throwsA(isA<ScribeFormatError>()));
      pointer.setStartBoundary(0);
      pointer.setStopBoundary(2);
      expect(pointer.stop, 2);
    });

    test('generateChunks partitions buffers and streams', () async {
      final data = Uint8List.fromList([for (var i = 0; i < 10; i++) i]);
      final chunks = generateChunks(4, data).toList();
      expect(chunks.map((c) => c.position).toList(), [0, 4, 8]);
      expect(chunks.map((c) => c.data.length).toList(), [4, 4, 2]);
      expect(chunks[1].data, [4, 5, 6, 7]);
      expect(() => generateChunks(0, data),
          throwsA(isA<ScribeFormatError>()));
      final streamed = await generateChunksAsyncEnumerable(
              3, Stream.fromIterable(data))
          .toList();
      expect(streamed.map((c) => c.position).toList(), [0, 3, 6, 9]);
      final collected = await generateChunksAsync(5, data);
      expect(collected.map((c) => c.data.length).toList(), [5, 5]);
    });
  });

  group('fix153 features', () {
    test('JSON projection round-trips models, unions, enums and base64', () {
      final inner = defineModel(ModelDef(name: 'JsonInner', fields: [
        FieldDef(name: 'Note', order: 0, type: 'string'),
        FieldDef(name: 'Score', order: 1, type: 'float64'),
      ]));
      final ping = defineModel(ModelDef(name: 'JsonPing', fields: [
        FieldDef(name: 'Seq', order: 0, type: 'int32'),
      ]));
      final reading = defineModel(ModelDef(name: 'JsonReading', fields: [
        FieldDef(name: 'Value', order: 0, type: 'int32'),
      ]));
      final signal = UnionDef(name: 'JsonSignal', cases: {1: ping, 2: reading});
      final outer = defineModel(ModelDef(name: 'JsonOuter', fields: [
        FieldDef(name: 'Id', order: 0, type: 'int32'),
        FieldDef(name: 'Enabled', order: 1, type: 'bool'),
        FieldDef(
            name: 'Kind',
            order: 2,
            type: 'enum',
            enumType: const EnumDef(
                name: 'JsonColor',
                underlying: 'byte',
                values: {'Red': 1, 'Blue': 2})),
        FieldDef(name: 'Blob', order: 3, type: 'bytes'),
        FieldDef(name: 'Inner', order: 4, type: 'model', model: inner),
        FieldDef(name: 'Signal', order: 5, type: 'union', union: signal),
        FieldDef(name: 'Tag', order: 6, type: 'string', optional: true),
      ]));
      final value = <String, Object?>{
        'Id': 42,
        'Enabled': true,
        'Kind': 2,
        'Blob': Uint8List.fromList([1, 2, 250]),
        'Inner': {'Note': 'héllo', 'Score': 1.5},
        'Signal': UnionValue(tag: 2, value: {'Value': -7}),
        'Tag': '',
      };
      final json = serializeJson(outer, value);
      final parsed = jsonDecode(json) as Map<String, dynamic>;
      expect(parsed['Id'], 42);
      expect(parsed['Blob'], 'AQL6');
      expect(parsed['Signal'], {
        'tag': 'JsonReading',
        'value': {'Value': -7}
      });
      expect(parsed.containsKey('Tag'), isFalse);
      final back = deserializeJson(outer, json) as Map<String, Object?>;
      expect(back['Id'], 42);
      expect(back['Kind'], 2);
      expect(back['Blob'], [1, 2, 250]);
      final backInner = back['Inner'] as Map<String, Object?>;
      expect(backInner['Note'], 'héllo');
      final backSignal = back['Signal'] as UnionValue;
      expect(backSignal.tag, 2);
      expect(backSignal.value['Value'], -7);
      expect(back['Tag'], '');
      // Root union via UnionDef.
      final unionJson = serializeJsonUnion(
          signal, UnionValue(tag: 1, value: {'Seq': 9}));
      final unionBack = deserializeJsonUnion(signal, unionJson);
      expect(unionBack.tag, 1);
      expect(unionBack.value['Seq'], 9);
    });

    test('JSON projection rejects non-finite floats and converter members', () {
      final inner = defineModel(ModelDef(name: 'JsonInner2', fields: [
        FieldDef(name: 'Note', order: 0, type: 'string'),
        FieldDef(name: 'Score', order: 1, type: 'float64'),
      ]));
      final ping = defineModel(ModelDef(name: 'JsonPing2', fields: [
        FieldDef(name: 'Seq', order: 0, type: 'int32'),
      ]));
      final signal = UnionDef(name: 'JsonSignal2', cases: {1: ping});
      final outer = defineModel(ModelDef(name: 'JsonOuter2', fields: [
        FieldDef(name: 'Inner', order: 0, type: 'model', model: inner),
        FieldDef(name: 'Signal', order: 1, type: 'union', union: signal),
      ]));
      expect(
          () => serializeJson(outer, {
                'Inner': {'Note': 'x', 'Score': double.infinity},
                'Signal': UnionValue(tag: 1, value: {'Seq': 1}),
              }),
          throwsA(isA<ScribeFormatError>()));
      final converted = defineModel(ModelDef(name: 'JsonConverted', fields: [
        FieldDef(name: 'Blob', order: 0, type: 'bytes', converter: lz4Converter),
      ]));
      expect(
          () => serializeJson(converted, {'Blob': Uint8List.fromList([1])}),
          throwsA(isA<ScribeFormatError>()));
      expect(() => deserializeJson(converted, '{"Blob":"AQ=="}'),
          throwsA(isA<ScribeFormatError>()));
    });

    test('JSON times: guid/datetime/decimal/timespan/dto round-trip', () {
      final model = defineModel(ModelDef(name: 'JsonTimes', fields: [
        FieldDef(name: 'Id', order: 0, type: 'guid'),
        FieldDef(name: 'At', order: 1, type: 'datetime'),
        FieldDef(name: 'Amount', order: 2, type: 'decimal'),
        FieldDef(name: 'Span', order: 3, type: 'timespan'),
        FieldDef(name: 'Stamp', order: 4, type: 'datetimeoffset'),
      ]));
      final value = <String, Object?>{
        'Id': ScribeGuid.parse('00112233-4455-6677-8899-aabbccddeeff'),
        'At': DateTime.utc(2024, 1, 2, 3, 4, 5, 123),
        'Amount': ScribeDecimal.parse('1.5'),
        'Span': 15000000,
        'Stamp': ScribeDateTimeOffset.fromClock(
            DateTime.utc(2024, 1, 2, 3, 4, 5, 123), 60),
      };
      final back = deserializeJson(model, serializeJson(model, value))
          as Map<String, Object?>;
      expect((back['Id'] as ScribeGuid).toString(),
          '00112233-4455-6677-8899-aabbccddeeff');
      expect((back['At'] as DateTime).millisecondsSinceEpoch,
          (value['At'] as DateTime).millisecondsSinceEpoch);
      expect(back['Amount'], ScribeDecimal.parse('1.5'));
      expect(back['Span'], 15000000);
      expect(back['Stamp'], value['Stamp']);
    });

    test('IDL parse builds definitions that serialize and export', () {
      final doc = parseIdl('''
# comment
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
      expect(doc.enums[0].name, 'Color');
      expect(doc.unions[0].name, 'Signal');
      final outer = doc.models.firstWhere((m) => m.name == 'Outer');
      final defined = defineModel(outer);
      final value = <String, Object?>{
        'id': 3,
        'kind': 2,
        'blob': Uint8List.fromList([9, 8]),
        'inner': {'note': 'n', 'score': 2.5},
        'signal': UnionValue(tag: 1, value: {'seq': 5}),
        'values': [1, 2, 3],
        'armed': true,
        'flags': 5,
        'mode': 17,
        'extra': 33,
        'tail': '',
      };
      final round = deserialize(defined, serialize(defined, value));
      expect(round['id'], 3);
      expect(round['kind'], 2);
      expect(round['blob'], [9, 8]);
      expect(round['values'], [1, 2, 3]);
      expect(round['flags'], 5);
      expect(round['mode'], 17);
      expect(round['extra'], 33);
      expect((round['signal'] as UnionValue).tag, 1);
      expect(toCSharp(defined), contains('[ScribeField(0)]'));
      expect(toJsonSchema(defined), contains('"Outer"'));
      expect(() => parseIdl('model Bad { 0: nosuchtype x }'),
          throwsA(isA<ScribeFormatError>()));
      expect(() => parseIdl('model Bad { 0: int32 x (bogus=1) }'),
          throwsA(isA<ScribeFormatError>()));
      expect(() => parseIdl('model Bad { 0: int32 x; 0: int32 y }'),
          throwsA(isA<ScribeFormatError>()));
    });

    test('named converter registry resolves and rejects duplicates', () {
      final addOne = ScribeConverter(
        name: 'test-suite/add-one',
        write: (dynamic writer, Object? value, ConverterContext ctx) {
          (writer as WireWriter).writeUInt32((value as int) + 1, ctx.endian);
        },
        read: (dynamic reader, ConverterContext ctx) {
          return (reader as WireReader).readUInt32(ctx.endian) - 1;
        },
      );
      registerConverter('test-suite/add-one', addOne, 'int32');
      expect(() => registerConverter('test-suite/add-one', addOne),
          throwsA(isA<ScribeFormatError>()));
      final model = defineModel(ModelDef(name: 'InlinePacket', fields: [
        FieldDef(name: 'Id', order: 0, type: 'int32'),
        FieldDef(
            name: 'Offset',
            order: 1,
            type: 'int32',
            converterName: 'test-suite/add-one'),
      ]));
      final back = deserialize(model, serialize(model, {'Id': 1, 'Offset': 5}));
      expect(back['Id'], 1);
      expect(back['Offset'], 5);
      expect(dumpLayout(model),
          contains("inline converter 'test-suite/add-one'"));
    });

    test('baseline dump is exact and stable; verify enforces the policy', () {
      final circle = ModelDef(name: 'BaselineCircle', fields: [
        FieldDef(name: 'Radius', order: 0, type: 'float64'),
      ]);
      final square = ModelDef(name: 'BaselineSquare', fields: [
        FieldDef(name: 'Side', order: 0, type: 'float64'),
      ]);
      final shape =
          UnionDef(name: 'BaselineShape', cases: {1: circle, 2: square});
      final doc = ModelDef(name: 'BaselineDoc', fields: [
        FieldDef(name: 'Title', order: 0, type: 'string'),
        FieldDef(name: 'Shape', order: 1, type: 'union', union: shape),
        FieldDef(name: 'Count', order: 2, type: 'uint32'),
        FieldDef(name: 'Note', order: 3, type: 'string', optional: true),
      ]);
      final baseline = dumpBaseline([doc, shape]);
      const expected =
          "# StreamScribe wire baseline v1. Lines: 'Type.Member: Order' and 'Type#tag: Case'.\n"
          '# Regenerate with ScribeDebug.DumpBaseline() only for intentional protocol changes and review the diff.\n'
          'BaselineCircle.Radius: 0\n'
          'BaselineDoc.Title: 0\n'
          'BaselineDoc.Shape: 1\n'
          'BaselineDoc.Count: 2\n'
          'BaselineDoc.Note: 3\n'
          'BaselineShape#1: BaselineCircle\n'
          'BaselineShape#2: BaselineSquare\n'
          'BaselineSquare.Side: 0';
      expect(baseline, expected);
      verifyBaseline(baseline, [doc, shape]);
      expect(baselinesMatch(baseline, baseline), isTrue);
      expect(
          baselinesMatch(
              baseline, baseline.split('\n').reversed.join('\n')),
          isTrue);
      expect(
          baselinesMatch(baseline,
              baseline.replaceAll('BaselineDoc.Count: 2', 'BaselineDoc.Count: 3')),
          isFalse);
    });
  });
}
