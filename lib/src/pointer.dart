// InteractivePointer: a bounded cursor over an index range — the Dart
// analogue of .NET's IInteractivePointer / InteractivePointer (the
// internal cursor type behind the stream contexts; exported here
// directly so protocol walkers can reuse the same boundary semantics).

import 'errors.dart';

/// A cursor confined to [start, stop]. Moves that would leave the
/// range throw [PointerOverflowError] and leave the cursor untouched.
class InteractivePointer {
  /// Creates a pointer confined to [start, stop], at [start].
  InteractivePointer(this._startBound, this._stopBound) : _cur = _startBound;

  int _startBound;
  int _stopBound;
  int _cur;

  /// Current position.
  int get current => _cur;

  /// Start (lower) boundary.
  int get start => _startBound;

  /// Stop (upper) boundary.
  int get stop => _stopBound;

  /// Moves the cursor by +1.
  void advance() => _projected(1);

  /// Moves the cursor by -1.
  void regress() => _projected(-1);

  /// Moves the cursor by a signed offset.
  void setOffset(int offset) => _projected(offset);

  /// Sets the absolute cursor position.
  void setPosition(int position) => _projected(position, true);

  /// Changes both boundaries; the current position must stay inside.
  void setBoundaries(int start, int stop) {
    _validateBoundaries(start, stop);
    _startBound = start;
    _stopBound = stop;
  }

  /// Changes the start boundary; the current position must stay >= it.
  void setStartBoundary(int start) {
    _validateBoundaries(start, _stopBound);
    _startBound = start;
  }

  /// Changes the stop boundary; the current position must stay <= it.
  void setStopBoundary(int stop) {
    _validateBoundaries(_startBound, stop);
    _stopBound = stop;
  }

  void _projected(int value, [bool absolute = false]) {
    final projectedValue = absolute ? value : _cur + value;
    if (projectedValue < _startBound || projectedValue > _stopBound) {
      throw PointerOverflowError(
          'Value of $_cur has to be contained within the range of $_startBound..$_stopBound.');
    }
    _cur = projectedValue;
  }

  void _validateBoundaries(int start, int stop) {
    if (_cur < start || stop < _cur) {
      throw PointerOverflowError(
          'Setting boundaries to range of $start..$stop will cause the value of $_cur to overflow.');
    }
  }
}
