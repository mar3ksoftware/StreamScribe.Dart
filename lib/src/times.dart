// Time values (WIRE-SPEC section 2): DateTime is Unix milliseconds as
// int64, TimeSpan is .NET ticks (100 ns since 0001-01-01), and
// DateTimeOffset is UTC ticks (int64) + offset minutes (int16). In JSON,
// DateTimeOffset uses clock-tick semantics like the other ports: the
// wall-clock reading is formatting against the ticks themselves with the
// offset appended, so a round-trip preserves both fields exactly.

import 'errors.dart';

/// .NET ticks at the Unix epoch (1970-01-01T00:00:00Z).
const int epochTicks1970 = 621355968000000000;

/// Milliseconds between year 1 and the Unix epoch.
const int epochMsAtYear1 = 62135596800000;

/// A DateTimeOffset value: clock [ticks] plus [offsetMinutes]. As in
/// .NET, `Ticks` is the wall-clock reading; the UTC instant is
/// `ticks - offsetMinutes`. JSON uses the same clock-tick semantics.
class ScribeDateTimeOffset {
  /// Creates a value from clock ticks and an offset in minutes.
  const ScribeDateTimeOffset({required this.ticks, required this.offsetMinutes});

  /// The zero value (year 1, offset 0).
  static const ScribeDateTimeOffset zero =
      ScribeDateTimeOffset(ticks: 0, offsetMinutes: 0);

  /// Clock ticks (100 ns since 0001-01-01T00:00:00, the .NET
  /// DateTimeOffset.Ticks reading written to the wire).
  final int ticks;

  /// Offset from UTC in minutes.
  final int offsetMinutes;

  /// The UTC instant as a [DateTime] (millisecond resolution, like the
  /// TypeScript port's Date).
  DateTime get time => DateTime.fromMillisecondsSinceEpoch(
      (ticks - offsetMinutes * 600000000 - epochTicks1970) ~/ 10000,
      isUtc: true);

  /// The wall-clock reading at [offsetMinutes] as a UTC [DateTime]
  /// (used only for display/JSON formatting).
  DateTime get clockTime =>
      dateTimeFromTicks(ticks);

  /// Builds a value from a wall-clock [time] and an offset in minutes.
  factory ScribeDateTimeOffset.fromClock(DateTime time, int offsetMinutes) {
    final clockTicks = time.millisecondsSinceEpoch * 10000 + epochTicks1970;
    return ScribeDateTimeOffset(
        ticks: clockTicks, offsetMinutes: offsetMinutes);
  }

  @override
  String toString() => formatDateTimeOffsetJson(this);

  @override
  bool operator ==(Object other) =>
      other is ScribeDateTimeOffset &&
      other.ticks == ticks &&
      other.offsetMinutes == offsetMinutes;

  @override
  int get hashCode => Object.hash(ticks, offsetMinutes);
}

/// Converts a [DateTime] to .NET ticks (UTC reading).
int ticksFromDateTime(DateTime value) =>
    value.millisecondsSinceEpoch * 10000 + epochTicks1970;

/// Converts .NET ticks (UTC reading) to a UTC [DateTime]
/// (millisecond resolution).
DateTime dateTimeFromTicks(int ticks) => DateTime.fromMillisecondsSinceEpoch(
    (ticks - epochTicks1970) ~/ 10000,
    isUtc: true);

String _pad(int value, [int width = 2]) =>
    value.toString().padLeft(width, '0');

String _formatFraction(int subSecondTicks) {
  if (subSecondTicks == 0) return '';
  return '.${subSecondTicks.toString().padLeft(7, '0').replaceAll(RegExp(r'0+$'), '')}';
}

/// Formats .NET ticks as an invariant TimeSpan "c" string
/// (e.g. "1.02:03:04.5").
String formatTimeSpanTicks(int ticks) {
  final sign = ticks < 0 ? '-' : '';
  var rest = ticks < 0 ? -ticks : ticks;
  final frac = rest % 10000000;
  rest ~/= 10000000;
  final seconds = rest % 60;
  rest ~/= 60;
  final minutes = rest % 60;
  rest ~/= 60;
  final hours = rest % 24;
  final days = rest ~/ 24;
  return '$sign${days > 0 ? '$days.' : ''}${_pad(hours)}:${_pad(minutes)}:${_pad(seconds)}${_formatFraction(frac)}';
}

