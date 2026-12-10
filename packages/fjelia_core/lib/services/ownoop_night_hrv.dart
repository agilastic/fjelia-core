/// An Ownoop strap's night HRV from the beat-to-beat intervals it records
/// each second, the same way as the Hilo bracelet's pulse variability: a
/// night is the median RMSSD of its stretches of unbroken beats, and
/// stretches are never joined.
library;

import 'hilo/pulse_rate_variability.dart';
import 'ownoop_protocol.dart';

/// A night of sleep the strap saw, its HRV and the day it belongs to (the
/// local date it ended).
typedef OwnoopNight = ({
  DateTime start,
  DateTime end,
  DateTime day,
  NightlyPrv? hrv,
});

/// Asleep seconds further apart than this are separate nights.
const ownoopNightGap = Duration(hours: 3);

/// A night counts once its last asleep second is this long past, or the
/// strap saw [now] awake.
const ownoopNightSettled = Duration(minutes: 30);

/// The nights in [records] (any order), from the strap's sleep state, with
/// the HRV of each; only nights that are over by [now]. Nothing is
/// invented: a night without usable stretches has no HRV.
List<OwnoopNight> ownoopNights(
  Iterable<OwnoopSensorRecord> records, {
  required DateTime now,
}) {
  final sorted = records.toList()
    ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
  if (!sorted.any((r) => (r.sleepState ?? 0) != 0)) return const [];

  // Each night spans its first to last asleep second; the records between,
  // asleep or briefly awake, give its beats.
  final spans = <(DateTime, DateTime)>[];
  DateTime? start, end;
  for (final r in sorted) {
    if ((r.sleepState ?? 0) == 0) continue;
    if (end != null && r.timestamp.difference(end) > ownoopNightGap) {
      spans.add((start!, end));
      start = null;
    }
    start ??= r.timestamp;
    end = r.timestamp;
  }
  spans.add((start!, end!));

  final last = sorted.last.timestamp;
  return [
    for (final (s, e) in spans)
      if (now.difference(e) >= ownoopNightSettled || last.isAfter(e))
        (
          start: s,
          end: e,
          day: DateTime(e.toLocal().year, e.toLocal().month, e.toLocal().day),
          hrv: nightlyPrv([
            for (final run in _runs(sorted, s, e)) _window(run),
          ]),
        ),
  ];
}

/// Stretches of unbroken beats between [from] and [to], each long enough
/// for an RMSSD ([prvMinIntervals]): consecutive
/// seconds, never two without a beat in a row (no heart is that slow, so
/// beats went unrecorded).
List<List<int>> _runs(
  List<OwnoopSensorRecord> sorted,
  DateTime from,
  DateTime to,
) {
  final runs = <List<int>>[];
  var run = <int>[];
  DateTime? previous;
  var empty = 0;
  void close() {
    if (run.length >= prvMinIntervals) runs.add(run);
    run = [];
  }

  for (final r in sorted) {
    if (r.timestamp.isBefore(from) || r.timestamp.isAfter(to)) continue;
    if (previous != null &&
        r.timestamp.difference(previous) > const Duration(seconds: 1)) {
      close();
    }
    previous = r.timestamp;
    if (r.rrMs.isEmpty) {
      if (++empty >= 2) close();
      continue;
    }
    empty = 0;
    run.addAll(r.rrMs);
  }
  close();
  return runs;
}

PulseRateWindow _window(List<int> intervals) {
  final ms = [for (final v in intervals) v.toDouble()];
  final sorted = [...ms]..sort();
  final median = sorted[sorted.length ~/ 2];
  return PulseRateWindow(ms, [
    for (final v in ms) (v - median).abs() <= prvMaxDeviation * median,
  ]);
}
