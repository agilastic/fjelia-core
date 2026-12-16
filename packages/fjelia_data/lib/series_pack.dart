/// An activity's samples and route as stored: packed, about a sixth of the
/// JSON they are read as. A list of objects (one per second) is kept by
/// field (each field's values in a row), then gzip and base64; anything
/// else is gzip and base64 alone. Reading gives JSON with the same values
/// and fields back. Pure computation.
library;

import 'dart:convert';
import 'dart:io' show gzip;

/// Kept by field.
const _byField = 'fj1:';

/// Kept as written.
const _plain = 'fj0:';

/// Whether [stored] is packed (else it is JSON as written before).
bool isPackedSeries(String stored) =>
    stored.startsWith(_byField) || stored.startsWith(_plain);

/// [json] packed for storing; packed or blank text stays as it is.
String packSeries(String json) {
  // Blank text stays blank: opening the database turns it into nothing.
  if (isPackedSeries(json) || json.trim().isEmpty) return json;
  String zip(String s) => base64.encode(gzip.encode(utf8.encode(s)));
  Object? value;
  try {
    value = jsonDecode(json);
  } on FormatException {
    return '$_plain${zip(json)}';
  }
  if (value is! List || value.isEmpty || value.any((e) => e is! Map)) {
    return '$_plain${zip(json)}';
  }
  final keys = <String>[];
  final index = <String, int>{};
  for (final row in value.cast<Map>()) {
    for (final k in row.keys) {
      if (index[k as String] == null) {
        index[k] = keys.length;
        keys.add(k);
      }
    }
  }
  final columns = [
    for (var i = 0; i < keys.length; i++)
      List<Object?>.filled(value.length, null),
  ];
  // A field a row lacks is null in its column; a null a row has is noted,
  // so that reading gives the same rows back.
  final nulls = <List<int>>[];
  for (var r = 0; r < value.length; r++) {
    final row = value[r] as Map;
    for (final MapEntry(:key, value: v) in row.entries) {
      final k = index[key as String]!;
      columns[k][r] = v;
      if (v == null) nulls.add([k, r]);
    }
  }
  return '$_byField${zip(jsonEncode({'n': value.length, 'k': keys, 'c': columns, 'z': nulls}))}';
}

/// The latest unpacked series by their stored text, at most
/// [_cacheBudget] characters of unpacked JSON: every read of an activity
/// row unpacks it again (the database's converter), and the same recent
/// activities are read many times over (16 Dec 2026: 12 of 13 s of the
/// UI's work during a sync went to unpacking).
final _cache = <String, String>{};

/// Developer builds: told how long each unpacking (not from the cache)
/// took, to find the readers that unpack on the UI's isolate.
void Function(Duration took)? onSeriesUnpacked;
var _cached = 0;
const _cacheBudget = 24 * 1000 * 1000;

/// [stored] as the JSON it was packed from; JSON stored before packing as
/// it is.
String unpackSeries(String stored) {
  if (!isPackedSeries(stored)) return stored;
  final hit = _cache.remove(stored);
  if (hit != null) {
    _cache[stored] = hit; // the most recent again
    return hit;
  }
  final watch = onSeriesUnpacked == null ? null : (Stopwatch()..start());
  final json = _unpack(stored);
  if (watch != null) onSeriesUnpacked?.call(watch.elapsed);
  if (json.length <= _cacheBudget ~/ 4) {
    _cache[stored] = json;
    _cached += json.length;
    while (_cached > _cacheBudget) {
      final oldest = _cache.keys.first;
      _cached -= _cache.remove(oldest)!.length;
    }
  }
  return json;
}

String _unpack(String stored) {
  final text = utf8.decode(gzip.decode(base64.decode(stored.substring(4))));
  if (stored.startsWith(_plain)) return text;
  final m = jsonDecode(text) as Map<String, dynamic>;
  final n = m['n'] as int;
  final keys = (m['k'] as List).cast<String>();
  final columns = (m['c'] as List).cast<List>();
  final nulls = {
    for (final p in (m['z'] as List).cast<List>()) (p[0] as int, p[1] as int),
  };
  return jsonEncode([
    for (var r = 0; r < n; r++)
      {
        for (var k = 0; k < keys.length; k++)
          if (columns[k][r] != null || nulls.contains((k, r)))
            keys[k]: columns[k][r],
      },
  ]);
}
