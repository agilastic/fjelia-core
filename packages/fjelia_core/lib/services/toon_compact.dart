/// Lossless, model-readable compaction of the FjeliaAI context (TOON), after
/// tokenreducer (github.com/agilastic/tokenreducer): several representations
/// of each run of dated lines are made, only those that turn back into
/// exactly the original lines are kept, and the shortest wins.
///
/// A run of dated lines (`- [D:2026-12-14,Type:run,Dur:45min]`) becomes a
/// table: the union of their fields once, then one line of values per entry,
/// an empty cell where an entry has no such field. A field with the same
/// value in every entry is written once in the header (`Src=plan`).
/// [expandToon] turns it back. Pure computation.
library;

import 'dart:convert';

/// Explains [compactToon]'s tables to the model; sent only with tables.
const toonCompactRule =
    'A [Rows:field|field|...] line names the fields of the lines indented '
    'below it, whose values follow in that order, separated by |; an empty '
    'value means the entry has none. A field=value in that line holds for '
    'every entry; Year=yyyy says the D dates (month-day) are in that year. ';

/// [toonCompactRule] for a small context window.
const toonCompactRuleShort =
    ' [Rows:a|b] heads a table: each line below gives a and b in order, '
    'empty = none; a=v holds for every line; Year=yyyy is the year of D. ';

final _dated = RegExp(r'^(\s*)- \[D:(.*)\]$');
final _field = RegExp(r',(?=[A-Za-z][A-Za-z0-9%]*:)');
final _rows = RegExp(r'^(\s*)- \[Rows:(.*)\]$');
final _fullDate = RegExp(r'^(\d{4})-\d\d-\d\d$');

/// One dated line's fields in order; null when it is none, or a value holds
/// a character the table uses (`|`, `=`) or ends in a way the line cannot
/// be told apart from (`]`).
({String indent, List<(String, String)> fields})? _parse(String line) {
  final m = _dated.firstMatch(line);
  if (m == null) return null;
  final parts = m.group(2)!.split(_field);
  final fields = <(String, String)>[('D', parts.first)];
  for (final p in parts.skip(1)) {
    final at = p.indexOf(':');
    fields.add((p.substring(0, at), p.substring(at + 1)));
  }
  for (final (k, v) in fields) {
    if (v.contains('|') || v.contains('=') || k.contains('=')) return null;
  }
  // A field twice in one line cannot be a table column.
  if ({for (final (k, _) in fields) k}.length != fields.length) return null;
  return (indent: m.group(1)!, fields: fields);
}

String _line(String indent, List<(String, String)> fields) =>
    '$indent- [D:${fields.first.$2}'
    '${fields.skip(1).map((f) => ',${f.$1}:${f.$2}').join()}]';

/// The table of [rows] (dated lines' fields, same indent): the union of
/// their fields in first-seen order, constant ones in the header.
List<String> _table(String indent, List<List<(String, String)>> rows) {
  final keys = <String>[];
  for (final r in rows) {
    for (final (k, _) in r) {
      if (!keys.contains(k)) keys.add(k);
    }
  }
  final maps = [
    for (final r in rows) {for (final (k, v) in r) k: v},
  ];
  // Constant: every entry has it, with one value. Not D, the row's key,
  // and only when the order of fields stays recoverable: a constant field
  // keeps its place among the others in every entry.
  final constant = <String, String>{};
  for (final k in keys.skip(1)) {
    final values = {for (final m in maps) m[k]};
    if (values.length == 1 && values.single != null) {
      constant[k] = values.single!;
    }
  }
  final columns = [
    for (final k in keys)
      if (!constant.containsKey(k)) k,
  ];
  // Dates of one year: the year once, the entries' month-day, as the
  // context writes series elsewhere (12-11).
  final years = {for (final m in maps) _fullDate.firstMatch(m['D']!)?[1]};
  final year = years.length == 1 && !keys.contains('Year')
      ? years.single
      : null;
  String cell(Map<String, String> m, String k) {
    final v = m[k] ?? '';
    return k == 'D' && year != null ? v.substring(5) : v;
  }

  final header = [
    columns.join('|'),
    if (year != null) 'Year=$year',
    for (final e in constant.entries) '${e.key}=${e.value}',
  ].join('|');
  return [
    '$indent- [Rows:$header]',
    for (final m in maps)
      '$indent  ${[for (final k in columns) cell(m, k)].join('|')}',
  ];
}

