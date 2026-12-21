import 'package:fjelia_core/models/pace_series.dart';
import 'package:test/test.dart';

void main() {
  // 3 m/s is 5:33 min/km.
  double pace(double mps) => 1000 / mps / 60;

  test('standing still is a gap, not a 30 min/km spike', () {
    final out = chartPace([
      ...List.filled(8, 3.0),
      0.4,
      0.2,
      0.3,
      ...List.filled(8, 3.0),
    ]);
    expect(out.sublist(8, 11), [null, null, null]);
    expect(out.first, closeTo(pace(3), 1e-9));
    expect(out.whereType<double>().every((p) => p < stopPaceMinutes), isTrue);
  });

  test(
    'a very slow but moving pace (just under the stop limit) is a gap too',
    () {
      // 1 m/s is 16:40 min/km: slower than any running pace in a chart.
      final out = chartPace([
        ...List.filled(6, 3.0),
        1,
        ...List.filled(6, 3.0),
      ]);
      expect(out[6], isNull);
    },
  );

  test('a walking break stays visible', () {
    // 1.5 m/s is 11:07 min/km.
    final out = chartPace([1.5, 1.5, 1.5, 1.5, 1.5]);
    expect(out.every((p) => p != null && (p - pace(1.5)).abs() < 1e-9), isTrue);
  });

  test('a single GPS jump is smoothed away', () {
    final out = chartPace([3, 3, 3, 1.6, 3, 3, 3]);
    expect(out[3], closeTo(pace(3), 1e-9));
  });

  test('the median never reaches across a stop', () {
    final out = chartPace([...List.filled(6, 2.0), 0, ...List.filled(6, 4.0)]);
    expect(out[1], closeTo(pace(2), 1e-9));
    expect(out[11], closeTo(pace(4), 1e-9));
  });

  test('missing and non-finite speeds are gaps', () {
    expect(chartPace([null, double.nan, double.infinity]), [null, null, null]);
  });

  test('speed leaves out standing still and keeps km/h', () {
    final out = chartSpeed([10, 10, 0.1, 10, 10]);
    expect(out[2], isNull);
    expect(out[0], closeTo(36, 1e-9));
  });

  test('the axis follows the bulk, not the outlier', () {
    final values = [for (var i = 0; i < 100; i++) 5.0 + (i % 10) / 10, 30.0];
    final (low, high) = robustRange(values);
    expect(high, lessThan(7));
    expect(low, greaterThan(4));
  });

  test('a flat series still gets a usable span', () {
    final (low, high) = robustRange([5, 5, 5], minSpan: 1);
    expect(high - low, greaterThanOrEqualTo(1));
    expect(robustRange(const []), (0, 1));
  });

  test('focusRange zooms to the efforts: a warm-up and walk breaks are '
      'clipped', () {
    final hr = [
      for (var i = 0; i < 3; i++) 80.0 + i * 10, // warm-up
      for (var i = 0; i < 100; i++) 150.0 + (i % 10), // the efforts
      for (var i = 0; i < 2; i++) 118.0, // a walk break
    ];
    final (low, high) = focusRange(hr, minSpan: 15);
    expect(low, greaterThan(140));
    expect(high, lessThan(165));
    final (wideLow, _) = robustRange(hr);
    expect(wideLow, lessThan(low));
  });

  test('the slowing into a stop and the start after it are gaps too '
      '(21 Dec 2026)', () {
    // 3.3 m/s running, a GPS ramp down to a halt and back up.
    final out = chartPace([
      ...List.filled(10, 3.3),
      2.4,
      1.6,
      1.0,
      0.3,
      0.2,
      1.1,
      1.8,
      2.6,
      ...List.filled(10, 3.3),
    ]);
    // 1.0 to 1.1 m/s stand (slower than 15′); three samples either side
    // go with them, the slowing and the start.
    for (var i = 9; i <= 18; i++) {
      expect(out[i], isNull, reason: 'sample $i');
    }
    expect(out[8], closeTo(pace(3.3), 1e-9));
    expect(out[19], closeTo(pace(3.3), 1e-9));
    // No dip towards the stop is drawn.
    expect(out.whereType<double>().every((p) => p < 6), isTrue);
  });

  test(
    'creeping at twice the median pace is a stop, a recovery jog is not',
    () {
      // Running at 5′03″ (3.3 m/s): 1.6 m/s (10′25″) creeps, 2.4 m/s
      // (6′57″) jogs.
      final out = chartPace([
        ...List.filled(12, 3.3),
        ...List.filled(5, 2.4),
        ...List.filled(12, 3.3),
        ...List.filled(5, 1.6),
        ...List.filled(12, 3.3),
      ]);
      expect(out[14], closeTo(pace(2.4), 1e-9));
      expect(out[31], isNull);
    },
  );
}
