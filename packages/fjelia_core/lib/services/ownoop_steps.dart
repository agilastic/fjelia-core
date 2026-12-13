/// An Ownoop 5 strap's steps per day, from the step counter in its
/// per-second records. Pure computation.
library;

import 'ownoop_protocol.dart';

/// The most steps a second can add: no one walks faster. A larger jump is a
/// misread counter, not steps.
const ownoopMaxStepsPerSecond = 5;

/// The steps of each local day in [records] (any order): what the counter
/// added between consecutive records, on the day of the later one. A counter
/// that went back started again (the strap restarted): what it reads then
/// is the steps since. Seconds the strap did not record count nothing.
Map<DateTime, int> ownoopDailySteps(Iterable<OwnoopSensorRecord> records) {
  final sorted = [
    for (final r in records)
      if (r.stepCounter != null) r,
  ]..sort((a, b) => a.timestamp.compareTo(b.timestamp));
  final days = <DateTime, int>{};
  for (var i = 1; i < sorted.length; i++) {
    final before = sorted[i - 1], now = sorted[i];
    final seconds = now.timestamp.difference(before.timestamp).inSeconds;
    if (seconds <= 0) continue;
    var added = now.stepCounter! - before.stepCounter!;
    // Wrapped at 65536 within a short gap, or started again.
    if (added < 0) {
      added = added + 65536 <= ownoopMaxStepsPerSecond * seconds
          ? added + 65536
          : now.stepCounter!;
    }
    if (added > ownoopMaxStepsPerSecond * seconds) continue;
    final local = now.timestamp.toLocal();
    final day = DateTime(local.year, local.month, local.day);
    days[day] = (days[day] ?? 0) + added;
  }
  return days;
}
