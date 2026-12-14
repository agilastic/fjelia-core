import 'dart:math' as math;

import 'package:fjelia_core/services/hilo/pulse_shape.dart';
import 'package:fjelia_core/services/hilo/pulse_template.dart';
import 'package:test/test.dart';

void main() {
  /// 30 s of a wrist pulse at [rateHz]: a systolic wave and a smaller
  /// diastolic one, 61 beats a minute (a period that is no whole number of
  /// 25 Hz samples), more blood less light.
  List<int> pulse(int rateHz, {double noise = 0, int seed = 1}) {
    final random = math.Random(seed);
    const period = 60 / 61;
    double wave(double t) {
      final p = t % period;
      double g(double at, double width) =>
          math.exp(-.5 * math.pow((p - at) / width, 2));
      return g(.18, .07) + .45 * g(.45, .09);
    }

    return [
      for (var i = 0; i < 30 * rateHz; i++)
        (-100000 * wave(i / rateHz) + noise * (random.nextDouble() - .5))
            .round(),
    ];
  }

  /// [samples] at 100 Hz averaged in fours: a 25 Hz sensor integrating.
  List<int> to25(List<int> s) => [
    for (var i = 0; i + 3 < s.length; i += 4)
      ((s[i] + s[i + 1] + s[i + 2] + s[i + 3]) / 4).round(),
  ];

  test('at 25 Hz the template keeps the times it has at 100 Hz, much closer '
      'than the beat median does', () {
    final full = pulse(100), slow = to25(full);
    final reference = pulseTemplateOf(full, 100)!;
    final template = pulseTemplateOf(slow, 25)!;
    final median = pulseShapeOf(slow, 25)!,
        medianFull = pulseShapeOf(full, 100)!;
    expect(template.heartRate, closeTo(61, 1));
    expect(template.beats, greaterThanOrEqualTo(25));
    for (final f in ['p1_t', 'w50_s', 'w75_s']) {
      final error = (template[f] - reference[f]).abs();
      expect(error, lessThan(.006), reason: f);
      expect(
        error,
        lessThan((median[f] - medianFull[f]).abs() + 1e-9),
        reason: f,
      );
    }
    // The rise stops at the systolic wave, not at the diastolic one later.
    final period = 60 / 61;
    expect(reference.peakTime, lessThan(.45 * period));
  });

  test('noise without a pulse, or too short a recording, gives no shape', () {
    final random = math.Random(3);
    expect(
      pulseTemplateOf([for (var i = 0; i < 750; i++) random.nextInt(1000)], 25),
      isNull,
    );
    expect(pulseTemplateOf(to25(pulse(100)).sublist(0, 100), 25), isNull);
  });

  test('band-limited resampling goes through the original samples', () {
    final x = [for (var i = 0; i < 50; i++) math.sin(i / 3)];
    final up = resampleLanczos(x, 4);
    for (var i = 0; i < 50; i++) {
      expect(up[i * 4], closeTo(x[i], 1e-9));
    }
  });
}
