import 'package:fjelia_core/services/btwop_night_hrv.dart';
import 'package:fjelia_core/services/btwop_protocol.dart';
import 'package:test/test.dart';

void main() {
  final bed = DateTime.utc(2026, 12, 10, 22);

  /// [seconds] records from [from], asleep or not, each second's beats
  /// alternating 1000 / 1040 ms: RMSSD 40 ms.
  List<BtwopSensorRecord> stretch(
    DateTime from,
    int seconds, {
    int sleep = 1,
    bool beats = true,
    int heartRate = 59,
    int skin = 3400,
  }) => [
    for (var i = 0; i < seconds; i++)
      BtwopSensorRecord(
        timestamp: from.add(Duration(seconds: i)),
        heartRate: heartRate,
        rrMs: beats ? [i.isEven ? 1000 : 1040] : const [],
        sleepState: sleep,
        skinTemperatureRaw: skin,
      ),
  ];

  /// The nights with the minimum length off, so a few minutes make one.
  List<BtwopNight> shortNights(
    Iterable<BtwopSensorRecord> records, {
    required DateTime now,
  }) => btwopNights(records, now: now, minNight: Duration.zero);

  test('a night is the median RMSSD of its unbroken stretches', () {
    final records = [
      ...stretch(bed.subtract(const Duration(minutes: 5)), 60, sleep: 0),
      ...stretch(bed, 120),
      // Two seconds without a beat: the stretch ends there.
      ...stretch(bed.add(const Duration(seconds: 120)), 2, beats: false),
      ...stretch(bed.add(const Duration(seconds: 122)), 60),
      ...stretch(bed.add(const Duration(hours: 7)), 60, sleep: 0),
    ];
    final nights = shortNights(records, now: bed.add(const Duration(hours: 8)));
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
      shortNights(
        stretch(bed, 120, sleep: 0),
        now: bed.add(const Duration(hours: 9)),
      ),
      isEmpty,
    );
    expect(
      shortNights(stretch(bed, 120), now: bed.add(const Duration(minutes: 5))),
      isEmpty,
    );
  });

  test('a night is over once the data runs 30 min past the staged wake-up, '
      'though the strap still says asleep (23 Dec 2026)', () {
    // Asleep by the strap's state up to its last record at 07:00; the sleep
    // staging found the wake-up 45 min before.
    final records = stretch(bed, 9 * 3600);
    final last = records.last.timestamp;
    final woke = last.subtract(const Duration(minutes: 45));
    expect(btwopNights(records, now: last), isEmpty);
    final nights = btwopNights(records, now: last, wakes: [woke]);
    expect(nights, hasLength(1));
    expect(nights.single.hrv!.rmssd, closeTo(40, 1e-9));
    // Woken only 10 min before the last record: not over yet.
    expect(
      btwopNights(
        records,
        now: last,
        wakes: [last.subtract(const Duration(minutes: 10))],
      ),
      isEmpty,
    );
    // A wake-up outside the night does not end it.
    expect(
      btwopNights(
        records,
        now: last,
        wakes: [bed.subtract(const Duration(hours: 2))],
      ),
      isEmpty,
    );
  });

  test('sleep further apart than three hours makes two nights', () {
    final nights = shortNights([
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
    final nights = shortNights([
      for (var k = 0; k < 10; k++)
        ...stretch(bed.add(Duration(minutes: k)), 10),
    ], now: bed.add(const Duration(hours: 2)));
    expect(nights.single.hrv, isNull);
  });

  test('resting heart rate is the lowest five-minute mean', () {
    final nights = shortNights([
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
    final nights = shortNights([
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

  test('earlier nights not read give the same skin baseline', () {
    // Only the last night is read; the three before come from what was
    // saved of them.
    final nights = btwopNights(
      stretch(bed.add(const Duration(days: 3)), 120, skin: 3500),
      now: bed.add(const Duration(days: 5)),
      minNight: Duration.zero,
      priorSkins: const [34.0, 34.1, 34.2],
    );
    expect(nights.single.skinTempDelta, closeTo(.9, 1e-9));
  });

  test('a strap off the wrist does not make a skin temperature', () {
    final nights = shortNights(
      stretch(bed, 120, skin: 2100),
      now: bed.add(const Duration(hours: 2)),
    );
    expect(nights.single.skinTempC, isNull);
  });

  group('a night is a long stretch', () {
    // Real nights: hours, with the heart rate a test can tell apart.
    List<BtwopSensorRecord> spell(DateTime from, Duration length, int hr) =>
        stretch(from, length.inSeconds, heartRate: hr);

    test('a 40-minute still spell is no night, and does not change one', () {
      final night = spell(bed, const Duration(hours: 7), 50);
      // Next midday: still for 40 minutes at a higher heart rate.
      final midday = spell(
        bed.add(const Duration(hours: 14)),
        const Duration(minutes: 40),
        62,
      );
      final nights = btwopNights([
        ...night,
        ...midday,
      ], now: bed.add(const Duration(hours: 20)));
      expect(nights, hasLength(1));
      expect(nights.single.start, bed);
      expect(nights.single.restingHr, 50);
    });

    test('with nothing but a short spell there is no night at all', () {
      expect(
        btwopNights(
          spell(bed, const Duration(minutes: 40), 62),
          now: bed.add(const Duration(hours: 3)),
        ),
        isEmpty,
      );
    });

    test('of two long spells ending the same day the longer is the night', () {
      final day = DateTime.utc(2026, 12, 10, 23);
      final nights = btwopNights([
        // 3 h to 02:00 and 4 h from 06:00 to 10:00: the same local day.
        ...spell(day, const Duration(hours: 3), 50),
        ...spell(DateTime.utc(2026, 12, 11, 6), const Duration(hours: 4), 60),
      ], now: day.add(const Duration(hours: 20)));
      expect(nights, hasLength(1));
      expect(nights.single.restingHr, 60);
    });

    test('three hours is the least a night can be', () {
      // N records one second apart span N - 1 seconds.
      final just = btwopNights(
        spell(bed, const Duration(hours: 3, seconds: 1), 50),
        now: bed.add(const Duration(hours: 8)),
      );
      final under = btwopNights(
        spell(bed, const Duration(hours: 3) - const Duration(seconds: 30), 50),
        now: bed.add(const Duration(hours: 8)),
      );
      expect(just, hasLength(1));
      expect(under, isEmpty);
    });
  });

  group('a strap with no sleep state (the 4.0)', () {
    List<BtwopSensorRecord> still(DateTime from, int seconds, int hr) => [
      for (var i = 0; i < seconds; i++)
        BtwopSensorRecord(
          timestamp: from.add(Duration(seconds: i)),
          heartRate: hr,
          rrMs: [i.isEven ? 1000 : 1040],
        ),
    ];
    final now = bed.add(const Duration(hours: 12));

    test('has no night without a window of its own', () {
      expect(btwopNights(still(bed, 4 * 3600, 52), now: now), isEmpty);
    });

    test('has its nights where the movement says it slept', () {
      final end = bed.add(const Duration(hours: 4));
      final nights = btwopNights(
        still(bed, 4 * 3600 + 1, 52),
        now: now,
        windows: [(bed, end)],
      );
      expect(nights, hasLength(1));
      expect(nights.single.start, bed);
      expect(nights.single.end, end);
      expect(nights.single.restingHr, 52);
      expect(nights.single.hrv?.rmssd, closeTo(40, 1));
      // No skin temperature: that is the 5's own sleep-state strap.
      expect(nights.single.skinTempC, isNull);
    });

    test('a window shorter than a night is no night', () {
      expect(
        btwopNights(
          still(bed, 3600, 52),
          now: now,
          windows: [(bed, bed.add(const Duration(minutes: 40)))],
        ),
        isEmpty,
      );
    });

    test('a strap that has a sleep state ignores the windows', () {
      final records = [
        for (var i = 0; i < 4 * 3600; i++)
          BtwopSensorRecord(
            timestamp: bed.add(Duration(seconds: i)),
            heartRate: 50,
            rrMs: const [1000],
            sleepState: 1,
          ),
      ];
      final nights = btwopNights(
        records,
        now: now,
        windows: [(bed.subtract(const Duration(hours: 5)), bed)],
      );
      expect(nights.single.start, bed);
    });
  });
}
