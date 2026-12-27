// Message framing and tagged envelopes (WIRE-SPEC section 14): by
// default 4-byte little-endian length-prefixed frames (configurable
// to 1- or 2-byte prefixes via [ScribeFramingOptions]), async stream
// framing over [Stream] chunk sources, and strictly-increasing
// tag + length + payload envelopes for independently versioned fields.

import 'dart:async';
import 'dart:typed_data' hide Endian;

import 'errors.dart';
import 'lz4.dart';
import 'model.dart';
import 'reader.dart';
import 'types.dart';
import 'writer.dart';

/// Width of a frame's payload-length prefix.
enum ScribeFrameLengthPrefix { u8, u16, u32 }

/// Per-frame payload compression for framing.
enum ScribeFrameCompression { none, lz4 }

/// Frame length-prefix options: the width and byte order of the
/// payload-length prefix preceding each frame. The defaults (`u32`,
/// little-endian) produce frames byte-identical to earlier releases.
class ScribeFramingOptions {
  /// Creates framing options.
  const ScribeFramingOptions(
      {this.lengthPrefix, this.endian, this.compression});

  /// Length prefix width: u8 (max 255 bytes), u16 (max 65,535) or u32.
  /// Default u32.
  final ScribeFrameLengthPrefix? lengthPrefix;

  /// Byte order for u16/u32 prefixes ('u8' has none). Default little.
  final Endian? endian;

  /// Per-frame payload compression: none (default) writes payloads
  /// verbatim, lz4 wraps each payload as VarUInt32 original length +
  /// VarUInt32 compressed length + LZ4 block.
  final ScribeFrameCompression? compression;
}

class _ResolvedFraming {
  const _ResolvedFraming(
      this.prefix, this.endian, this.headerSize, this.maxPayload, this.compression);
  final ScribeFrameLengthPrefix prefix;
  final Endian endian;
  final int headerSize;
  final int maxPayload;
  final ScribeFrameCompression compression;
}

_ResolvedFraming _resolveFraming(ScribeFramingOptions? options) {
  final prefix = options?.lengthPrefix ?? ScribeFrameLengthPrefix.u32;
  return _ResolvedFraming(
    prefix,
    options?.endian ?? Endian.little,
    prefix == ScribeFrameLengthPrefix.u8 ? 1 : prefix == ScribeFrameLengthPrefix.u16 ? 2 : 4,
    prefix == ScribeFrameLengthPrefix.u8
        ? 0xff
        : prefix == ScribeFrameLengthPrefix.u16
            ? 0xffff
            : 0xffffffff,
    options?.compression ?? ScribeFrameCompression.none,
  );
}

/// Wraps a frame payload for LZ4 compression framing: VarUInt32
/// original length + VarUInt32 compressed length + raw LZ4 block; an
/// empty payload is two zero prefixes.
Uint8List compressFramePayload(Uint8List payload,
    [int maxLength = defaultMaxArrayLength]) {
  if (payload.length > maxLength) {
    throw ScribeFormatError(
        'Frame payload of ${payload.length} byte(s) exceeds the maximum of $maxLength (MaxArrayLength) and cannot be LZ4-compressed.');
  }
  final writer = WireWriter();
  if (payload.isEmpty) {
    writer.writeVarUInt32(0);
    writer.writeVarUInt32(0);
    return writer.toBytes();
  }
  final compressed = encodeLz4Block(payload);
  writer.writeVarUInt32(payload.length);
  writer.writeVarUInt32(compressed.length);
  writer.writeBytes(compressed);
  return writer.toBytes();
}

