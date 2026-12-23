/// An Btwop strap's nights: HRV from the beat-to-beat intervals it records
/// each second, the same way as the Hilo bracelet's pulse variability (a
/// night is the median RMSSD of its stretches of unbroken beats, never
/// joined), the resting heart rate and the skin temperature.
library;

import 'dart:math' as math;

import 'hilo/pulse_rate_variability.dart';
import 'btwop_protocol.dart';
import 'rsa_respiration.dart';

/// A night of sleep the strap saw, its HRV and the day it belongs to (the
/// local date it ended).
///
/// [restingHr]: the lowest mean heart rate over [btwopRestingWindow].
/// [skinTempC]: the night's median skin temperature (Btwop 5).
/// [skinTempDelta]: that against the median of up to
/// [btwopSkinBaselineNights] nights before, once there are
/// [btwopSkinBaselineMin]; null before.
/// [spo2], [spo2Min]: the strap's own blood oxygen ([btwopNightSpo2]).
typedef BtwopNight = ({
  DateTime start,
  DateTime end,
  DateTime day,
  NightlyPrv? hrv,
  double? restingHr,
  double? skinTempC,
  double? skinTempDelta,
  double? spo2,
  double? spo2Min,
  double? respiration,
});

/// The span the resting heart rate is the lowest mean over.
const btwopRestingWindow = Duration(minutes: 5);

/// The skin temperature's baseline: the median of this many nights before
/// at most, and no baseline with fewer than [btwopSkinBaselineMin].
const btwopSkinBaselineNights = 14;
const btwopSkinBaselineMin = 3;

/// Asleep seconds further apart than this are separate nights.
const btwopNightGap = Duration(hours: 3);

/// A night counts once its last asleep second is this long past, or the
/// strap saw [now] awake.
const btwopNightSettled = Duration(minutes: 30);

/// A night also counts once the strap's data runs this long past the
/// wake-up the sleep staging found: as soon as its sleep is final
/// (`btwopAwakeAfterWake`), so the night's values come with the first sync
/// after waking (23 Dec 2026).
const btwopWakeSettled = Duration(minutes: 10);

/// A night lasts at least this long. The strap's sleep state also holds for a
/// still wrist at a desk or on a sofa, and 20 minutes of that is no night:
/// its heart rate would pass for the night's resting heart rate.
const btwopMinNight = Duration(hours: 3);

/// The nights in [records] (any order), from the strap's sleep state, with
/// the HRV of each; only nights that are over by [now] and last at least
/// [minNight]. Of several on one day the longest is the night. A strap with
/// no sleep state (the 4.0) has no nights of its own: the in-bed [windows]
/// found from its movement stand in. [priorSkins] are the skin temperatures
/// of earlier nights not in [records], oldest first: the baseline when only
/// recent records are read. Nothing is invented: a night without usable
/// stretches has no HRV. [wakes] are the wake-ups the sleep staging found:
/// a night is over once the strap's data runs [btwopWakeSettled] past one
/// inside it, also while the strap's own state still says asleep (a still
/// wrist in bed after waking; 23 Dec 2026: woken at 07:18, the state asleep
/// until the sync at 08:03, the night's values waited for the next sync).
List<BtwopNight> btwopNights(
  Iterable<BtwopSensorRecord> records, {
  required DateTime now,
  Duration minNight = btwopMinNight,
  Iterable<(DateTime, DateTime)> windows = const [],
  Iterable<double> priorSkins = const [],
  Iterable<DateTime> wakes = const [],
}) {
  final sorted = records.toList()
    ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
  if (sorted.isEmpty) return const [];
  final hasState = sorted.any((r) => r.sleepState != null);
  if (!hasState && windows.isEmpty) return const [];
  if (hasState && !sorted.any((r) => (r.sleepState ?? 0) != 0)) {
    return const [];
  }

  // Each night spans its first to last asleep second; the records between,
  // asleep or briefly awake, give its beats.
  final spans = <(DateTime, DateTime)>[];
  if (hasState) {
    DateTime? start, end;
    for (final r in sorted) {
      if ((r.sleepState ?? 0) == 0) continue;
      if (end != null && r.timestamp.difference(end) > btwopNightGap) {
        spans.add((start!, end));
        start = null;
      }
      start ??= r.timestamp;
      end = r.timestamp;
    }
    spans.add((start!, end!));
  } else {
    spans.addAll(windows);
  }

  // Only long spells are nights, and a day has one: the longest.
  final longest = <DateTime, (DateTime, DateTime)>{};
  for (final span in spans) {
    final length = span.$2.difference(span.$1);
    if (length < minNight) continue;
    final local = span.$2.toLocal();
    final day = DateTime(local.year, local.month, local.day);
    final kept = longest[day];
    if (kept == null || length > kept.$2.difference(kept.$1)) {
      longest[day] = span;
    }
  }
  spans
    ..clear()
    ..addAll(longest.values.toList()..sort((a, b) => a.$1.compareTo(b.$1)));

  final last = sorted.last.timestamp;
  final nights = <BtwopNight>[];
  final skins = <double>[...priorSkins];
  for (final (s, e) in spans) {
    final woken = wakes.any(
      (w) =>
          !w.isBefore(s) &&
          !w.isAfter(e) &&
          last.difference(w) >= btwopWakeSettled,
    );
    if (now.difference(e) < btwopNightSettled && !last.isAfter(e) && !woken) {
      continue;
    }
    final inside = [
      for (final r in sorted)
        if (!r.timestamp.isBefore(s) && !r.timestamp.isAfter(e)) r,
    ];
    final skin = _median([
      for (final r in inside)
        // Btwop 5 only (it has a sleep state): hundredths of a degree; a
        // strap off the wrist reads the room.
        if (r.sleepState != null)
          if (r.skinTemperatureRaw case final t?)
            if (t >= 2500 && t <= 4200) t / 100,
    ]);
    final spo2 = btwopNightSpo2(inside);
    final before = skins.length > btwopSkinBaselineNights
        ? skins.sublist(skins.length - btwopSkinBaselineNights)
        : skins;
    nights.add((
      start: s,
      end: e,
      day: DateTime(e.toLocal().year, e.toLocal().month, e.toLocal().day),
      hrv: nightlyPrv([for (final run in _runs(sorted, s, e)) _window(run)]),
      restingHr: _lowestMean(inside),
      skinTempC: skin,
      skinTempDelta: skin == null || before.length < btwopSkinBaselineMin
          ? null
          : skin - _median(before)!,
      spo2: spo2?.mean,
      spo2Min: spo2?.min,
      respiration: rsaNightBreathsPerMinute(_breathWindows(inside)),
    ));
    if (skin != null) skins.add(skin);
  }
  return nights;
}