/// [toon] with each run of at least [minRows] dated lines at one indent
/// written as a table, where that is shorter and turns back into exactly
/// the same lines ([expandToon]). Everything else stays as it is.
String compactToon(String toon, {int minRows = 2}) {
  final lines = toon.split('\n');
  final out = <String>[];
  var i = 0;
  while (i < lines.length) {
    final first = _parse(lines[i]);
    if (first == null) {
      out.add(lines[i++]);
      continue;
    }
    var j = i + 1;
    while (j < lines.length) {
      final next = _parse(lines[j]);
      if (next == null || next.indent != first.indent) break;
      j++;
    }
    final original = lines.sublist(i, j);
    if (j - i >= minRows) {
      final table = _table(first.indent, [
        for (final l in original) _parse(l)!.fields,
      ]);
      if (_bytes(table) < _bytes(original) &&
          _sameLines(expandToon(table.join('\n')).split('\n'), original)) {
        out.addAll(table);
        i = j;
        continue;
      }
    }
    out.addAll(original);
    i = j;
  }
  return out.join('\n');
}

/// [compactToon]'s tables turned back into dated lines. Field order within
/// a line follows the table's columns, the header's constant fields last
/// in their own order; [compactToon] only keeps a table where that gives the
/// original lines back.
String expandToon(String toon) {
  final lines = toon.split('\n');
  final out = <String>[];
  var i = 0;
  while (i < lines.length) {
    final m = _rows.firstMatch(lines[i]);
    if (m == null) {
      out.add(lines[i++]);
      continue;
    }
    final indent = m.group(1)!;
    final parts = m.group(2)!.split('|');
    final columns = [
      for (final p in parts)
        if (!p.contains('=')) p,
    ];
    final pairs = [
      for (final p in parts)
        if (p.contains('='))
          (p.substring(0, p.indexOf('=')), p.substring(p.indexOf('=') + 1)),
    ];
    final year = pairs.where((p) => p.$1 == 'Year').firstOrNull?.$2;
    final constant = [
      for (final p in pairs)
        if (p.$1 != 'Year') p,
    ];
    i++;
    while (i < lines.length && lines[i].startsWith('$indent  ')) {
      final row = lines[i].substring(indent.length + 2);
      if (row.startsWith('- ') || row.startsWith(' ')) break;
      final values = row.split('|');
      if (values.length != columns.length) break;
      final fields = <(String, String)>[
        for (var c = 0; c < columns.length; c++)
          if (c == 0)
            ('D', year == null ? values[c] : '$year-${values[c]}')
          else if (values[c].isNotEmpty)
            (columns[c], values[c]),
      ];
      out.add(_line(indent, [...fields, ...constant]));
      i++;
    }
  }
  return out.join('\n');
}

int _bytes(List<String> lines) => utf8.encode(lines.join('\n')).length;

/// Whether [a] and [b] hold the same entries with the same fields and
/// values, field order within a line aside.
bool _sameLines(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    final x = _parse(a[i]), y = _parse(b[i]);
    if (x == null || y == null) {
      if (a[i] != b[i]) return false;
      continue;
    }
    if (x.fields.length != y.fields.length ||
        x.fields.first != y.fields.first) {
      return false;
    }
    final mx = {for (final (k, v) in x.fields) k: v};
    for (final (k, v) in y.fields) {
      if (mx[k] != v) return false;
    }
  }
  return true;
}
