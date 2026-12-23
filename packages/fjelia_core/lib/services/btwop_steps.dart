/// An Btwop 5 strap's steps per day, from the step counter in its
/// per-second records. Pure computation.
library;

import 'btwop_protocol.dart';
import 'wear_timeline.dart';

/// The most steps a second can add: no one walks faster. A larger jump is a
/// misread counter, not steps.
const btwopMaxStepsPerSecond = 5;

/// The steps of each local day in [records] (any order): what the counter
/// added between consecutive records, on the day of the later one. A counter
/// that went back started again (the strap restarted): what it reads then
/// is the steps since. Seconds the strap did not record count nothing.
Map<DateTime, int> btwopDailySteps(Iterable<BtwopSensorRecord> records) {
  final days = <DateTime, int>{};
  for (final (at, added) in _stepsAdded(records)) {
    final day = DateTime(at.year, at.month, at.day);
    days[day] = (days[day] ?? 0) + added;
  }
  return days;
}

/// The steps of each local day in [records], per slot of the day
/// ([wearSlot]): where in the day they were taken, for a day stitched from
/// the devices worn in turn ([stitchDaySteps]). Slots without steps are left
/// out.
Map<DateTime, Map<int, int>> btwopSlotSteps(
  Iterable<BtwopSensorRecord> records,
) {
  final days = <DateTime, Map<int, int>>{};
  for (final (at, added) in _stepsAdded(records)) {
    if (added <= 0) continue;
    final day = DateTime(at.year, at.month, at.day);
    final slots = days[day] ??= {};
    final slot = wearSlotOf(at, day);
    slots[slot] = (slots[slot] ?? 0) + added;
  }
  return days;
}

/// What the counter added between consecutive records, at the local time of
/// the later one.
Iterable<(DateTime, int)> _stepsAdded(
  Iterable<BtwopSensorRecord> records,
) sync* {
  final sorted = [
    for (final r in records)
      if (r.stepCounter != null) r,
  ]..sort((a, b) => a.timestamp.compareTo(b.timestamp));
  for (var i = 1; i < sorted.length; i++) {
    final before = sorted[i - 1], now = sorted[i];
    final seconds = now.timestamp.difference(before.timestamp).inSeconds;
    if (seconds <= 0) continue;
    var added = now.stepCounter! - before.stepCounter!;
    // Wrapped at 65536 within a short gap, or started again.
    if (added < 0) {
      added = added + 65536 <= btwopMaxStepsPerSecond * seconds
          ? added + 65536
          : now.stepCounter!;
    }
    if (added > btwopMaxStepsPerSecond * seconds) continue;
    yield (now.timestamp.toLocal(), added);
  }
}
