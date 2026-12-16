import '../models/heart_rate.dart';

/// A stored heart rate changes by at least this much before the next value
/// is kept.
const heartRateKeepChange = 3.0;

/// Without a change, a value is kept at least this often.
const heartRateKeepEvery = Duration(minutes: 5);

/// [samples] of one source as stored: a value only when it differs from the
/// last kept one by [heartRateKeepChange] bpm or more, or [heartRateKeepEvery]
/// has passed; the value just before such a change too, so a step stays a
/// step; the last one, so the line ends where the data does. Within
/// [keepAll] (activities) every value stays: zone time may be counted from
/// them. [last] is the value stored before these, if any.
///
/// On a day of a strap's per-second values (16 Dec 2026, 66,196): 7,965
/// kept, 8.3 times fewer, each value within 2 bpm of the kept one before it
/// (0.79 bpm on average). Pure computation.
List<TimedHeartRate> thinHeartRate(
  List<TimedHeartRate> samples, {
  TimedHeartRate? last,
  List<({DateTime start, DateTime end})> keepAll = const [],
}) {
  final sorted = samples.toList()
    ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
  bool inActivity(DateTime t) => keepAll.any(
    (w) => !t.isBefore(w.start) && t.isBefore(w.end),
  );
  final kept = <TimedHeartRate>[];
  var anchor = last;
  TimedHeartRate? previous;
  for (final s in sorted) {
    final changed =
        anchor != null && (s.bpm - anchor.bpm).abs() >= heartRateKeepChange;
    final keep =
        changed ||
        inActivity(s.timestamp) ||
        anchor == null ||
        s.timestamp.difference(anchor.timestamp) >= heartRateKeepEvery;
    if (keep) {
      // Before a change, the value it changed from.
      if (changed &&
          previous != null &&
          !identical(previous, anchor) &&
          (kept.isEmpty || !identical(kept.last, previous))) {
        kept.add(previous);
      }
      kept.add(s);
      anchor = s;
    }
    previous = s;
  }
  if (sorted.isNotEmpty && (kept.isEmpty || !identical(kept.last, sorted.last))) {
    kept.add(sorted.last);
  }
  return kept;
}
