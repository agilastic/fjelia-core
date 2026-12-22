/// Holes in a strap's per-second record: stretches in which it delivered
/// nothing, e.g. because it was off the wrist or did not record.
library;

import 'btwop_protocol.dart' show BtwopSensorRecord;

/// A stretch with no records, from the last record before it to the first
/// after it.
typedef BtwopGap = ({DateTime from, DateTime to});

/// Gaps longer than [longerThan] between consecutive [records] (any order).
List<BtwopGap> btwopGaps(
  Iterable<BtwopSensorRecord> records, {
  Duration longerThan = const Duration(minutes: 30),
}) {
  final times = [for (final r in records) r.timestamp]..sort();
  final gaps = <BtwopGap>[];
  for (var i = 1; i < times.length; i++) {
    if (times[i].difference(times[i - 1]) > longerThan) {
      gaps.add((from: times[i - 1], to: times[i]));
    }
  }
  return gaps;
}
