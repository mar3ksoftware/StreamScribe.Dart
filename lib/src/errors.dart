// Error types and shared safety limits for the StreamScribe Dart port.
// Mirrors ScribeSerializerOptions defaults and the .NET exception split
// (ScribeSerializationException / EndOfStreamException / FormatException).

/// Default cap for a single prefixed read (ScribeSerializerOptions.MaxArrayLength).
const int defaultMaxArrayLength = 1000000;

/// Default maximum nested-model depth (ScribeSerializerOptions.MaxDepth).
const int defaultMaxDepth = 64;

/// A value does not conform to the wire format (FormatException in .NET).
/// Base class of the other typed errors in this library.
class ScribeFormatError implements Exception {
  /// Creates the error with a message.
  const ScribeFormatError(this.message);

  /// Human-readable error message.
  final String message;

  @override
  String toString() => 'ScribeFormatError: $message';
}

/// Input ended before the value was complete (EndOfStreamException in .NET).
class ScribeTruncatedInputError implements Exception {
  /// Creates the error with a message.
  const ScribeTruncatedInputError(this.message);

  /// Human-readable error message.
  final String message;

  @override
  String toString() => 'ScribeTruncatedInputError: $message';
}

/// A required stream context was not provided (ContextNullException in
/// .NET, e.g. building an immutable stream with no context set).
class ContextNullError extends ScribeFormatError {
  /// Creates the error, by default with the .NET message.
  const ContextNullError([super.message = 'The stream context is null.']);
}

/// A cursor move would leave the stream bounds (PointerOverflowException
/// in .NET).
class PointerOverflowError extends ScribeFormatError {
  /// Creates the error with a message.
  PointerOverflowError(super.message);
}
