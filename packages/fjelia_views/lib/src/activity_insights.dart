// What one activity's samples show besides its graphs: the effort minute
// by minute, how the heart rate was spread, and power against heart rate.
// The same on the phone and the computer. Pure computation.
import 'package:fjelia_core/models/garmin_data.dart';
import 'package:fjelia_core/services/activity_kind.dart';
import 'package:fjelia_core/services/activity_metrics.dart'
    show AerobicEfficiency;
import 'package:fjelia_core/services/sample_series.dart' show SampleSeries;

import 'activities.dart' show ActivitySeries, pacedOver;

/// A gap between samples counts at most this long: a pause is no effort.
const _maxGap = SampleSeries.maxHold;

/// One value's row of [effortByMinute]: the mean of each minute (null where
/// it has none) and the row's low and high end, by which each minute is
/// placed from 0 to 1.
class EffortRow {
  const EffortRow(this.series, this.minutes, this.low, this.high);
  final ActivitySeries series;
  final List<double?> minutes;
  final double low, high;

  /// Minute [i] from 0 (the row's low end) to 1 (its high end); for pace
  /// 1 is fast. Null where the minute has no value.
  double? level(int i) {
    final v = minutes[i];
    if (v == null) return null;
    final t = high <= low ? .5 : (v - low) / (high - low);
    return series == ActivitySeries.pace ? 1 - t : t;
  }
}

/// [a]'s effort minute by minute: a row each for heart rate, pace (or
/// speed), cadence and power, and the temperature it was done in, where the
/// samples have them; the mean of each minute from the start.
List<EffortRow> effortByMinute(GarminActivity a, ActivityKind kind) {
  final timed = [
    for (final s in a.samples)
      if (s.timestamp != null) s,
  ];
  if (timed.length < 2) return const [];
  final origin = timed.first.timestamp!;
  final count = timed.last.timestamp!.difference(origin).inMinutes + 1;
  final paced = pacedOver(kind);
  final speedRow = paced != null
      ? ActivitySeries.pace
      : kind == ActivityKind.cycling
      ? ActivitySeries.speed
      : null;
  final sums = <ActivitySeries, List<(double, int)>>{};
  void add(ActivitySeries key, int minute, double? v) {
    if (v == null || !v.isFinite) return;
    if (v <= 0 && key != ActivitySeries.temperature) return;
    final row = sums[key] ??= List.filled(count, (0.0, 0));
    final (sum, n) = row[minute];
    row[minute] = (sum + v, n + 1);
  }

  for (final s in timed) {
    final m = s.timestamp!.difference(origin).inMinutes;
    add(ActivitySeries.heartRate, m, s.heartRate);
    // Speed is averaged, then turned into pace: a mean of paces would
    // weigh the slow seconds too much.
    if (speedRow != null && (s.speed ?? 0) > .3) add(speedRow, m, s.speed);
    add(ActivitySeries.cadence, m, s.cadence);
    add(ActivitySeries.power, m, s.power);
    add(ActivitySeries.temperature, m, s.temperature);
  }
  final out = <EffortRow>[];
  for (final key in [
    ActivitySeries.heartRate,
    ?speedRow,
    ActivitySeries.cadence,
    ActivitySeries.power,
    ActivitySeries.temperature,
  ]) {
    final row = sums[key];
    if (row == null) continue;
    final minutes = [
      for (final (sum, n) in row)
        if (n == 0)
          null
        else if (key == ActivitySeries.pace)
          paced! / (sum / n)
        else
          sum / n,
    ];
    final known = [for (final v in minutes) ?v];
    if (known.length < 2) continue;
    known.sort();
    out.add(EffortRow(key, minutes, known.first, known.last));
  }
  return out;
}

/// One bar of [heartRateSpread]: the beats from [from] to below [from] +
/// width, the time spent there and its zone (0 for zone 1, -1 below it).
typedef HeartRateBin = ({int from, Duration time, int zone});

/// How [a]'s heart rate was spread: the time in each [width]-beat band,
/// each band in the zone its lowest beat is in ([zoneFloors]: the floors of
/// zones 1 to 5; without them every band is zone -1). Each sample counts
/// until the next, a pause at most [SampleSeries.maxHold] seconds.
List<HeartRateBin> heartRateSpread(
  GarminActivity a, {
  List<int>? zoneFloors,
  int width = 5,
}) {
  final timed = [
    for (final s in a.samples)
      if (s.timestamp != null && (s.heartRate ?? 0) > 30) s,
  ];
  if (timed.length < 2) return const [];
  final ms = <int, int>{};
  for (var i = 0; i < timed.length - 1; i++) {
    final gap = timed[i + 1].timestamp!
        .difference(timed[i].timestamp!)
        .inMilliseconds
        .clamp(0, _maxGap * 1000);
    final bin = timed[i].heartRate!.floor() ~/ width * width;
    ms[bin] = (ms[bin] ?? 0) + gap;
  }
  int zoneOf(int bpm) {
    final floors = zoneFloors;
    if (floors == null) return -1;
    var z = -1;
    for (var i = 0; i < floors.length; i++) {
      if (bpm >= floors[i]) z = i;
    }
    return z;
  }

  final bins = ms.keys.toList()..sort();
  return [
    for (var b = bins.first; b <= bins.last; b += width)
      (from: b, time: Duration(milliseconds: ms[b] ?? 0), zone: zoneOf(b)),
  ];
}

/// Power against heart rate: a point per sample with both (at most
/// [maxPoints], evenly spread), marked by the half of the activity it is
/// in, and the aerobic efficiency of the whole ([efficiency], from
/// fjelia_core's aerobicEfficiency).
class PowerHeartRate {
  const PowerHeartRate(this.points, this.efficiency);
  final List<({double heartRate, double power, bool secondHalf})> points;
  final AerobicEfficiency? efficiency;

  bool get isEmpty => points.isEmpty;
}

/// [a]'s power against its heart rate; empty without both.
PowerHeartRate powerAgainstHeartRate(
  GarminActivity a, {
  AerobicEfficiency? efficiency,
  int maxPoints = 1500,
}) {
  final both = [
    for (final s in a.samples)
      if ((s.heartRate ?? 0) > 30 && (s.power ?? 0) > 0) s,
  ];
  if (both.length < 2) return PowerHeartRate(const [], efficiency);
  final step = (both.length / maxPoints).ceil();
  final half = both.length ~/ 2;
  return PowerHeartRate([
    for (var i = 0; i < both.length; i += step)
      (
        heartRate: both[i].heartRate!,
        power: both[i].power!,
        secondHalf: i >= half,
      ),
  ], efficiency);
}
