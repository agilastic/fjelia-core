// Cleaning of pace and speed samples for activity charts.
//
// Pace is minutes per kilometre, the inverse of speed: standing at a traffic
// light gives a near-zero speed and a pace of 30 or 60 min/km. Plotted as is,
// those moments become tall spikes and the axis stretches until the real
// running pace is a flat line at the bottom. Sports apps treat such moments
// as stops, not as pace.

import 'dart:math' as math;

/// Pace (min/km) slower than this is never running pace in a chart. Walking
/// breaks around 10–14 min/km stay visible; standing does not.
const stopPaceMinutes = 15.0;

/// Below this speed a ride or walk counts as standing still (about 2 km/h).
const stopSpeedMps = 0.55;

/// A pace this many times slower than the run's median is standing or
/// creeping to a halt, not running (5′00″ → 10′00″).
const stopPaceFactor = 2.0;

/// Samples on either side of a stop that are left out too: GPS speed lags,
/// so the slowing into a stop and the start after it read as a crawl.
const stopEdgeSamples = 3;

/// Running pace per sample: null for a stop, so the line breaks there instead
/// of shooting up. A stop is standing (under [stopSpeedMps]), a pace slower
/// than [stopPaceMinutes] or [stopPaceFactor] times the median, and the
/// [stopEdgeSamples] around it (21 Dec 2026: a fartlek's stops still dropped
/// to 12′). Single-sample GPS jumps are smoothed with a short median that
/// never reaches across a stop.
List<double?> chartPace(List<double?> speedsMps, {int window = 9}) {
  final moving = [
    for (final s in speedsMps)
      s == null ||
              !s.isFinite ||
              s < stopSpeedMps ||
              1000 / s / 60 > stopPaceMinutes
          ? null
          : 1000 / s / 60,
  ];
  // Smoothed first: a single GPS dip is a jump to smooth, not a stop; only
  // a slowing that lasts counts against the median.
  final smooth = _rollingMedian(moving, window);
  final running = [...smooth.whereType<double>()]..sort();
  final limit = running.isEmpty
      ? stopPaceMinutes
      : math.min(
          stopPaceMinutes,
          running[running.length ~/ 2] * stopPaceFactor,
        );
  final stopped = [for (final p in smooth) p == null || p > limit];
  return [
    for (var i = 0; i < smooth.length; i++)
      () {
        for (var j = i - stopEdgeSamples; j <= i + stopEdgeSamples; j++) {
          if (j >= 0 && j < smooth.length && stopped[j]) return null;
        }
        return smooth[i];
      }(),
  ];
}

/// Speed (km/h) per sample, standing still left out and jumps smoothed.
List<double?> chartSpeed(List<double?> speedsMps, {int window = 9}) =>
    _rollingMedian([
      for (final s in speedsMps)
        s == null || !s.isFinite || s < stopSpeedMps ? null : s * 3.6,
    ], window);

List<double?> _rollingMedian(List<double?> values, int window) {
  final half = window ~/ 2;
  return [
    for (var i = 0; i < values.length; i++)
      if (values[i] == null)
        null
      else
        () {
          // Only the unbroken stretch around i: a stop ends the window.
          final near = <double>[values[i]!];
          for (var j = i - 1; j >= i - half && j >= 0; j--) {
            if (values[j] == null) break;
            near.add(values[j]!);
          }
          for (var j = i + 1; j <= i + half && j < values.length; j++) {
            if (values[j] == null) break;
            near.add(values[j]!);
          }
          near.sort();
          final m = near.length ~/ 2;
          return near.length.isOdd ? near[m] : (near[m - 1] + near[m]) / 2;
        }(),
  ];
}

/// The axis range that shows the bulk of the values: the [lower] to [upper]
/// quantile (2nd to 98th percentile by default) with some room, so one
/// leftover outlier cannot flatten the rest. Values outside are clipped at
/// the edge of the chart.
(double, double) robustRange(
  Iterable<double> values, {
  double minSpan = 1,
  double padding = .12,
  double lower = .02,
  double upper = .98,
}) {
  final sorted = [
    for (final v in values)
      if (v.isFinite) v,
  ]..sort();
  if (sorted.isEmpty) return (0, minSpan);
  double at(double q) => sorted[((sorted.length - 1) * q).round()];
  var low = at(lower), high = at(upper);
  if (high - low < minSpan) {
    final mid = (high + low) / 2;
    low = mid - minSpan / 2;
    high = mid + minSpan / 2;
  }
  final pad = (high - low) * padding;
  return (low - pad, high + pad);
}

/// The range an activity chart zooms to for heart rate and pace: the 5th to
/// 95th percentile with little room, so the nuances of the steady parts fill
/// the chart and a warm-up, a walk break or a stop is clipped at its edge
/// instead of stretching the axis (21 Dec 2026: a fartlek's heart rate ran
/// from 80 to 170 and its pace from 4′ to 13′, the efforts a thin band).
(double, double) focusRange(Iterable<double> values, {double minSpan = 1}) =>
    robustRange(values, minSpan: minSpan, padding: .06, lower: .05, upper: .95);
