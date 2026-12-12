/// Holes in a strap's per-second record: stretches in which it delivered
/// nothing, e.g. because it was off the wrist or did not record.
library;

import 'ownoop_protocol.dart' show OwnoopSensorRecord;

/// A stretch with no records, from the last record before it to the first
/// after it.
typedef OwnoopGap = ({DateTime from, DateTime to});

/// Gaps longer than [longerThan] between consecutive [records] (any order).
List<OwnoopGap> ownoopGaps(
  Iterable<OwnoopSensorRecord> records, {
  Duration longerThan = const Duration(minutes: 30),
}) {
  final times = [for (final r in records) r.timestamp]..sort();
  final gaps = <OwnoopGap>[];
  for (var i = 1; i < times.length; i++) {
    if (times[i].difference(times[i - 1]) > longerThan) {
      gaps.add((from: times[i - 1], to: times[i]));
    }
  }
  return gaps;
}