/// Reverses [compressFramePayload]; rejects trailing bytes.
Uint8List decompressFramePayload(Uint8List payload,
    [int maxLength = defaultMaxArrayLength]) {
  final reader = WireReader(payload, maxLength);
  final originalLength = reader.readVarUInt32();
  final compressedLength = reader.readVarUInt32();
  if (originalLength > maxLength) {
    throw ScribeFormatError(
        'Compressed frame declares an original length of $originalLength byte(s), which exceeds the maximum of $maxLength (MaxArrayLength).');
  }
  if (compressedLength > maxLength) {
    throw ScribeFormatError(
        'Compressed frame declares a compressed length of $compressedLength byte(s), which exceeds the maximum of $maxLength (MaxArrayLength).');
  }
  if (originalLength == 0 && compressedLength == 0) {
    if (!reader.atEnd) {
      throw const ScribeFormatError(
          'Compressed frame has trailing bytes after the LZ4 block.');
    }
    return Uint8List(0);
  }
  final compressed = reader.readBytesExact(compressedLength);
  if (!reader.atEnd) {
    throw const ScribeFormatError(
        'Compressed frame has trailing bytes after the LZ4 block.');
  }
  return decodeLz4Block(compressed, originalLength, maxLength);
}

void _checkFramePayloadLength(int length, _ResolvedFraming framing) {
  if (length > framing.maxPayload) {
    throw ScribeFormatError(
        'Frame payload is $length bytes, which exceeds the maximum of ${framing.maxPayload} bytes for a ${framing.prefix.name} length prefix. Use a wider lengthPrefix (ScribeFramingOptions).');
  }
}

void _writeFrameLength(WireWriter writer, int length, _ResolvedFraming framing) {
  switch (framing.prefix) {
    case ScribeFrameLengthPrefix.u8:
      writer.writeUInt8(length);
      break;
    case ScribeFrameLengthPrefix.u16:
      writer.writeUInt16(length, framing.endian);
      break;
    case ScribeFrameLengthPrefix.u32:
      writer.writeUInt32(length, framing.endian);
      break;
  }
}

int _readFrameLength(WireReader reader, _ResolvedFraming framing) {
  switch (framing.prefix) {
    case ScribeFrameLengthPrefix.u8:
      return reader.readUInt8();
    case ScribeFrameLengthPrefix.u16:
      return reader.readUInt16(framing.endian);
    case ScribeFrameLengthPrefix.u32:
      return reader.readUInt32(framing.endian);
  }
}

int _decodeFrameLength(Uint8List header, _ResolvedFraming framing) {
  switch (framing.prefix) {
    case ScribeFrameLengthPrefix.u8:
      return header[0];
    case ScribeFrameLengthPrefix.u16:
      return framing.endian == Endian.big
          ? (header[0] << 8) | header[1]
          : header[0] | (header[1] << 8);
    case ScribeFrameLengthPrefix.u32:
      final v = framing.endian == Endian.big
          ? (header[0] << 24) | (header[1] << 16) | (header[2] << 8) | header[3]
          : header[0] | (header[1] << 8) | (header[2] << 16) | (header[3] << 24);
      return v & 0xffffffff;
  }
}

/// Writes one frame: payload-length prefix (UInt32LE by default) +
/// payload. With lz4 compression the payload is LZ4-wrapped first.
void writeMessageFrame(WireWriter writer, Uint8List payload,
    [ScribeFramingOptions? framing]) {
  final resolved = _resolveFraming(framing);
  final effective = resolved.compression == ScribeFrameCompression.lz4
      ? compressFramePayload(payload)
      : payload;
  _checkFramePayloadLength(effective.length, resolved);
  _writeFrameLength(writer, effective.length, resolved);
  writer.writeBytes(effective);
}

/// Reads all frames until a clean end of input. Frame lengths are
/// capped at maxArrayLength (default 1,000,000).
List<Uint8List> readMessageFrames(Uint8List bytes,
    [ScribeOptions? options, ScribeFramingOptions? framing]) {
  final resolved = _resolveFraming(framing);
  final maxLength = options?.maxArrayLength ?? defaultMaxArrayLength;
  final reader = WireReader(bytes, maxLength);
  final frames = <Uint8List>[];
  while (!reader.atEnd) {
    final length = reader.checkLength(_readFrameLength(reader, resolved));
    final raw = reader.readBytesExact(length);
    frames.add(resolved.compression == ScribeFrameCompression.lz4
        ? decompressFramePayload(raw, maxLength)
        : raw);
  }
  return frames;
}

