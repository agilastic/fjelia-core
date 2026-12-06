import 'dart:math' as math;

import 'package:fjelia_core/services/hilo/harmonic_phase.dart';
import 'package:test/test.dart';

/// A synthetic wrist recording (no real data): 30 s at 100 Hz of beats at
/// 60 per minute, a fast rise and fall with a reflected wave [reflection]
/// s after the peak, scaled by [gain] on a level [level], upside down as
/// light is.
List<int> _ppg({double reflection = .3, double gain = 1, double level = 0}) => [
  for (var i = 0; i < 3000; i++)
    () {
      final d = (i / 100) % 1.0 - .15;
      final beat = d < 0
          ? math.exp(-math.pow(d / .06, 2))
          : math.exp(-d / .25) +
                .35 * math.exp(-math.pow((d - reflection) / .06, 2));
      return -(gain * 10000 * beat + level).round();
    }(),
];

void main() {
  test('a later reflected wave moves the harmonics\' phases', () {
    final early = harmonicPhasesOf(_ppg(reflection: .25), 100)!;
    final late = harmonicPhasesOf(_ppg(reflection: .4), 100)!;
    expect(early.beats, greaterThanOrEqualTo(harmonicMinBeats));
    double apart(double a, double b) =>
        math.atan2(math.sin(a - b), math.cos(a - b)).abs();
    expect(
      apart(early.second, late.second) + apart(early.third, late.third),
      greaterThan(.1),
    );
  });

  test('timing only: a stronger or shifted signal has the same phases', () {
    final base = harmonicPhasesOf(_ppg(), 100)!;
    final strong = harmonicPhasesOf(_ppg(gain: 3, level: 50000), 100)!;
    // Equal but for rounding to whole samples.
    expect(strong.second, closeTo(base.second, 1e-3));
    expect(strong.third, closeTo(base.third, 1e-3));
  });

  test('noise or a short recording gives no phases', () {
    final random = math.Random(5);
    expect(
      harmonicPhasesOf([
        for (var i = 0; i < 3000; i++) random.nextInt(20000),
      ], 100),
      isNull,
    );
    expect(harmonicPhasesOf(_ppg().sublist(0, 500), 100), isNull);
  });
}
