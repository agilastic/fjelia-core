/// Breathing rate from beat-to-beat intervals: the heart speeds up as one
/// breathes in and slows as one breathes out (respiratory sinus
/// arrhythmia), so the intervals swing with the breath. Their strongest
/// rhythm between 9 and 30 a minute is the breathing rate. Below 9 the slow
/// rhythm of blood pressure (Mayer waves, about 6 a minute) swings the heart
/// too and often wins: searched from 6, a night of 13–15 breaths read 7
/// (23 Dec 2026; from 9 it read 14.9, Garmin's nights before 13.2–15.0).
///
/// For a night: calm windows of [rsaWindow], each cleaned of beats that do
/// not fit, the intervals resampled evenly at [rsaSampleHz], and the band's
/// strongest frequency taken where it stands out ([rsaMinProminence]); the
/// night is the median of its windows. Nothing is invented: a window without
/// a clear rhythm gives nothing, a night with fewer than [rsaMinWindows]
/// windows has no breathing rate. Pure computation.
library;

import 'dart:math' as math;

/// The length of one window.
const rsaWindow = Duration(minutes: 5);

/// The evenly spaced rate the intervals are resampled at.
const rsaSampleHz = 4.0;

/// The breathing rates searched, a minute (0.15–0.5 Hz).
const rsaMinBreaths = 9.0, rsaMaxBreaths = 30.0;

/// How many times the band's mean power its peak must have.
const rsaMinProminence = 3.0;

/// A window's share of beats that may be thrown out before it is dropped.
const rsaMaxRejected = .1;

/// The fewest windows a night's breathing rate is the median of.
const rsaMinWindows = 3;

/// Breaths a minute in one window of consecutive beat intervals [rrMs] (ms,
/// in order), or null without a clear rhythm or with too few clean beats.
double? rsaBreathsPerMinute(List<int> rrMs) {
  if (rrMs.length < 120) return null;
  final sorted = [...rrMs]..sort();
  final median = sorted[sorted.length ~/ 2].toDouble();
  // Beats outside the plausible range, or far from the window's median
  // (a missed or extra beat), are thrown out.
  final kept = <double>[];
  for (final rr in rrMs) {
    if (rr < 300 || rr > 2000 || (rr - median).abs() > median * .25) continue;
    kept.add(rr.toDouble());
  }
  if (kept.length < rrMs.length * (1 - rsaMaxRejected)) return null;
  // The beats' times, and each interval at the beat that ends it.
  final times = <double>[];
  var t = 0.0;
  for (final rr in kept) {
    t += rr / 1000;
    times.add(t);
  }
  final span = times.last - times.first;
  if (span < rsaWindow.inSeconds * .8) return null;
  // Evenly resampled by linear interpolation.
  final n = (span * rsaSampleHz).floor();
  final x = List<double>.filled(n, 0);
  var j = 0;
  for (var i = 0; i < n; i++) {
    final at = times.first + i / rsaSampleHz;
    while (j < times.length - 2 && times[j + 1] < at) {
      j++;
    }
    final f = (at - times[j]) / (times[j + 1] - times[j]);
    x[i] = kept[j] + (kept[j + 1] - kept[j]) * f.clamp(0.0, 1.0);
  }
  // Without its straight trend, under a Hann window.
  var sx = 0.0, sxx = 0.0, sy = 0.0, sxy = 0.0;
  for (var i = 0; i < n; i++) {
    sx += i;
    sxx += i * i;
    sy += x[i];
    sxy += i * x[i];
  }
  final slope = (n * sxy - sx * sy) / (n * sxx - sx * sx);
  final offset = (sy - slope * sx) / n;
  for (var i = 0; i < n; i++) {
    final hann = .5 - .5 * math.cos(2 * math.pi * i / (n - 1));
    x[i] = (x[i] - offset - slope * i) * hann;
  }
  // The band's power, a breath a minute apart in steps of a tenth.
  final powers = <({double breaths, double power})>[];
  for (
    var breaths = rsaMinBreaths;
    breaths <= rsaMaxBreaths + 1e-9;
    breaths += .1
  ) {
    final w = 2 * math.pi * (breaths / 60) / rsaSampleHz;
    var re = 0.0, im = 0.0;
    for (var i = 0; i < n; i++) {
      re += x[i] * math.cos(w * i);
      im -= x[i] * math.sin(w * i);
    }
    powers.add((breaths: breaths, power: re * re + im * im));
  }
  final mean =
      powers.fold(0.0, (a, p) => a + p.power) / math.max(1, powers.length);
  final peak = powers.reduce((a, b) => b.power > a.power ? b : a);
  if (mean <= 0 || peak.power < mean * rsaMinProminence) return null;
  // At the band's edges no peak is told from a slope into it.
  if (peak.breaths <= rsaMinBreaths + .05 ||
      peak.breaths >= rsaMaxBreaths - .05) {
    return null;
  }
  return peak.breaths;
}

/// A night's breathing rate from its [windows] of consecutive beat
/// intervals (each about [rsaWindow] long): the median of the windows with
/// a clear rhythm, or null with fewer than [rsaMinWindows] of them.
double? rsaNightBreathsPerMinute(Iterable<List<int>> windows) {
  final rates = [for (final w in windows) ?rsaBreathsPerMinute(w)]..sort();
  if (rates.length < rsaMinWindows) return null;
  final m = rates.length ~/ 2;
  return rates.length.isOdd ? rates[m] : (rates[m - 1] + rates[m]) / 2;
}
