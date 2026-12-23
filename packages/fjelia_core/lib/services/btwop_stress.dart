/// An Btwop strap's stress of a day, 0–100: how far the heart in calm
/// waking stretches is from the person's own night, by its rate and, where
/// the strap's optical windows show it, by its variability. Not the same
/// scale as Garmin's (Firstbeat); compared only with the strap's own days.
///
/// Calibration (a person's two days, 10–11 Dec 2026): calm waking heart
/// rate was 33–35 % above the night's resting rate while Garmin's day
/// stress was 28–29, so a rate 120 % above it counts 100. The variability
/// half of the night's counts 50 (a quarter, 100): set, not calibrated yet.
/// Pure computation.
library;

import 'dart:math' as math;

import 'btwop_protocol.dart';

/// A calm block: this long, awake, no walking or running, little movement.
const btwopCalmBlock = Duration(minutes: 3);

/// The most movement (g, [BtwopSensorRecord.motion]) a calm second has.
const btwopCalmMotion = .1;

/// The share of a block's seconds that must be calm, with a heart rate.
const btwopCalmShare = .8;

/// A day needs this many calm blocks for a stress.
const btwopStressMinBlocks = 5;

/// Heart rate this far above the night's resting rate (a share of it)
/// counts 100.
const btwopStressRateSpan = 1.2;

/// Variability this many times lower than the night's counts 100.
const btwopStressPrvSpan = 4.0;

/// The calm blocks in [records] (an Btwop 5's seconds, any order): each
/// [btwopCalmBlock] of the clock in which at least [btwopCalmShare] of the
/// seconds are awake, without walking or running, moving less than
/// [btwopCalmMotion] and with a heart rate; their mean heart rate. Awake is
/// outside the staged [sleeps] when they are given: the strap's own state
/// (what 1–3 mean is not established) stayed at 3 for an hour and a half
/// after a staged wake-up at 07:18, and the day's stress waited (23 Dec
/// 2026). Without them, its state 0.
List<({DateTime start, double heartRate})> btwopCalmBlocks(
  Iterable<BtwopSensorRecord> records, {
  Iterable<(DateTime, DateTime)>? sleeps,
}) {
  final size = btwopCalmBlock.inSeconds;
  final blocks = <int, List<int>>{};
  final asleep = sleeps?.toList();
  bool awake(BtwopSensorRecord r) => asleep == null
      ? r.sleepState == 0
      // A strap with a sleep state, outside the staged nights.
      : r.sleepState != null &&
            !asleep.any(
              (s) => !r.timestamp.isBefore(s.$1) && r.timestamp.isBefore(s.$2),
            );
  for (final r in records) {
    final hr = r.heartRate, motion = r.motion;
    if (hr == null || motion == null || !awake(r)) continue;
    if (r.activityClass == 1 || r.activityClass == 2) continue;
    if (motion >= btwopCalmMotion) continue;
    final second = r.timestamp.millisecondsSinceEpoch ~/ 1000;
    (blocks[second ~/ size] ??= []).add(hr);
  }
  return [
    for (final e in blocks.entries.toList()..sort((a, b) => a.key - b.key))
      if (e.value.length >= size * btwopCalmShare)
        (
          start: DateTime.fromMillisecondsSinceEpoch(
            e.key * size * 1000,
            isUtc: true,
          ),
          heartRate: e.value.reduce((a, b) => a + b) / e.value.length,
        ),
  ];
}

/// The strap's own night baseline from its earlier nights (oldest first,
/// the last 14 count): the median resting heart rate and night RMSSD; each
/// null with fewer than 3 nights that have it.
({double? restingHr, double? rmssd}) btwopStressBaseline(
  List<({double? restingHr, double? rmssd})> nights,
) {
  final recent = nights.length > 14
      ? nights.sublist(nights.length - 14)
      : nights;
  double? median(List<double> v) {
    if (v.length < 3) return null;
    final s = [...v]..sort();
    final m = s.length ~/ 2;
    return s.length.isOdd ? s[m] : (s[m - 1] + s[m]) / 2;
  }

  return (
    restingHr: median([for (final n in recent) ?n.restingHr]),
    rmssd: median([for (final n in recent) ?n.rmssd]),
  );
}

/// The day's stress from its [calm] blocks and the strap's optical
/// [windows] with a variability: each block counts its heart rate's rise
/// over [restingHr] and, when windows fall into it and [nightRmssd] is
/// known, half its rate and half its variability's fall from the night;
/// the day is the mean of its blocks. Null with fewer than
/// [btwopStressMinBlocks] blocks.
({double stress, int blocks, int withPrv})? btwopDayStress({
  required List<({DateTime start, double heartRate})> calm,
  required List<({DateTime start, double rmssd})> windows,
  required double restingHr,
  double? nightRmssd,
}) {
  if (calm.length < btwopStressMinBlocks || restingHr <= 0) return null;
  double clamp01(double v) => v.clamp(0.0, 1.0);
  var sum = 0.0, withPrv = 0;
  for (final b in calm) {
    final rate = clamp01(
      (b.heartRate - restingHr) / (btwopStressRateSpan * restingHr),
    );
    final end = b.start.add(btwopCalmBlock);
    final inside = [
      for (final w in windows)
        if (!w.start.isBefore(b.start) && w.start.isBefore(end) && w.rmssd > 0)
          w.rmssd,
    ]..sort();
    if (inside.isEmpty || nightRmssd == null || nightRmssd <= 0) {
      sum += rate;
      continue;
    }
    final rmssd = inside[inside.length ~/ 2];
    final prv = clamp01(
      -math.log(rmssd / nightRmssd) / math.log(btwopStressPrvSpan),
    );
    sum += (rate + prv) / 2;
    withPrv++;
  }
  return (
    stress: 100 * sum / calm.length,
    blocks: calm.length,
    withPrv: withPrv,
  );
}
