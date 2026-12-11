// From OpenStrap/analytics (AGPL-3.0), lib/src/aggregate/json_support.dart.
// Only the double codecs the cardio-row cache needs are kept here; the rest of
// the original file is not used by the sleep stager. See ../LICENSE.
//
// JSON helpers: non-finite doubles are written as the strings 'NaN',
// 'Infinity' and '-Infinity'.

/// A double as a JSON value: finite stays a number, the rest become strings.
Object encodeDouble(double value) {
  if (value.isFinite) return value;
  if (value.isNaN) return 'NaN';
  return value > 0 ? 'Infinity' : '-Infinity';
}

/// Inverse of [encodeDouble]; an int is accepted for a double.
double decodeDouble(Object? value) {
  if (value is num) return value.toDouble();
  if (value == 'NaN') return double.nan;
  if (value == 'Infinity') return double.infinity;
  if (value == '-Infinity') return double.negativeInfinity;
  throw const FormatException('Invalid number');
}