/// One frame found by [scanFrames]: where a length-prefixed frame
/// starts, what its header declares, and whether the buffer contains
/// the whole frame. Diagnostic counterpart of [readMessageFrames].
class ScribeFrameInfo {
  /// Creates frame info.
  const ScribeFrameInfo({
    required this.index,
    required this.offset,
    required this.headerLength,
    required this.payloadOffset,
    required this.declaredLength,
    required this.totalLength,
    required this.isTruncated,
  });

  /// Zero-based position of this frame in the scan.
  final int index;

  /// Byte offset where this frame's length prefix starts.
  final int offset;

  /// Header size (1/2/4 bytes per the framing options).
  final int headerLength;

  /// Byte offset where this frame's payload starts.
  final int payloadOffset;

  /// Payload length declared in the header (0 when truncated).
  final int declaredLength;

  /// Header plus declared payload.
  final int totalLength;

  /// Whether the buffer ends inside this frame.
  final bool isTruncated;
}

/// Scans concatenated length-prefixed frames without decoding
/// payloads. With lz4 compression the declared lengths and payload
/// slices are the compressed on-wire bytes.
List<ScribeFrameInfo> scanFrames(Uint8List bytes, [ScribeFramingOptions? framing]) {
  final resolved = _resolveFraming(framing);
  final out = <ScribeFrameInfo>[];
  var offset = 0;
  while (offset < bytes.length) {
    final remaining = bytes.length - offset;
    if (remaining < resolved.headerSize) {
      out.add(ScribeFrameInfo(
          index: out.length,
          offset: offset,
          headerLength: remaining,
          payloadOffset: offset + remaining,
          declaredLength: 0,
          totalLength: remaining,
          isTruncated: true));
      break;
    }
    final declared = _decodeFrameLength(
        Uint8List.sublistView(bytes, offset, offset + resolved.headerSize),
        resolved);
    if (declared > remaining - resolved.headerSize) {
      out.add(ScribeFrameInfo(
          index: out.length,
          offset: offset,
          headerLength: resolved.headerSize,
          payloadOffset: offset + resolved.headerSize,
          declaredLength: declared,
          totalLength: resolved.headerSize + declared,
          isTruncated: true));
      break;
    }
    out.add(ScribeFrameInfo(
        index: out.length,
        offset: offset,
        headerLength: resolved.headerSize,
        payloadOffset: offset + resolved.headerSize,
        declaredLength: declared,
        totalLength: resolved.headerSize + declared,
        isTruncated: false));
    offset += resolved.headerSize + declared;
  }
  return out;
}

/// Options for tagged envelopes.
class TaggedOptions {
  /// Creates tagged options.
  const TaggedOptions({this.knownTags, this.reservedTags, this.maxMessageLength});

  /// Tags that are known (returned); unknown tags are validated and
  /// skipped. Null = return all.
  final Iterable<int>? knownTags;

  /// Retired tags: writers refuse them, readers skip them.
  final Iterable<int>? reservedTags;

  /// Whole-message cap (bytes). Readers enforce it when supplied.
  final int? maxMessageLength;
}

void _checkMessageLength(Uint8List bytes, int? maxMessageLength) {
  if (maxMessageLength != null && bytes.length > maxMessageLength) {
    throw ScribeFormatError(
        'Tagged envelope of ${bytes.length} byte(s) exceeds the maximum message length $maxMessageLength.');
  }
}

/// Writes a tagged envelope: entries of UInt32LE tag + UInt32LE
/// length + payload, sorted by strictly increasing tag. Tag 0 is
/// reserved.
Uint8List writeTagged(Map<int, Uint8List> entries,
    {Iterable<int>? reservedTags, int? maxMessageLength}) {
  final reserved = {...?reservedTags};
  final list = entries.entries.toList()
    ..sort((a, b) => a.key - b.key);
  final writer = WireWriter();
  var prev = 0;
  for (final entry in list) {
    final tag = entry.key;
    final payload = entry.value;
    if (tag <= 0) {
      throw ScribeFormatError(
          'Tagged envelope tag must be a positive integer, got $tag.');
    }
    if (reserved.contains(tag)) {
      throw ScribeFormatError(
          'Tagged envelope tag $tag is reserved (retired) and cannot be written.');
    }
    if (tag <= prev) {
      throw ScribeFormatError(
          'Tagged envelope tags must be strictly increasing (tag $tag after $prev).');
    }
    prev = tag;
    writer.writeUInt32(tag, Endian.little);
    writer.writeUInt32(payload.length, Endian.little);
    writer.writeBytes(payload);
  }
  final bytes = writer.toBytes();
  _checkMessageLength(bytes, maxMessageLength);
  return bytes;
}

