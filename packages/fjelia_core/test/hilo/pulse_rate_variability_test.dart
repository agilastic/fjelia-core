import 'dart:math' as math;

import 'package:fjelia_core/services/hilo/pulse_rate_variability.dart';
import 'package:test/test.dart';

/// A synthetic wrist recording (no real data): 30 s at 100 Hz with a beat
/// starting at each of [onsets] (seconds), each a fast rise and an
/// exponential fall, upside down as light is.
List<int> _ppg(List<double> onsets) => [
  for (var i = 0; i < 3000; i++)
    () {
      final t = i / 100;
      var v = 0.0;
      for (final o in onsets) {
        final d = t - o - .15;
        if (d < -.3 || d > 1.5) continue;
        v += d < 0
            ? math.exp(-math.pow(d / .06, 2))
            : math.exp(-d / .3) + .1 * math.exp(-math.pow((d - .3) / .05, 2));
      }
      return -(10000 * v).round();
    }(),
];

/// Beat onsets with intervals of [a] and [b] ms in turn.
List<double> _alternating(double a, double b) {
  final onsets = <double>[.3];
  while (onsets.last < 29) {
    onsets.add(onsets.last + (onsets.length.isOdd ? a : b) / 1000);
  }
  return onsets;
}

void main() {
  test('alternating intervals give their successive difference', () {
    // 950 and 1050 ms in turn: every successive difference is 100 ms.
    final w = pulseRateOf(_ppg(_alternating(950, 1050)), 100)!;
    expect(w.usable, isTrue);
    expect(w.heartRate, closeTo(60, 2));
    expect(w.rmssd, closeTo(100, 8));
    for (final timing in PulseTiming.values) {
      final t = pulseRateOf(
        _ppg(_alternating(950, 1050)),
        100,
        timing: timing,
      )!;
      expect(t.rmssd, closeTo(100, 8), reason: timing.name);
    }
  });

  test('a steady pulse has almost no variability', () {
    final w = pulseRateOf(_ppg(_alternating(1000, 1000)), 100)!;
    expect(w.usable, isTrue);
    expect(w.rmssd, lessThan(5));
  });

  test('too few beats or noise make no RMSSD', () {
    // At 35 per minute a 30 s recording has fewer than 18 intervals.
    final slow = pulseRateOf(_ppg(_alternating(1700, 1700)), 100)!;
    expect(slow.usable, isFalse);
    expect(slow.rmssd, isNull);
    final random = math.Random(3);
    final noise = pulseRateOf([
      for (var i = 0; i < 3000; i++) random.nextInt(20000),
    ], 100);
    expect(noise?.rmssd, isNull);
  });

  test('a night is the median of its usable recordings', () {
    PulseRateWindow window(double a, double b) =>
        pulseRateOf(_ppg(_alternating(a, b)), 100)!;
    final night = nightlyPrv([
      window(980, 1020), // 40 ms
      window(970, 1030), // 60 ms
      window(990, 1010), // 20 ms
      window(1700, 1700), // too few intervals
      null, // no pulse
    ])!;
    expect(night.validWindows, 3);
    expect(night.expectedWindows, 5);
    expect(night.coverage, closeTo(.6, 1e-9));
    expect(night.rmssd, closeTo(40, 6));
    expect(night.p25, lessThan(night.rmssd));
    expect(night.p75, greaterThan(night.rmssd));
    expect(night.lnRmssd, closeTo(math.log(night.rmssd), 1e-12));
    expect(nightlyPrv([null, window(1700, 1700)]), isNull);
  });
}
