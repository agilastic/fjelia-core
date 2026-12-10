import 'package:fjelia_core/services/ownoop_night_hrv.dart';
import 'package:fjelia_core/services/ownoop_protocol.dart';
import 'package:test/test.dart';

void main() {
  final bed = DateTime.utc(2026, 12, 10, 22);

  /// [seconds] records from [from], asleep or not, each second's beats
  /// alternating 1000 / 1040 ms: RMSSD 40 ms.
  List<OwnoopSensorRecord> stretch(
    DateTime from,
    int seconds, {
    int sleep = 1,
    bool beats = true,
    int heartRate = 59,
    int skin = 3400,
  }) => [
    for (var i = 0; i < seconds; i++)
      OwnoopSensorRecord(
        timestamp: from.add(Duration(seconds: i)),
        heartRate: heartRate,
        rrMs: beats ? [i.isEven ? 1000 : 1040] : const [],
        sleepState: sleep,
        skinTemperatureRaw: skin,
      ),
  ];

  test('a night is the median RMSSD of its unbroken stretches', () {
    final records = [
      ...stretch(bed.subtract(const Duration(minutes: 5)), 60, sleep: 0),
      ...stretch(bed, 120),
      // Two seconds without a beat: the stretch ends there.
      ...stretch(bed.add(const Duration(seconds: 120)), 2, beats: false),
      ...stretch(bed.add(const Duration(seconds: 122)), 60),
      ...stretch(bed.add(const Duration(hours: 7)), 60, sleep: 0),
    ];
    final nights = ownoopNights(
      records,
      now: bed.add(const Duration(hours: 8)),
    );
    expect(nights, hasLength(1));
    final night = nights.single;
    expect(night.start, bed);
    expect(night.day, DateTime(2026, 12, 10));
    expect(night.hrv!.rmssd, closeTo(40, 1e-9));
    expect(night.hrv!.validWindows, 2);
    expect(night.hrv!.heartRate, closeTo(60000 / 1020, .5));
  });

  test('no sleep state, no night; a night still going is not over', () {
    expect(
      ownoopNights(
        stretch(bed, 120, sleep: 0),
        now: bed.add(const Duration(hours: 9)),
      ),
      isEmpty,
    );
    expect(
      ownoopNights(stretch(bed, 120), now: bed.add(const Duration(minutes: 5))),
      isEmpty,
    );
  });

  test('sleep further apart than three hours makes two nights', () {
    final nights = ownoopNights([
      ...stretch(bed, 120),
      ...stretch(bed.add(const Duration(hours: 24)), 120),
    ], now: bed.add(const Duration(hours: 30)));
    expect(nights, hasLength(2));
    expect(nights.map((n) => n.day), [
      DateTime(2026, 12, 10),
      DateTime(2026, 12, 11),
    ]);
  });

  test('stretches too short for an RMSSD give a night without HRV', () {
    final nights = ownoopNights([
      for (var k = 0; k < 10; k++)
        ...stretch(bed.add(Duration(minutes: k)), 10),
    ], now: bed.add(const Duration(hours: 2)));
    expect(nights.single.hrv, isNull);
  });

  test('resting heart rate is the lowest five-minute mean', () {
    final nights = ownoopNights([
      ...stretch(bed, 600, heartRate: 60),
      ...stretch(bed.add(const Duration(seconds: 600)), 300, heartRate: 50),
      // Four lower minutes are too short to count on their own.
      ...stretch(bed.add(const Duration(seconds: 900)), 240, heartRate: 40),
      ...stretch(bed.add(const Duration(seconds: 1140)), 600, heartRate: 60),
    ], now: bed.add(const Duration(hours: 3)));
    final resting = nights.single.restingHr!;
    expect(resting, lessThan(50));
    expect(resting, closeTo((60 * 50 + 240 * 40) / 300, 1e-9));
  });

  test('skin temperature: a delta only against three nights before', () {
    final nights = ownoopNights([
      for (var d = 0; d < 4; d++)
        ...stretch(
          bed.add(Duration(days: d)),
          120,
          skin: d < 3 ? 3400 + d * 10 : 3500,
        ),
    ], now: bed.add(const Duration(days: 5)));
    expect(nights.map((n) => n.skinTempC), [34.0, 34.1, 34.2, 35.0]);
    expect(nights.take(3).map((n) => n.skinTempDelta), everyElement(isNull));
    expect(nights.last.skinTempDelta, closeTo(.9, 1e-9));
  });

  test('a strap off the wrist does not make a skin temperature', () {
    final nights = ownoopNights(
      stretch(bed, 120, skin: 2100),
      now: bed.add(const Duration(hours: 2)),
    );
    expect(nights.single.skinTempC, isNull);
  });
}
