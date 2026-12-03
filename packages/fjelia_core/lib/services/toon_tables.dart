/// Explains [tabulateToon]'s tables to the model; sent only with tables.
const toonTablesRule =
    'A [Rows:field|field|...] line names the fields of the lines indented '
    'below it, whose values follow in that order, separated by |. ';

final _dated = RegExp(r'^(\s*)- \[D:(.*)\]$');
final _field = RegExp(r',(?=[A-Za-z][A-Za-z0-9]*:)');

/// The context with each run of at least [minRows] consecutive dated lines
/// (`- [D:...]`) that share their fields written as a table: the field names
/// once, then one line of values per entry. Nothing is left out or changed;
/// a line whose value holds a `|` stays as it is.
String tabulateToon(String toon, {int minRows = 3}) {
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
      if (next == null ||
          next.indent != first.indent ||
          !_same(next.keys, first.keys)) {
        break;
      }
      j++;
    }
    if (j - i < minRows) {
      out.addAll(lines.sublist(i, j));
    } else {
      out.add('${first.indent}- [Rows:${first.keys.join('|')}]');
      for (var k = i; k < j; k++) {
        out.add('${first.indent}  ${_parse(lines[k])!.values.join('|')}');
      }
    }
    i = j;
  }
  return out.join('\n');
}

({String indent, List<String> keys, List<String> values})? _parse(String line) {
  final m = _dated.firstMatch(line);
  if (m == null) return null;
  final keys = ['D'], values = <String>[];
  final parts = m.group(2)!.split(_field);
  values.add(parts.first);
  for (final p in parts.skip(1)) {
    final at = p.indexOf(':');
    keys.add(p.substring(0, at));
    values.add(p.substring(at + 1));
  }
  if (values.any((v) => v.contains('|'))) return null;
  return (indent: m.group(1)!, keys: keys, values: values);
}

bool _same(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
