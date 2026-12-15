import 'package:fjelia_core/services/load_balance.dart';
import 'package:fjelia_core/services/training_form.dart';
import 'package:test/test.dart';

void main() {
  test('ramp states: losing, steady, building, aggressive', () {
    expect(RampState.of(-4), RampState.losing);
    expect(RampState.of(2), RampState.steady);
    expect(RampState.of(5), RampState.building);
    expect(RampState.of(9), RampState.aggressive);
  });

  // Two weeks from Monday 30 November 2026: the first the same 50 every day,
  // the second 0, 100, 0, 100 ...; fitness rising by 1 a day.
  final form = [
    for (var i = 0; i < 14; i++)
      FormPoint(
        date: DateTime(2026, 11, 30 + i),
        ctl: 40.0 + i,
        atl: 50,
        load: i < 7 ? 50 : (i.isEven ? 100 : 0),
      ),
  ];

  test('Foster: the same load every day has no monotony to tell; '
      'alternating days are far from monotonous', () {
    final weeks = loadWeeks(form);
    expect(weeks, hasLength(2));
    expect(weeks.first.start, DateTime(2026, 11, 30));
    expect(weeks.first.load, 350);
    expect(weeks.first.monotony, isNull);
    final second = weeks.last;
    expect(second.load, 300);
    // Mean 300/7 over a deviation of 49.5.
    expect(second.monotony, closeTo(.866, .001));
    expect(second.strain, closeTo(259.8, .1));
    expect(second.monotonous, isFalse);
    // Fitness on 13 December (53) against 6 December (46).
    expect(second.ramp, 7);
    expect(second.rampState, RampState.building);
  });

  test('a week of nearly equal days is monotonous', () {
    final week = loadWeeks([
      for (var i = 0; i < 7; i++)
        FormPoint(
          date: DateTime(2026, 11, 30 + i),
          ctl: 40,
          atl: 40,
          load: i == 6 ? 40 : 50,
        ),
    ]).single;
    expect(week.monotony, greaterThan(highMonotony));
    expect(week.monotonous, isTrue);
  });

  test('weeks start at the week of [from]; the current one may be short', () {
    final weeks = loadWeeks(form.sublist(0, 10), from: DateTime(2026, 12, 9));
    expect(weeks.single.start, DateTime(2026, 12, 7));
    expect(weeks.single.days, 3);
  });

  test('the recent trend: fitness against a week ago, this week and the one '
      'before', () {
    final t = recentLoadTrend(form)!;
    expect(t.ramp, 7);
    expect(t.week, 300);
    expect(t.weekBefore, 350);
  });

  group('intensity distribution', () {
    IntensityDistribution? kind(List<double> minutes) =>
        intensityShares([for (final m in minutes) m * 60])?.distribution;

    test('polarised: mostly easy, then hard, little moderate', () {
      final s = intensityShares([
        for (final m in [300.0, 100, 20, 60, 20]) m * 60,
      ])!;
      expect(s.easy, .8);
      expect(s.moderate, .04);
      expect(s.hard, .16);
      expect(s.index, greaterThan(2));
      expect(s.distribution, IntensityDistribution.polarised);
    });
    test('pyramidal, threshold, high intensity, mixed', () {
      expect(kind([300, 100, 60, 30, 10]), IntensityDistribution.pyramidal);
      expect(kind([60, 40, 200, 40, 10]), IntensityDistribution.threshold);
      expect(kind([60, 20, 20, 100, 40]), IntensityDistribution.highIntensity);
      // Easy, hard, then moderate, but the index stays under 2.
      expect(kind([200, 100, 50, 60, 0]), IntensityDistribution.mixed);
    });
    test('under five minutes tells nothing', () {
      expect(intensityShares([100, 50, 0, 0, 0]), isNull);
    });
  });
}
