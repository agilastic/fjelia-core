import 'dart:math' as math;

import 'pulse_shape.dart';

/// Pulse rate variability (PRV) from 30 s optical recordings at the wrist,
/// for research: the beat-to-beat variation of the pulse, which under stable
/// rest approximates the heart rate variability of an ECG. Deterministic,
/// without calibration; kept apart from the blood-pressure model.
///
/// Each recording gives RMSSD over its genuinely adjacent valid intervals;
/// a night is the median of its usable recordings. Windows are never joined.

/// Where in a beat its time is taken. Against a Polar H10 ECG over one
/// night (300 intervals), the onset gave pulse intervals within 6.6 ms of the
/// RR intervals on average (bias −1.9 ms, SD 12.9 ms), the steepest point
/// within 9.1 ms (SD 17.1 ms): the onset is the default.
enum PulseTiming {
  /// The steepest point of the upstroke.
  maxSlope,

  /// The onset: where the tangent at the steepest point meets the level of
  /// the beat's foot (intersecting tangents).
  onset,
}

/// Fewer valid intervals than this make no RMSSD.
const prvMinIntervals = 18;

/// The share of valid intervals a usable recording needs.
const prvMinValidShare = .95;

/// An interval counts as valid within this share of the median interval.
const prvMaxDeviation = .2;

/// One recording's pulse intervals and their variability.
class PulseRateWindow {
  const PulseRateWindow(this.intervalsMs, this.valid);

  /// The intervals between consecutive beats, in milliseconds.
  final List<double> intervalsMs;

  /// Whether each interval lies within [prvMaxDeviation] of the median.
  final List<bool> valid;

  int get validCount => valid.where((v) => v).length;
  double get validShare => valid.isEmpty ? 0 : validCount / valid.length;

  /// Beats per minute, from the median interval.
  double get heartRate => 60000 / _median(intervalsMs);

  /// Enough valid intervals, few rejected ones.
  bool get usable =>
      validCount >= prvMinIntervals && validShare >= prvMinValidShare;

  /// The root mean square of successive differences between adjacent valid
  /// intervals, in ms; null when [usable] is not, or fewer than two pairs.
  double? get rmssd {
    if (!usable) return null;
    var sum = 0.0, n = 0;
    for (var i = 0; i + 1 < intervalsMs.length; i++) {
      if (!valid[i] || !valid[i + 1]) continue;
      final d = intervalsMs[i + 1] - intervalsMs[i];
      sum += d * d;
      n++;
    }
    return n < 2 ? null : math.sqrt(sum / n);
  }
}

/// The beat times of [samples] taken at [rateHz], in seconds from the
/// start, timed by [timing] between samples (a parabola through the steepest
/// point); empty without beats. By default the onset ([PulseTiming]).
List<double> pulseTimes(
  List<int> samples,
  int rateHz, {
  PulseTiming timing = PulseTiming.onset,
}) {
  final beats = pulseBeatsOf(samples, rateHz);
  if (beats == null) return const [];
  final s = beats.smooth;
  double slope(int i) => (s[i + 1] - s[i - 1]) / 2;
  final times = <double>[];
  for (var f = 0; f + 1 < beats.feet.length; f++) {
    final a = math.max(1, beats.feet[f]);
    final b = math.min(s.length - 2, beats.feet[f + 1]);
    if (b - a < 3) continue;
    var p = a;
    for (var i = a + 1; i < b; i++) {
      if (slope(i) > slope(p)) p = i;
    }
    if (p <= a || p >= b - 1 || slope(p) <= 0) continue;
    final y0 = slope(p - 1), y1 = slope(p), y2 = slope(p + 1);
    final den = y0 - 2 * y1 + y2;
    final at = p + (den == 0 ? 0 : .5 * (y0 - y2) / den);
    final t = switch (timing) {
      PulseTiming.maxSlope => at,
      PulseTiming.onset => at - (s[p] - s[a]) / y1,
    };
    times.add(t / rateHz);
  }
  return times;
}

/// The pulse intervals of one recording; null with fewer than two beats.
PulseRateWindow? pulseRateOf(
  List<int> samples,
  int rateHz, {
  PulseTiming timing = PulseTiming.onset,
}) {
  final t = pulseTimes(samples, rateHz, timing: timing);
  if (t.length < 3) return null;
  final intervals = [
    for (var i = 0; i + 1 < t.length; i++) (t[i + 1] - t[i]) * 1000,
  ];
  final m = _median(intervals);
  return PulseRateWindow(intervals, [
    for (final v in intervals) (v - m).abs() <= prvMaxDeviation * m,
  ]);
}

/// A night's pulse rate variability, from its usable recordings.
class NightlyPrv {
  const NightlyPrv({
    required this.rmssd,
    required this.p25,
    required this.p75,
    required this.heartRate,
    required this.validWindows,
    required this.expectedWindows,
  });

  /// The median RMSSD of the usable recordings, in ms; [p25] and [p75] its
  /// quartiles.
  final double rmssd, p25, p75;
  final double heartRate;
  final int validWindows, expectedWindows;

  double get lnRmssd => math.log(rmssd);
  double get coverage => validWindows / expectedWindows;
}

/// The night of [windows] (one per recording made while asleep); null when
/// none is usable. Nothing is invented for a night without data.
NightlyPrv? nightlyPrv(List<PulseRateWindow?> windows) {
  final usable = [
    for (final w in windows)
      if (w?.rmssd case final r? when r > 0) (r, w!.heartRate),
  ];
  if (usable.isEmpty || windows.isEmpty) return null;
  final r = [for (final u in usable) u.$1]..sort();
  return NightlyPrv(
    rmssd: _median(r),
    p25: _quantile(r, .25),
    p75: _quantile(r, .75),
    heartRate: _median([for (final u in usable) u.$2]),
    validWindows: usable.length,
    expectedWindows: windows.length,
  );
}

double _median(List<double> values) => _quantile(values, .5);

/// The [q] quantile, linear between the closest ranks.
double _quantile(List<double> values, double q) {
  final s = [...values]..sort();
  final at = q * (s.length - 1);
  final i = at.floor();
  if (i + 1 >= s.length) return s.last;
  return s[i] + (s[i + 1] - s[i]) * (at - i);
}