/// Reads a tagged envelope into a map of tag -> payload. Known tags
/// are returned (all tags when `knownTags` is null); unknown and
/// reserved entries are validated and skipped.
Map<int, Uint8List> readTagged(Uint8List bytes, [TaggedOptions? options]) {
  _checkMessageLength(bytes, options?.maxMessageLength);
  final known =
      options?.knownTags == null ? null : {...options!.knownTags!};
  final reserved = {...?options?.reservedTags};
  if (known != null) {
    for (final tag in known) {
      if (reserved.contains(tag)) {
        throw ScribeFormatError(
            'Tagged envelope tag $tag is both known and reserved.');
      }
    }
  }
  final reader = WireReader(bytes);
  final out = <int, Uint8List>{};
  var prev = 0;
  while (!reader.atEnd) {
    final tag = reader.readUInt32(Endian.little);
    final length = reader.readUInt32(Endian.little);
    if (tag == 0) {
      throw const ScribeFormatError('Tagged envelope tag 0 is reserved.');
    }
    if (tag <= prev) {
      throw ScribeFormatError(
          'Tagged envelope tags must be strictly increasing (tag $tag after $prev).');
    }
    prev = tag;
    final payload = reader.readBytesExact(length);
    if (reserved.contains(tag)) continue;
    if (known == null || known.contains(tag)) out[tag] = payload;
  }
  return out;
}

/// One tagged field with its payload copied out of the message — the
/// building block for preserving unknown fields across a
/// decode/rewrite round-trip.
class ScribeTaggedField {
  /// Creates a tagged field.
  const ScribeTaggedField({required this.tag, required this.payload});

  /// Positive, strictly increasing tag (tag 0 is reserved).
  final int tag;

  /// Payload bytes copied from the message.
  final Uint8List payload;
}

/// Reads every field of a tagged message in wire order, including
/// tags this peer does not understand.
List<ScribeTaggedField> readAllFields(Uint8List bytes, {int? maxMessageLength}) {
  _checkMessageLength(bytes, maxMessageLength);
  final reader = WireReader(bytes);
  final out = <ScribeTaggedField>[];
  var prev = 0;
  while (!reader.atEnd) {
    final tag = reader.readUInt32(Endian.little);
    final length = reader.readUInt32(Endian.little);
    if (tag == 0) {
      throw const ScribeFormatError('Tagged envelope tag 0 is reserved.');
    }
    if (tag <= prev) {
      throw ScribeFormatError(
          'Tagged envelope tags must be strictly increasing (tag $tag after $prev).');
    }
    prev = tag;
    out.add(ScribeTaggedField(tag: tag, payload: reader.readBytesExact(length)));
  }
  return out;
}

/// Writes tagged fields in the given order (validating strictly
/// increasing positive tags), so unknown fields survive a
/// decode/modify/rewrite round-trip in their original positions.
Uint8List writeAllFields(Iterable<ScribeTaggedField> fields,
    {Iterable<int>? reservedTags, int? maxMessageLength}) {
  final reserved = {...?reservedTags};
  final writer = WireWriter();
  var prev = 0;
  for (final field in fields) {
    final tag = field.tag;
    if (tag <= 0) {
      throw ScribeFormatError(
          'Tagged envelope tag must be a positive integer, got $tag.');
    }
    if (reserved.contains(tag)) {
      throw ScribeFormatError(
          'Tagged envelope tag $tag is reserved (retired) and cannot be written.');
    }
    if (tag <= prev) {
      throw ScribeFormatError(
          'Tagged envelope tags must be strictly increasing (tag $tag after $prev).');
    }
    prev = tag;
    writer.writeUInt32(tag, Endian.little);
    writer.writeUInt32(field.payload.length, Endian.little);
    writer.writeBytes(field.payload);
  }
  final bytes = writer.toBytes();
  _checkMessageLength(bytes, maxMessageLength);
  return bytes;
}

