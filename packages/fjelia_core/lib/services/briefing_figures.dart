/// Whether a briefing's figures come from the data it was written from.
///
/// Counting figures threw out good cloud briefings (23 Dec 2026: six well
/// placed figures were the limit). What matters is that none is invented:
/// each figure in the text has to be in the context, or follow from it the
/// way a writer derives one, or be ordinary wording (a count, a time, a
/// date). Pure computation.
library;

import 'dart:math' as math;

/// The figures of [text] that neither [context] holds nor anything derived
/// from it explains, as written; empty when all are known.
///
/// Known is a figure that, rounded as written, is a context value; a
/// conversion of one (hours and minutes, a share as a percentage); the
/// difference or percentage change of two of a size; the mean of three or more
/// consecutive values of one context list; or everyday wording: a count up
/// to ten, a number of days or weeks, a time of day, a date or a year.
List<String> briefingUnknownFigures(String text, String context) {
  final values = _contextValues(context);
  final known = <double>{
    for (final v in values.all) ...[
      v,
      v.abs(),
      v * 60,
      v / 60,
      (v - v.truncate()).abs() * 60,
      v * 100,
    ],
    for (final list in values.lists) ..._means(list),
  };
  final pairs = values.all.length > 400
      ? values.all.sublist(0, 400)
      : values.all;
  final unknown = <String>[];
  for (final m in _figure.allMatches(text)) {
    final written = m[0]!;
    if (_everyday(text, m)) continue;
    final n = double.parse(written.replaceAll(',', '.'));
    final decimals = written.contains(RegExp('[.,]'))
        ? written.length - written.indexOf(RegExp('[.,]')) - 1
        : 0;
    // Rounded as written, and a little more for values rounded twice.
    final tolerance = 0.5 * math.pow(10, -decimals) + 1e-9;
    bool near(double v) =>
        (n - v).abs() <= tolerance || (n - v).abs() <= v.abs() * .01;
    if (known.any(near)) continue;
    var derived = false;
    for (var i = 0; i < pairs.length && !derived; i++) {
      for (var j = 0; j < pairs.length && !derived; j++) {
        if (i == j) continue;
        final a = pairs[i], b = pairs[j];
        // Only values of a size are compared: "0.9 h short of 7.8", "44
        // against an average of 22". Sums, and differences of anything
        // with anything, would explain almost every number (30.8 + 21
        // passed for an invented 52).
        final small = math.min(a.abs(), b.abs()),
            large = math.max(a.abs(), b.abs());
        if (large == 0 || small < large * .5) continue;
        derived =
            near((a - b).abs()) ||
            (b != 0 && (n - ((a - b) / b * 100).abs()).abs() <= 1);
      }
    }
    if (!derived) unknown.add(written);
  }
  return unknown;
}

/// A figure as a briefing writes it: digits, maybe a decimal comma or point.
final _figure = RegExp(r'(?<![\d.,])\d+(?:[.,]\d+)?(?![\d])');

/// Whether the figure [m] in [text] is ordinary wording rather than data.
bool _everyday(String text, RegExpMatch m) {
  final written = m[0]!;
  final after = text.substring(m.end).trimLeft().toLowerCase();
  final before = m.start == 0 ? '' : text.substring(0, m.start);
  final whole = !written.contains(RegExp('[.,]'));
  final value = double.parse(written.replaceAll(',', '.'));
  // A time of day: 07:18, 22 Uhr, 10 pm.
  if (before.endsWith(':') || after.startsWith(':')) return true;
  if (whole &&
      value <= 24 &&
      RegExp(r'^(uhr|o.clock|am\b|pm\b|h\b)').hasMatch(after)) {
    return true;
  }
  // A small count ("2 Einheiten", "in 3 Tagen", "7-Tage").
  if (whole && value <= 10) return true;
  // A number of days or weeks, a date, a year.
  if (whole &&
      value <= 31 &&
      RegExp(
        r'^(-?\s?)(tag|tage|tagen|day|days|woche|wochen|week|weeks|nacht|nächte|nights)\b',
      ).hasMatch(after)) {
    return true;
  }
  if (whole &&
      value <= 31 &&
      RegExp(
        r'^\.\s?(januar|februar|märz|april|mai|juni|juli|august|september|oktober|november|dezember)',
      ).hasMatch(after)) {
    return true;
  }
  if (whole && value >= 2000 && value <= 2100) return true;
  return false;
}

/// Every number of [context], and the numbers of each bracketed list in
/// order (for means over consecutive values).
({List<double> all, List<List<double>> lists}) _contextValues(String context) {
  // The context writes decimals with a point; its commas part values
  // ("[17,21,14]" is three values, not 17.21 and 14).
  double parse(String s) => double.parse(s);
  final number = RegExp(r'-?\d+(?:\.\d+)?');
  final all = [for (final m in number.allMatches(context)) parse(m[0]!)];
  final lists = [
    for (final group in RegExp(r'\[[^\[\]]*\]').allMatches(context))
      [for (final m in number.allMatches(group[0]!)) parse(m[0]!)],
  ];
  return (all: all, lists: lists);
}

/// The means of every run of three to fourteen consecutive values of
/// [list].
Iterable<double> _means(List<double> list) sync* {
  for (var start = 0; start < list.length; start++) {
    var sum = 0.0;
    for (var end = start; end < list.length && end - start < 14; end++) {
      sum += list[end];
      final count = end - start + 1;
      if (count >= 3) yield sum / count;
    }
  }
}
