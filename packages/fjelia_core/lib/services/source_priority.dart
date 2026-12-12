/// Which sources win when several deliver the same kind of data.
library;

/// Which kind of data a priority list applies to.
enum SourceGroup { sleep, activity, body }

const defaultSourcePriorities = <String, List<String>>{
  'sleep': [
    'whoop',
    'health_connect',
    'aktiia',
    'hilo_ble',
    'garmin_api',
    'coros',
    'polar',
    'suunto',
    'fjelia_ecg',
  ],
  'activity': [
    'whoop',
    'garmin_api',
    'coros',
    'polar',
    'suunto',
    'mywhoosh',
    'health_connect',
  ],
  'body': [
    'whoop',
    'health_connect',
    'garmin_api',
    'renpho',
    'coros',
    'polar',
    'suunto',
  ],
};

/// Whether data from [incoming] may replace data stored from [existing].
/// Earlier in [priority] wins; unknown incoming sources never overwrite.
bool shouldOverwrite(String? existing, String incoming, List<String> priority) {
  if (existing == null || existing.isEmpty) return true;
  if (existing == incoming) return true;
  final existingIdx = priority.indexOf(existing);
  final incomingIdx = priority.indexOf(incoming);
  if (incomingIdx == -1) return false;
  if (existingIdx == -1) return true;
  return incomingIdx < existingIdx;
}

/// [order] after moving the [from]th of the [shown] sources to place [to]
/// among them (both indexes in [shown]). Sources not shown keep their place
/// relative to each other; the moved one lands just before the shown source
/// it now precedes, or just after the last shown one.
List<String> moveAmongShown(
  List<String> order,
  List<String> shown,
  int from,
  int to,
) {
  if (from == to) return [...order];
  final item = shown[from];
  final rest = [...shown]..removeAt(from);
  final result = [...order]..remove(item);
  if (to < rest.length) {
    result.insert(result.indexOf(rest[to]), item);
  } else if (rest.isEmpty) {
    result.insert(0, item);
  } else {
    result.insert(result.indexOf(rest.last) + 1, item);
  }
  return result;
}