/// One tagged field found by [scanTaggedFields].
class ScribeTaggedFieldInfo {
  /// Creates tagged field info.
  const ScribeTaggedFieldInfo({
    required this.index,
    required this.tag,
    required this.offset,
    required this.headerLength,
    required this.payloadOffset,
    required this.declaredLength,
    required this.isTruncated,
    required this.isOutOfOrder,
  });

  /// Zero-based position of this field in the scan.
  final int index;

  /// Tag read from the header, or 0 when the header is truncated.
  final int tag;

  /// Byte offset where this field's header starts.
  final int offset;

  /// Header size (8 for a complete header).
  final int headerLength;

  /// Byte offset where this field's payload starts.
  final int payloadOffset;

  /// Payload length declared in the header (0 when truncated).
  final int declaredLength;

  /// Whether the message ends inside this field.
  final bool isTruncated;

  /// Whether the tag violates the strictly increasing, positive order.
  final bool isOutOfOrder;
}

/// Scans one tagged message and reports where each field starts,
/// without decoding payloads.
List<ScribeTaggedFieldInfo> scanTaggedFields(Uint8List bytes) {
  final out = <ScribeTaggedFieldInfo>[];
  var offset = 0;
  var prev = 0;
  while (offset < bytes.length) {
    final remaining = bytes.length - offset;
    if (remaining < 8) {
      out.add(ScribeTaggedFieldInfo(
          index: out.length,
          tag: 0,
          offset: offset,
          headerLength: remaining,
          payloadOffset: offset + remaining,
          declaredLength: 0,
          isTruncated: true,
          isOutOfOrder: false));
      break;
    }
    int readLe32(int at) =>
        bytes[at] |
        (bytes[at + 1] << 8) |
        (bytes[at + 2] << 16) |
        (bytes[at + 3] << 24);
    final tag = readLe32(offset);
    final length = readLe32(offset + 4);
    if (tag <= prev) {
      out.add(ScribeTaggedFieldInfo(
          index: out.length,
          tag: tag,
          offset: offset,
          headerLength: 8,
          payloadOffset: offset + 8,
          declaredLength: length,
          isTruncated: false,
          isOutOfOrder: true));
      break;
    }
    if (length > remaining - 8) {
      out.add(ScribeTaggedFieldInfo(
          index: out.length,
          tag: tag,
          offset: offset,
          headerLength: 8,
          payloadOffset: offset + 8,
          declaredLength: length,
          isTruncated: true,
          isOutOfOrder: false));
      break;
    }
    out.add(ScribeTaggedFieldInfo(
        index: out.length,
        tag: tag,
        offset: offset,
        headerLength: 8,
        payloadOffset: offset + 8,
        declaredLength: length,
        isTruncated: false,
        isOutOfOrder: false));
    offset += 8 + length;
    prev = tag;
  }
  return out;
}

// ---------------------------------------------------------------------------
// Async stream framing: frames are pulled from a [Stream] of byte
// chunks — sockets, files, test streams — and pushed to a chunk sink.
// ---------------------------------------------------------------------------

/// Destination for framed bytes: a callback receiving each chunk.
typedef ChunkSink = FutureOr<void> Function(Uint8List chunk);

/// Source of byte chunks for async framing.
typedef ChunkSource = Stream<Uint8List>;

class _ChunkReader {
  _ChunkReader(this._iterator);
  final StreamIterator<Uint8List> _iterator;
  Uint8List _buf = Uint8List(0);
  var _pos = 0;
  var _done = false;

  int get _buffered => _buf.length - _pos;

  Future<bool> _fillUntil(int count) async {
    while (_buffered < count && !_done) {
      final hasNext = await _iterator.moveNext();
      if (!hasNext) {
        _done = true;
        break;
      }
      final value = _iterator.current;
      if (value.isEmpty) continue;
      final next = Uint8List(_buffered + value.length);
      next.setRange(0, _buffered, _buf, _pos);
      next.setRange(_buffered, _buffered + value.length, value);
      _buf = next;
      _pos = 0;
    }
    return _buffered >= count;
  }

