import 'package:fjelia_core/services/ownoop_gaps.dart';
import 'package:fjelia_core/services/ownoop_protocol.dart';
import 'package:test/test.dart';

void main() {
  final t0 = DateTime.utc(2026, 12, 11, 22);
  OwnoopSensorRecord at(Duration d) =>
      OwnoopSensorRecord(timestamp: t0.add(d), heartRate: 60, rrMs: const []);

  test('a hole longer than the limit is reported, in time order', () {
    final gaps = ownoopGaps([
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
    expect(ownoopGaps(const []), isEmpty);
    expect(ownoopGaps([at(Duration.zero)]), isEmpty);
    expect(
      ownoopGaps([for (var i = 0; i < 100; i++) at(Duration(minutes: i * 20))]),
      isEmpty,
    );
  });

  test('the limit is exclusive and can be changed', () {
    final two = [at(Duration.zero), at(const Duration(minutes: 30))];
    expect(ownoopGaps(two), isEmpty);
    expect(
      ownoopGaps(two, longerThan: const Duration(minutes: 10)),
      hasLength(1),
    );
  });
}