/// Seconds between two readings that make them two spot measurements.
const btwopSpo2BurstGap = Duration(minutes: 2);

/// A night needs this many spot measurements for a blood oxygen.
const btwopSpo2MinBursts = 3;

/// The strap's own blood oxygen over [records] (an Btwop 5's, measured in
/// sleep in bursts of seconds a spot measurement): each burst's median of
/// its readings of 80–100 % (other values are a status), then [mean] the
/// geometric mean of the bursts and [min] the lowest. Null with fewer than
/// [btwopSpo2MinBursts] bursts.
({double mean, double min, int bursts})? btwopNightSpo2(
  Iterable<BtwopSensorRecord> records,
) {
  final readings = [
    for (final r in records)
      if (r.spo2Raw case final v? when v >= 80 && v <= 100) (r.timestamp, v),
  ]..sort((a, b) => a.$1.compareTo(b.$1));
  final medians = <double>[];
  var burst = <double>[];
  DateTime? last;
  for (final (t, v) in readings) {
    if (last != null && t.difference(last) > btwopSpo2BurstGap) {
      medians.add(_median(burst)!);
      burst = [];
    }
    burst.add(v.toDouble());
    last = t;
  }
  if (burst.isNotEmpty) medians.add(_median(burst)!);
  if (medians.length < btwopSpo2MinBursts) return null;
  final logMean =
      medians.map(math.log).reduce((a, b) => a + b) / medians.length;
  return (
    mean: math.exp(logMean),
    min: medians.reduce(math.min),
    bursts: medians.length,
  );
}

/// The lowest mean heart rate over [btwopRestingWindow] of consecutive
/// readings; null when the night has none that long.
double? _lowestMean(List<BtwopSensorRecord> records) {
  final window = btwopRestingWindow.inSeconds;
  double? lowest;
  var sum = 0.0;
  final run = <(DateTime, int)>[];
  for (final r in records) {
    final hr = r.heartRate;
    if (hr == null ||
        (run.isNotEmpty &&
            r.timestamp.difference(run.last.$1) > const Duration(seconds: 2))) {
      run.clear();
      sum = 0;
      if (hr == null) continue;
    }
    run.add((r.timestamp, hr));
    sum += hr;
    if (run.length > window) sum -= run.removeAt(0).$2;
    if (run.length == window) lowest = math.min(lowest ?? 999, sum / window);
  }
  return lowest;
}

double? _median(List<double> values) {
  if (values.isEmpty) return null;
  final s = [...values]..sort();
  final m = s.length ~/ 2;
  return s.length.isOdd ? s[m] : (s[m - 1] + s[m]) / 2;
}

/// Stretches of unbroken beats between [from] and [to], each long enough
/// for an RMSSD ([prvMinIntervals]): consecutive
/// seconds, never two without a beat in a row (no heart is that slow, so
/// beats went unrecorded).
List<List<int>> _runs(
  List<BtwopSensorRecord> sorted,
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

/// The asleep stretches of [inside] cut into windows of [rsaWindow] for the
/// breathing rate: the beat intervals of consecutive seconds; a gap of more
/// than five seconds, or a second awake, starts a new window.
List<List<int>> _breathWindows(List<BtwopSensorRecord> inside) {
  final windows = <List<int>>[];
  var current = <int>[];
  DateTime? start, previous;
  for (final r in inside) {
    final asleep = (r.sleepState ?? 0) != 0;
    if (!asleep ||
        (previous != null &&
            r.timestamp.difference(previous) > const Duration(seconds: 5))) {
      current = [];
      start = null;
      previous = asleep ? r.timestamp : null;
      if (!asleep) continue;
    }
    start ??= r.timestamp;
    current.addAll(r.rrMs);
    previous = r.timestamp;
    if (r.timestamp.difference(start) >= rsaWindow) {
      windows.add(current);
      current = [];
      start = null;
    }
  }
  return windows;
}