  Future<Uint8List> _readExact(int count, String what) async {
    if (!await _fillUntil(count)) {
      throw ScribeTruncatedInputError(
          'Truncated input: $what ends after $_buffered of $count byte(s).');
    }
    final out = Uint8List.fromList(_buf.sublist(_pos, _pos + count));
    _pos += count;
    if (_pos == _buf.length) {
      _buf = Uint8List(0);
      _pos = 0;
    }
    return out;
  }

  /// Reads one frame, or null on clean end of input at a frame boundary.
  Future<Uint8List?> readFrame(int maxLength, _ResolvedFraming framing) async {
    if (!await _fillUntil(framing.headerSize)) {
      if (_buffered == 0) return null;
      throw ScribeTruncatedInputError(
          'Truncated input: frame header ends after $_buffered byte(s).');
    }
    final header = await _readExact(framing.headerSize, 'frame header');
    final unsigned = _decodeFrameLength(header, framing);
    if (unsigned > maxLength) {
      throw ScribeFormatError(
          'Length $unsigned exceeds the maximum of $maxLength (MaxArrayLength).');
    }
    final raw = await _readExact(unsigned, 'frame payload');
    return framing.compression == ScribeFrameCompression.lz4
        ? decompressFramePayload(raw, maxLength)
        : raw;
  }

  Future<void> close() async {
    await _iterator.cancel();
  }
}

/// Writes one length-prefixed frame (payload bytes) to a chunk sink.
Future<void> writeMessageFrameAsync(
    ChunkSink sink, Uint8List payload, [ScribeFramingOptions? framing]) async {
  final writer = WireWriter();
  writeMessageFrame(writer, payload, framing);
  await sink(writer.toBytes());
}

/// Serializes a model and writes it as one length-prefixed frame.
Future<void> writeMessageAsync(ChunkSink sink, ModelDef model,
    Map<String, Object?> value,
    [ScribeOptions? options, ScribeFramingOptions? framing]) async {
  await writeMessageFrameAsync(
      sink, serialize(model, value, options), framing);
}

/// Reads exactly one frame from a chunk source. Throws
/// [ScribeTruncatedInputError] on clean EOF or truncation.
Future<Uint8List> readMessageFrameAsync(ChunkSource source,
    [ScribeOptions? options, ScribeFramingOptions? framing]) async {
  final reader = _ChunkReader(StreamIterator(source));
  try {
    final frame = await reader.readFrame(
        options?.maxArrayLength ?? defaultMaxArrayLength,
        _resolveFraming(framing));
    if (frame == null) {
      throw const ScribeTruncatedInputError(
          'Truncated input: stream ended before a frame header.');
    }
    return frame;
  } finally {
    await reader.close();
  }
}

/// Reads the first frame from a chunk source and deserializes it as a model.
Future<Map<String, Object?>> readMessageAsync(
    ChunkSource source, ModelDef model,
    [ScribeOptions? options, ScribeFramingOptions? framing]) async {
  final payload = await readMessageFrameAsync(source, options, framing);
  return deserialize(model, payload, options);
}

/// Yields frames from a chunk source until a clean end of input.
Stream<Uint8List> readMessageFramesAsync(ChunkSource source,
    [ScribeOptions? options, ScribeFramingOptions? framing]) async* {
  final reader = _ChunkReader(StreamIterator(source));
  final resolved = _resolveFraming(framing);
  try {
    for (;;) {
      final frame = await reader.readFrame(
          options?.maxArrayLength ?? defaultMaxArrayLength, resolved);
      if (frame == null) return;
      yield frame;
    }
  } finally {
    await reader.close();
  }
}

/// Yields deserialized models from a chunk source until a clean end
/// of input.
Stream<Map<String, Object?>> readMessagesAsync(
    ChunkSource source, ModelDef model,
    [ScribeOptions? options, ScribeFramingOptions? framing]) async* {
  await for (final payload
      in readMessageFramesAsync(source, options, framing)) {
    yield deserialize(model, payload, options);
  }
}
