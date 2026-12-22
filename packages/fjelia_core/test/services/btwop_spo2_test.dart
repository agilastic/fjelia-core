import 'dart:math' as math;

import 'package:fjelia_core/services/btwop_night_hrv.dart';
import 'package:fjelia_core/services/btwop_protocol.dart';
import 'package:test/test.dart';

void main() {
  final t0 = DateTime.utc(2026, 12, 10, 23);
  BtwopSensorRecord at(Duration d, int raw) =>
      BtwopSensorRecord(timestamp: t0.add(d), spo2Raw: raw);

  /// One spot measurement of [values], a second each, [minute] into the night.
  List<BtwopSensorRecord> burst(int minute, List<int> values) => [
    for (var i = 0; i < values.length; i++)
      at(Duration(minutes: minute, seconds: i), values[i]),
  ];

  test('each burst counts once by its median; the night is their geometric '
      'mean, with the lowest burst', () {
    final night = [
      // A long burst does not weigh more than a short one.
      ...burst(0, [96, 97, 97, 97, 98, 97, 97, 97, 96]),
      ...burst(19, [94, 95, 95]),
      // Status codes in between are no reading.
      ...burst(38, [160, 91, 2, 92, 32, 93]),
      at(const Duration(minutes: 50), 0),
    ];
    final s = btwopNightSpo2(night)!;
    expect(s.bursts, 3);
    expect(s.min, 92);
    expect(s.mean, closeTo(math.pow(97 * 95 * 92, 1 / 3), 1e-9));
  });

  test('fewer than three bursts give no blood oxygen', () {
    expect(
      btwopNightSpo2([
        ...burst(0, [96, 97]),
        ...burst(19, [95]),
      ]),
      isNull,
    );
    // Status codes only.
    expect(
      btwopNightSpo2([
        ...burst(0, [2, 4]),
        ...burst(19, [160]),
        ...burst(40, [128]),
      ]),
      isNull,
    );
  });
}
