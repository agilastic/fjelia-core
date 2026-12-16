import 'package:fjelia_core/models/heart_rate.dart';
import 'package:fjelia_core/services/heart_rate_thinning.dart';
import 'package:test/test.dart';

/// Heart rate stored when it changes by 3 bpm or 5 minutes passed; every
/// value within activities (16 Dec 2026: 8.3 times fewer, within 2 bpm).
void main() {
  final t0 = DateTime.utc(2026, 12, 16, 8);
  TimedHeartRate at(int s, double bpm) =>
      TimedHeartRate(t0.add(Duration(seconds: s)), bpm, 'whoop');

  test('steady values are kept every 5 minutes, the end too', () {
    final steady = [for (var s = 0; s < 900; s++) at(s, 55 + (s % 2))];
    final kept = thinHeartRate(steady);
    expect(kept.map((k) => k.timestamp.difference(t0).inSeconds),
        [0, 300, 600, 899]);
  });

  test('a step of 3 bpm keeps the value before it and the new one', () {
    final step = [
      for (var s = 0; s < 60; s++) at(s, 55),
      for (var s = 60; s < 120; s++) at(s, 70),
    ];
    final kept = thinHeartRate(step);
    expect(
      kept.map((k) => (k.timestamp.difference(t0).inSeconds, k.bpm)),
      [(0, 55.0), (59, 55.0), (60, 70.0), (119, 70.0)],
    );
  });

  test('every value within an activity, thinned outside', () {
    final samples = [for (var s = 0; s < 600; s++) at(s, 60)];
    final kept = thinHeartRate(
      samples,
      keepAll: [
        (start: t0.add(const Duration(seconds: 100)),
         end: t0.add(const Duration(seconds: 200))),
      ],
    );
    final inside = kept.where((k) {
      final s = k.timestamp.difference(t0).inSeconds;
      return s >= 100 && s < 200;
    });
    expect(inside.length, 100);
    expect(kept.length, lessThan(110));
  });

  test('the value stored before decides the first one', () {
    final kept = thinHeartRate([at(10, 61), at(20, 64)], last: at(0, 60));
    expect(kept.map((k) => k.bpm), [61, 64],
        reason: '61 is the value before the step to 64, 64 the step and end');
    expect(thinHeartRate([at(10, 61)], last: at(0, 60)).map((k) => k.bpm),
        [61], reason: 'the end is kept');
  });
}
