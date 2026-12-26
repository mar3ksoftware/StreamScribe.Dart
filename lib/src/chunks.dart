// MemoryPartitioner: split a byte buffer into fixed-size chunks — the
// Dart analogue of .NET's MemoryChunk / MemoryPartitioner. Sync chunks
// are views over the source; the async streaming variant copies each
// full chunk, exactly like its .NET twin, because its source is a
// stream of individual bytes.

import 'dart:async';
import 'dart:typed_data';

import 'errors.dart';

/// One chunk of a partitioned buffer: the bytes plus their starting offset.
class MemoryChunk {
  /// Creates a memory chunk.
  const MemoryChunk({required this.data, required this.position});

  /// The chunk bytes.
  final Uint8List data;

  /// Starting offset of this chunk in the source.
  final int position;
}

void _checkChunkSize(int chunkSize) {
  if (chunkSize <= 0) {
    throw const ScribeFormatError('Chunk size must be > 0.');
  }
}

/// Splits [data] into chunks of [chunkSize] bytes (the last may be
/// shorter). Chunks are views over the source.
Iterable<MemoryChunk> generateChunks(int chunkSize, Uint8List data) {
  _checkChunkSize(chunkSize);
  Iterable<MemoryChunk> generate() sync* {
    for (var position = 0; position < data.length; position += chunkSize) {
      final end = position + chunkSize < data.length
          ? position + chunkSize
          : data.length;
      yield MemoryChunk(
          data: Uint8List.sublistView(data, position, end),
          position: position);
    }
  }

  return generate();
}

/// Streaming chunker: consumes bytes one at a time from [data] and
/// yields each full chunk (copied) plus a final partial chunk.
Stream<MemoryChunk> generateChunksAsyncEnumerable(
    int chunkSize, Stream<int> data) async* {
  _checkChunkSize(chunkSize);
  final buffer = Uint8List(chunkSize);
  var filled = 0;
  var offset = 0;
  await for (final byte in data) {
    buffer[filled++] = byte;
    if (filled == chunkSize) {
      yield MemoryChunk(data: Uint8List.fromList(buffer.sublist(0, filled)), position: offset);
      offset += chunkSize;
      filled = 0;
    }
  }
  if (filled > 0) {
    yield MemoryChunk(data: Uint8List.fromList(buffer.sublist(0, filled)), position: offset);
  }
}

/// Collects [generateChunks] into a list.
Future<List<MemoryChunk>> generateChunksAsync(
    int chunkSize, Uint8List data) async {
  return generateChunks(chunkSize, data).toList();
}
