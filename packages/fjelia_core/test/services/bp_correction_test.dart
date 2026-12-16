import 'dart:math' as math;

import 'package:fjelia_core/services/bp_correction.dart';
import 'package:fjelia_core/services/hilo/offline_bp.dart' show BpValue;
import 'package:test/test.dart';

/// Synthetic samples (no real data): two readings a day for [days] days.
/// The estimate misses by `effect` mmHg per unit of night stress, plus
/// noise; the HRV is unrelated.
List<BpErrorSample> _samples({
  required int days,
  required double effect,
  int seed = 1,
}) {
  final random = math.Random(seed);
  final start = DateTime(2026, 9, 1, 8);
  return [
    for (var d = 0; d < days; d++)
      for (var k = 0; k < 2; k++)
        () {
          final stress = random.nextDouble() * 20 - 10;
          final noise = random.nextDouble() * 4 - 2;
          return BpErrorSample(
            at: start.add(Duration(days: d, minutes: 30 * k)),
            error: BpValue(-3 + effect * stress + noise, -2 + noise / 2),
            covariates: {
              BpCovariate.nightStress: stress,
              BpCovariate.hrv: random.nextDouble() * 10 - 5,
            },
          );
        }(),
  ];
}

void main() {
  test('a circumstance that moves the error is found and, proven, used', () {
    final samples = _samples(days: 30, effect: 0.6);
    final search = bpCovariateSearch(samples);
    expect(search.first.covariate, BpCovariate.nightStress);
    expect(search.first.gain, greaterThan(bpCorrectionMinGain));
    expect(search.first.correlation, greaterThan(.8));
    final c = bpCorrection(samples)!;
    expect(c.covariate, BpCovariate.nightStress);
    // A night 10 above the mean: the estimate goes up by about 6 mmHg.
    final corrected = c.apply(const BpValue(120, 80), c.result.centre + 10);
    expect(corrected.systolic, closeTo(126, 1));
    // At the mean, and without a value, the estimate stays.
    expect(c.apply(const BpValue(120, 80), c.result.centre).systolic, 120);
    expect(c.apply(const BpValue(120, 80), null).systolic, 120);
  });

  test('a circumstance that does not help is never used', () {
    expect(bpCorrection(_samples(days: 30, effect: 0)), isNull);
  });

  test('too few days decide nothing, however strong it looks', () {
    final samples = _samples(days: bpCorrectionMinDays - 1, effect: 0.6);
    expect(bpCovariateSearch(samples), isNotEmpty, reason: 'shown');
    expect(bpCorrection(samples), isNull, reason: 'not used');
  });

  test('a day is tested on what the other days taught: one odd day does '
      'not make a rule', () {
    // Everything noise, but one day with a huge error and a huge value.
    final samples = [
      ..._samples(days: 25, effect: 0, seed: 3),
      BpErrorSample(
        at: DateTime(2026, 12, 7, 9),
        error: const BpValue(-30, -10),
        covariates: const {BpCovariate.nightStress: 40},
      ),
    ];
    expect(bpCorrection(samples), isNull);
  });

  test('deviation from the 28 days before', () {
    final series = {
      for (var i = 1; i <= 28; i++) DateTime(2026, 12, 16 - i): 40.0,
      DateTime(2026, 12, 16): 33.0,
    };
    expect(bpDeviation(series, DateTime(2026, 12, 16)), -7);
    expect(bpDeviation(series, DateTime(2026, 12, 17)), isNull);
    expect(
      bpDeviation({DateTime(2026, 12, 16): 33}, DateTime(2026, 12, 16)),
      isNull,
      reason: 'nothing before it',
    );
  });
}
