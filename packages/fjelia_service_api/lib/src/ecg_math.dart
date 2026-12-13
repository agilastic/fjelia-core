import 'dart:math' as math;

/// Small numeric and text helpers shared by the app's ECG analysis and the
/// clinical reading of the optional service: one implementation for both.

/// Pearson correlation of [a] and [b] over their common length; 0 below
/// three values or without variation.
double ecgCorrelation(List<double> a, List<double> b) {
  final n = math.min(a.length, b.length);
  if (n < 3) return 0;
  final ma = a.take(n).reduce((x, y) => x + y) / n,
      mb = b.take(n).reduce((x, y) => x + y) / n;
  var num = 0.0, da = 0.0, db = 0.0;
  for (var i = 0; i < n; i++) {
    num += (a[i] - ma) * (b[i] - mb);
    da += (a[i] - ma) * (a[i] - ma);
    db += (b[i] - mb) * (b[i] - mb);
  }
  return da == 0 || db == 0 ? 0 : num / math.sqrt(da * db);
}

/// Sample standard deviation; 0 below two values.
double ecgStd(List<double> values) {
  if (values.length < 2) return 0;
  final mean = values.reduce((a, b) => a + b) / values.length;
  return math.sqrt(
    values.fold<double>(0, (a, v) => a + (v - mean) * (v - mean)) /
        (values.length - 1),
  );
}

/// A value for the coach's context: `na` when missing, one decimal.
String ecgNa(num? v, String unit) =>
    v == null ? 'na' : '${v is double ? v.toStringAsFixed(1) : v}$unit';

/// Text for the coach's context without the characters of its own format.
String ecgClean(String s) => s.replaceAll(RegExp(r'[,:\[\]]'), ' ').trim();
