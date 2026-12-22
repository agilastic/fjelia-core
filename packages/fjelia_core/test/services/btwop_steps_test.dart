import 'dart:typed_data';

import 'package:fjelia_core/services/btwop_device_family.dart';
import 'package:fjelia_core/services/btwop_framing.dart';
import 'package:fjelia_core/services/btwop_protocol.dart';
import 'package:fjelia_core/services/btwop_steps.dart';
import 'package:test/test.dart';

void main() {
  final t0 = DateTime(2026, 12, 11, 23, 59, 50);
  BtwopSensorRecord at(int second, int counter) => BtwopSensorRecord(
    timestamp: t0.add(Duration(seconds: second)),
    stepCounter: counter,
  );
  final dec11 = DateTime(2026, 12, 11), dec12 = DateTime(2026, 12, 12);

  test('steps go to the day of the second they were counted in', () {
    expect(
      btwopDailySteps([at(0, 100), at(5, 110), at(15, 125), at(20, 130)]),
      {dec11: 10, dec12: 20},
    );
  });

  test('a restart counts from zero, a wrap goes on', () {
    // Restarted after a gap of an hour: 40 steps since.
    expect(btwopDailySteps([at(0, 3326), at(3600, 40), at(3601, 42)]), {
      dec12: 42,
    });
    expect(btwopDailySteps([at(0, 65534), at(1, 2)]), {dec11: 4});
  });

  test('a jump no walker makes counts nothing; records in any order', () {
    expect(
      btwopDailySteps([at(2, 9000), at(0, 100), at(1, 102), at(3, 9003)]),
      {dec11: 5},
    );
  });

  test('records without the counter (the 4.0) give no steps', () {
    expect(
      btwopDailySteps([
        BtwopSensorRecord(timestamp: t0, heartRate: 60),
        BtwopSensorRecord(timestamp: t0.add(const Duration(seconds: 1))),
      ]),
      isEmpty,
    );
  });

  test('an Btwop 5 per-second record carries its step counter', () {
    final inner = Uint8List(112);
    final d = ByteData.sublistView(inner);
    inner[0] = 47;
    inner[1] = 18;
    d.setUint32(7, 1797000000, Endian.little);
    inner[14] = 60;
    d.setUint16(49, 18404, Endian.little);
    inner[74] = 96;
    final frame = btwopFrame(inner, family: DeviceFamily.btwop5);
    final record = BtwopPacket.decode(
      frame,
      DeviceFamily.btwop5,
    ).sensor(now: DateTime.utc(2026, 12, 13))!;
    expect(record.stepCounter, 18404);
    expect(record.spo2Raw, 96);
  });
}
