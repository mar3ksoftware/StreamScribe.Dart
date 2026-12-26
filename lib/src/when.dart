// Conditional members (WIRE-SPEC section 8): grammar is a bare member
// name (bool true / integral non-zero) or "Member == literal" /
// "Member != literal", where literals are booleans, enum member names,
// or integers (decimal or 0x hex).

import 'errors.dart';
import 'types.dart';

/// A parsed `when` condition: a source member plus truthiness or an
/// equality/inequality test against a literal.
class WhenCondition {
  /// Creates a condition.
  const WhenCondition({required this.source, required this.op, this.literal});

  /// Source member name.
  final String source;

  /// 'eq', 'ne' or 'truthy'.
  final String op;

  /// Literal for eq/ne conditions.
  final Object? literal;
}

final Map<FieldDef, WhenCondition> _whenCache = {};

Object? _parseWhenLiteral(String text, FieldDef source) {
  final t = text.trim();
  if (source.type == 'bool') {
    if (t == 'true') return true;
    if (t == 'false') return false;
    throw ScribeFormatError(
        "When literal '$text' is not a boolean (member '${source.name}').");
  }
  if (source.type == 'enum' &&
      source.enumType?.values != null &&
      source.enumType!.values!.containsKey(t)) {
    return source.enumType!.values![t];
  }
  if (RegExp(r'^-?0x[0-9a-fA-F]+$').hasMatch(t)) {
    final negative = t.startsWith('-');
    final v = BigInt.parse('0x${t.replaceFirst(RegExp(r'^-?0x'), '')}');
    final signed = negative ? -v : v;
    return _fitInt(signed);
  }
  if (RegExp(r'^-?\d+$').hasMatch(t)) {
    return _fitInt(BigInt.parse(t));
  }
  if (source.type == 'enum') {
    throw ScribeFormatError(
        "When literal '$text' is not a known ${source.enumType?.underlying ?? 'enum'} member name or number (member '${source.name}').");
  }
  throw ScribeFormatError(
      "When literal '$text' is not an integer (member '${source.name}').");
}

Object _fitInt(BigInt v) {
  if (v <= BigInt.from(9223372036854775807) &&
      v >= -(BigInt.one << 63)) {
    return v.toInt();
  }
  return v;
}

/// Parses (and caches) a field's `when` condition against its model.
WhenCondition getWhen(FieldDef field, ModelDef model) {
  final cached = _whenCache[field];
  if (cached != null) return cached;
  final match = RegExp(r'^([A-Za-z_][A-Za-z0-9_]*)\s*(?:(==|!=)\s*(.+?)\s*)?$')
      .firstMatch((field.when ?? '').trim());
  if (match == null) {
    throw ScribeFormatError(
        "Invalid When condition '${field.when}' on member '${field.name}'.");
  }
  final sourceName = match.group(1)!;
  FieldDef? source;
  for (final f in model.fields) {
    if (f.name == sourceName) {
      source = f;
      break;
    }
  }
  if (source == null) {
    throw ScribeFormatError(
        "When on member '${field.name}' refers to unknown member '$sourceName'.");
  }
  final condition = match.group(2) == null
      ? WhenCondition(source: sourceName, op: 'truthy')
      : WhenCondition(
          source: sourceName,
          op: match.group(2) == '==' ? 'eq' : 'ne',
          literal: _parseWhenLiteral(match.group(3)!, source),
        );
  _whenCache[field] = condition;
  return condition;
}

bool _valuesEqual(Object? a, Object? b) {
  if (a is bool || b is bool) return a == b;
  if (a is BigInt || b is BigInt || a is int || b is int) {
    try {
      return bigIntOf(a) == bigIntOf(b);
    } catch (_) {
      return false;
    }
  }
  return a == b;
}

/// Converts an integral value to [BigInt] for comparisons.
BigInt bigIntOf(Object? v) {
  if (v is BigInt) return v;
  if (v is int) return BigInt.from(v);
  throw ArgumentError('not an integer: $v');
}

/// Evaluates a parsed `when` condition against a partially
/// decoded/encoded object (earlier members are already present).
bool evaluateWhen(WhenCondition condition, Map<String, Object?> obj) {
  final v = obj[condition.source];
  if (condition.op == 'truthy') {
    if (v is BigInt) return v != BigInt.zero;
    if (v is bool) return v;
    return v != null && v != 0;
  }
  final eq = _valuesEqual(v, condition.literal);
  return condition.op == 'eq' ? eq : !eq;
}
