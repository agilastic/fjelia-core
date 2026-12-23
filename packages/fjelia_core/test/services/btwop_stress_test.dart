import 'dart:math' as math;

import 'package:fjelia_core/services/btwop_protocol.dart';
import 'package:fjelia_core/services/btwop_stress.dart';
import 'package:test/test.dart';

void main() {
  final t0 = DateTime.utc(2026, 12, 11, 9);

  /// [minutes] of seconds from [from] minutes after t0.
  List<BtwopSensorRecord> seconds(
    int from,
    int minutes, {
    int hr = 60,
    double motion = .02,
    int sleep = 0,
    int activity = 0,
  }) => [
    for (var s = 0; s < minutes * 60; s++)
      BtwopSensorRecord(
        timestamp: t0.add(Duration(minutes: from, seconds: s)),
        heartRate: hr,
        motion: motion,
        sleepState: sleep,
        activityClass: activity,
      ),
  ];

  test('calm blocks: awake, still, not walking, most seconds with a pulse', () {
    final calm = btwopCalmBlocks([
      ...seconds(0, 9, hr: 61), // three blocks
      ...seconds(9, 3, motion: .5), // moving
      ...seconds(12, 3, activity: 1), // walking
      ...seconds(15, 3, sleep: 2), // asleep
      ...seconds(18, 2), // two thirds of a block
    ]);
    expect(calm, hasLength(3));
    expect(calm.first.heartRate, 61);
    expect(calm.first.start, t0);
  });

  test('with the staged nights, awake is outside them, whatever the '
      "strap's state (23 Dec 2026: state 3 for 90 min after waking)", () {
    // State 3 from minute 0 to 30; the staged night ended at minute 12.
    final records = seconds(0, 30, sleep: 3);
    expect(btwopCalmBlocks(records), isEmpty);
    final calm = btwopCalmBlocks(
      records,
      sleeps: [
        (
          t0.subtract(const Duration(hours: 7)),
          t0.add(const Duration(minutes: 12)),
        ),
      ],
    );
    // Blocks of minutes 12–15 … 27–30: six.
    expect(calm, hasLength(6));
    expect(calm.first.start, t0.add(const Duration(minutes: 12)));
    // Inside a staged night nothing is calm, whatever the state says.
    expect(
      btwopCalmBlocks(
        seconds(0, 30),
        sleeps: [(t0, t0.add(const Duration(minutes: 30)))],
      ),
      isEmpty,
    );
  });

  test("a day's stress: the rise of the calm rate over the night's resting "
      'rate, with the variability where the optical windows show it', () {
    final calm = [
      for (var i = 0; i < 6; i++)
        (start: t0.add(Duration(minutes: 3 * i)), heartRate: 60.0),
    ];
    // 60 against a resting 45: a third above, of the 120 % span.
    final rateOnly = btwopDayStress(
      calm: calm,
      windows: const [],
      restingHr: 45,
    )!;
    expect(rateOnly.stress, closeTo(100 * (15 / 45) / 1.2, 1e-9));
    expect((rateOnly.blocks, rateOnly.withPrv), (6, 0));

    // One block with a window at half the night's variability: that block
    // counts half its rate and half 0.5.
    final withPrv = btwopDayStress(
      calm: calm,
      windows: [(start: t0.add(const Duration(seconds: 30)), rmssd: 20)],
      restingHr: 45,
      nightRmssd: 40,
    )!;
    final rate = (15 / 45) / 1.2, prv = math.log(2) / math.log(4);
    expect(
      withPrv.stress,
      closeTo(100 * (5 * rate + (rate + prv) / 2) / 6, 1e-9),
    );
    expect(withPrv.withPrv, 1);
  });

  test('too few calm blocks, or no baseline nights, give no stress', () {
    expect(
      btwopDayStress(
        calm: [(start: t0, heartRate: 60.0)],
        windows: const [],
        restingHr: 45,
      ),
      isNull,
    );
    final b = btwopStressBaseline([
      (restingHr: 45.0, rmssd: 40.0),
      (restingHr: 47.0, rmssd: null),
    ]);
    expect((b.restingHr, b.rmssd), (null, null));
    final c = btwopStressBaseline([
      for (var i = 0; i < 20; i++) (restingHr: 40.0 + i, rmssd: 30.0 + i),
    ]);
    // The last 14 nights: 46…59, median 52.5.
    expect(c.restingHr, 52.5);
  });
}
