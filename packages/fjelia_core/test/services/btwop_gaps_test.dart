import 'package:fjelia_core/services/btwop_gaps.dart';
import 'package:fjelia_core/services/btwop_protocol.dart';
import 'package:test/test.dart';

void main() {
  final t0 = DateTime.utc(2026, 12, 11, 22);
  BtwopSensorRecord at(Duration d) =>
      BtwopSensorRecord(timestamp: t0.add(d), heartRate: 60, rrMs: const []);

  test('a hole longer than the limit is reported, in time order', () {
    final gaps = btwopGaps([
      // Deliberately out of order.
      at(const Duration(hours: 10)),
      at(Duration.zero),
      at(const Duration(minutes: 5)),
      at(const Duration(hours: 10, minutes: 1)),
    ]);
    expect(gaps, hasLength(1));
    expect(gaps.single.from, t0.add(const Duration(minutes: 5)));
    expect(gaps.single.to, t0.add(const Duration(hours: 10)));
  });

  test('a continuous record, and one or none, have no gap', () {
    expect(btwopGaps(const []), isEmpty);
    expect(btwopGaps([at(Duration.zero)]), isEmpty);
    expect(
      btwopGaps([for (var i = 0; i < 100; i++) at(Duration(minutes: i * 20))]),
      isEmpty,
    );
  });

  test('the limit is exclusive and can be changed', () {
    final two = [at(Duration.zero), at(const Duration(minutes: 30))];
    expect(btwopGaps(two), isEmpty);
    expect(
      btwopGaps(two, longerThan: const Duration(minutes: 10)),
      hasLength(1),
    );
  });
}