/// Parses a TimeSpan "c" string to .NET ticks.
int parseTimeSpanText(String text, String label) {
  final match = RegExp(r'^(-)?(?:(\d+)\.)?(\d{1,2}):(\d{2}):(\d{2})(?:\.(\d{1,7}))?$')
      .firstMatch(text.trim());
  if (match == null) {
    throw ScribeFormatError("Member '$label' must be a TimeSpan string.");
  }
  final sign = match.group(1) != null ? -1 : 1;
  final days = int.parse(match.group(2) ?? '0');
  final totalSeconds =
      ((days * 24 + int.parse(match.group(3)!)) * 60 +
          int.parse(match.group(4)!)) *
          60 +
          int.parse(match.group(5)!);
  final frac = int.parse((match.group(6) ?? '').padRight(7, '0').isEmpty
      ? '0'
      : (match.group(6) ?? '').padRight(7, '0'));
  return sign * (totalSeconds * 10000000 + frac);
}

/// Formats a [DateTime] as ISO 8601 UTC with millisecond precision
/// (the JSON/mapping form shared by all ports).
String formatDateTimeIsoUtc(DateTime value) {
  final utc = value.toUtc();
  return '${_pad(utc.year, 4)}-${_pad(utc.month)}-${_pad(utc.day)}'
      'T${_pad(utc.hour)}:${_pad(utc.minute)}:${_pad(utc.second)}'
      '.${_pad(utc.millisecond, 3)}Z';
}

/// Formats a [ScribeDateTimeOffset] for JSON: the wall-clock reading
/// (clock ticks) plus the offset suffix, millisecond precision.
/// Clock ticks below millisecond resolution are truncated in the text
/// form, exactly like the TypeScript and Python ports.
String formatDateTimeOffsetJson(ScribeDateTimeOffset value) {
  final local = value.clockTime;
  final sign = value.offsetMinutes < 0 ? '-' : '+';
  final abs = value.offsetMinutes.abs();
  return '${_pad(local.year, 4)}-${_pad(local.month)}-${_pad(local.day)}'
      'T${_pad(local.hour)}:${_pad(local.minute)}:${_pad(local.second)}'
      '.${_pad(local.millisecond, 3)}'
      '$sign${_pad(abs ~/ 60)}:${_pad(abs % 60)}';
}

/// Parses an ISO 8601 date-time with 'Z' or ±HH:mm suffix into a
/// [ScribeDateTimeOffset] with clock-tick semantics.
ScribeDateTimeOffset parseDateTimeOffsetText(String text, String label) {
  final trimmed = text.trim();
  final match = RegExp(r'(Z|[+-]\d{2}:\d{2})$').firstMatch(trimmed);
  if (match == null) {
    throw ScribeFormatError(
        "Member '$label' must be an ISO 8601 date-time string.");
  }
  final parsed = DateTime.tryParse(trimmed);
  if (parsed == null) {
    throw ScribeFormatError(
        "Member '$label' must be an ISO 8601 date-time string.");
  }
  var offsetMinutes = 0;
  if (match.group(1) != 'Z') {
    final suffix = match.group(1)!;
    final sign = suffix.startsWith('-') ? -1 : 1;
    offsetMinutes = sign *
        (int.parse(suffix.substring(1, 3)) * 60 +
            int.parse(suffix.substring(4, 6)));
  }
  // DateTime.tryParse normalizes to the UTC instant ms. Clock ticks are
  // the UTC instant plus the offset, back in .NET tick space.
  final clockTicks =
      (parsed.millisecondsSinceEpoch + epochMsAtYear1 + offsetMinutes * 60000) *
          10000;
  return ScribeDateTimeOffset(ticks: clockTicks, offsetMinutes: offsetMinutes);
}

/// Formats .NET ticks (UTC reading) as "MM/dd/yyyy HH:mm:ss[.fffffff]",
/// the .NET general date-time shape used by inspect previews.
String formatDateTimeTicksText(int totalTicks) {
  final ms = totalTicks ~/ 10000;
  final frac = totalTicks - ms * 10000;
  final d = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  final date = '${_pad(d.month)}/${_pad(d.day)}/${_pad(d.year, 4)}';
  final time = '${_pad(d.hour)}:${_pad(d.minute)}:${_pad(d.second)}';
  return '$date $time${_formatFraction(frac >= 0 ? frac : -frac)}';
}
