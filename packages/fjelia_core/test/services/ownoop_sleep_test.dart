import 'dart:math' as math;

import 'package:fjelia_core/models/garmin_data.dart' show SleepPhase;
import 'package:fjelia_core/services/ownoop_protocol.dart'
    show OwnoopSensorRecord;
import 'package:fjelia_core/services/ownoop_sleep.dart';
import 'package:test/test.dart';

void main() {
  // A synthetic night: still wrist (flat gravity with tiny jitter) and a low,
  // gently varying heart rate for several hours, framed by awake activity.
  List<OwnoopSensorRecord> night(DateTime bed) {
    final r = math.Random(7);
    final out = <OwnoopSensorRecord>[];
    OwnoopSensorRecord rec(int sec, int hr, double jitter, int rr) =>
        OwnoopSensorRecord(
          timestamp: bed.add(Duration(seconds: sec)),
          heartRate: hr,
          rrMs: [rr],
          gravity: [
            jitter * (r.nextDouble() - .5),
            jitter * (r.nextDouble() - .5),
            1 + jitter * (r.nextDouble() - .5),
          ],
          sleepState: jitter < .05 ? 2 : 0,
        );
    // 10 min awake before bed: moving, higher HR.
    for (var s = 0; s < 600; s++) {
      out.add(rec(s, 70 + r.nextInt(10), .4, 60000 ~/ 72));
    }
    // 7 h asleep: still, HR 50-58, occasional REM-like bursts.
    for (var s = 600; s < 600 + 7 * 3600; s++) {
      final rem = (s ~/ 1800) % 3 == 2; // a REM-ish block every ~90 min
      final hr = rem ? 60 + r.nextInt(6) : 50 + r.nextInt(6);
      out.add(rec(s, hr, rem ? .06 : .02, 60000 ~/ hr));
    }
    // 10 min awake after.
    for (var s = 600 + 7 * 3600; s < 1200 + 7 * 3600; s++) {
      out.add(rec(s, 72 + r.nextInt(10), .4, 60000 ~/ 74));
    }
    return out;
  }

  test('stages a still night into wake/NREM/REM phases', () {
    final bed = DateTime.utc(2026, 12, 10, 23);
    final sleeps = ownoopSleep(
      night(bed),
      now: bed.add(const Duration(hours: 10)),
    );
    expect(sleeps, hasLength(1));
    final data = sleeps.single.data;
    // A real night's worth of sleep was found.
    expect(data.totalSleep.inHours, greaterThanOrEqualTo(3));
    // Three-class only: no deep is produced.
    expect(data.deepSleep, Duration.zero);
    // Both NREM (light) and some REM are present.
    expect(data.lightSleep.inMinutes, greaterThan(60));
    expect(data.remSleep.inMinutes, greaterThan(0));
    // Phases are contiguous and ordered.
    for (var i = 1; i < data.phases.length; i++) {
      expect(data.phases[i].start.isBefore(data.phases[i].end), isTrue);
      expect(!data.phases[i].start.isBefore(data.phases[i - 1].end), isTrue);
    }
  });

  test('a short or motion-only record is not staged', () {
    final bed = DateTime.utc(2026, 12, 10, 23);
    final r = math.Random(1);
    final moving = [
      for (var s = 0; s < 3600; s++)
        OwnoopSensorRecord(
          timestamp: bed.add(Duration(seconds: s)),
          heartRate: 80 + r.nextInt(20),
          gravity: [r.nextDouble(), r.nextDouble(), r.nextDouble()],
          sleepState: 0,
        ),
    ];
    expect(
      ownoopSleep(moving, now: bed.add(const Duration(hours: 5))),
      isEmpty,
    );
  });

  test('a night still in progress is not returned', () {
    final bed = DateTime.utc(2026, 12, 10, 23);
    // Five hours in, still asleep: the record ends with the sleep, so the
    // night is long enough to stage but not over.
    final now = bed.add(const Duration(hours: 5));
    final sofar = night(bed).where((r) => !r.timestamp.isAfter(now)).toList();
    expect(ownoopSleep(sofar, now: now), isEmpty);
    // The same record, read once the night is over, gives it.
    expect(
      ownoopSleep(sofar, now: now.add(const Duration(hours: 1))),
      hasLength(1),
    );
  });

  test('sleepAgreement scores two hypnograms on their overlap', () {
    final t = DateTime.utc(2026, 12, 11, 0);
    final a = [
      SleepPhase(t, t.add(const Duration(hours: 1)), 'light'),
      SleepPhase(
        t.add(const Duration(hours: 1)),
        t.add(const Duration(hours: 2)),
        'rem',
      ),
    ];
    // b agrees on the first hour, differs on the second; deep counts as NREM.
    final b = [
      SleepPhase(t, t.add(const Duration(hours: 1)), 'deep'),
      SleepPhase(
        t.add(const Duration(hours: 1)),
        t.add(const Duration(hours: 2)),
        'light',
      ),
    ];
    expect(sleepAgreement(a, b), closeTo(0.5, 0.02));
    expect(sleepAgreement(a, a), 1.0);
    expect(sleepAgreement(a, const []), 0);
  });

  test('firmwareAsleepFraction counts the strap sleep-state byte', () {
    final t = DateTime.utc(2026, 12, 11);
    final recs = [
      for (var s = 0; s < 10; s++)
        OwnoopSensorRecord(
          timestamp: t.add(Duration(seconds: s)),
          heartRate: 55,
          sleepState: s < 7 ? 2 : 0,
        ),
    ];
    expect(firmwareAsleepFraction(recs), closeTo(0.7, 1e-9));
  });

  group('which nights, and on which day', () {
    final bedLocal = DateTime(2026, 12, 10, 23);

    /// A worn-all-day stretch: [from] for [length] with the wrist moving.
    List<OwnoopSensorRecord> moving(DateTime from, Duration length) {
      final r = math.Random(3);
      return [
        for (var s = 0; s < length.inSeconds; s++)
          OwnoopSensorRecord(
            timestamp: from.add(Duration(seconds: s)),
            heartRate: 70 + r.nextInt(15),
            rrMs: const [820],
            gravity: [r.nextDouble() - .5, r.nextDouble() - .5, 1],
            sleepState: 0,
          ),
      ];
    }

    test('a night belongs to the day it ended', () {
      final sleeps = ownoopSleep(
        night(bedLocal),
        now: bedLocal.add(const Duration(hours: 10)),
      );
      expect(sleeps, hasLength(1));
      final s = sleeps.single;
      final end = s.end.toLocal();
      expect(s.data.date, DateTime(end.year, end.month, end.day));
      // Bed at 23:00 on the 10th, up on the morning of the 11th.
      expect(s.data.date, DateTime(2026, 12, 11));
      expect(s.start.toLocal().day, 10);
    });

    test('a night that starts after midnight is dated by that same day', () {
      final late = DateTime(2026, 12, 11, 0, 30);
      final sleeps = ownoopSleep(
        night(late),
        now: late.add(const Duration(hours: 10)),
      );
      expect(sleeps, hasLength(1));
      expect(sleeps.single.data.date, DateTime(2026, 12, 11));
    });

    test('a night that starts just before midnight ends on the next day', () {
      final late = DateTime(2026, 12, 10, 23, 59);
      final sleeps = ownoopSleep(
        night(late),
        now: late.add(const Duration(hours: 10)),
      );
      expect(sleeps.single.data.date, DateTime(2026, 12, 11));
    });

    test('a strap worn day and night gives every night in the record', () {
      final first = night(bedLocal); // the night of the 10th to the 11th
      final dayStart = first.last.timestamp.add(const Duration(seconds: 1));
      final second = bedLocal.add(const Duration(days: 1));
      final records = [
        ...first,
        ...moving(dayStart, second.difference(dayStart)),
        ...night(second), // the night of the 11th to the 12th
      ];
      final sleeps = ownoopSleep(
        records,
        now: second.add(const Duration(days: 1)),
      );
      expect(sleeps.map((s) => s.data.date), [
        DateTime(2026, 12, 11),
        DateTime(2026, 12, 12),
      ]);
      for (final s in sleeps) {
        expect(s.data.totalSleep.inHours, greaterThanOrEqualTo(3));
      }
    });

    test('a 40-minute still spell at midday is not a night', () {
      final noon = DateTime(2026, 12, 11, 11, 30);
      final r = math.Random(5);
      final desk = [
        ...moving(
          noon.subtract(const Duration(hours: 2)),
          const Duration(hours: 2),
        ),
        for (var s = 0; s < 40 * 60; s++)
          OwnoopSensorRecord(
            timestamp: noon.add(Duration(seconds: s)),
            heartRate: 58 + r.nextInt(4),
            rrMs: const [1000],
            gravity: [.01 * r.nextDouble(), .01 * r.nextDouble(), 1],
            sleepState: 2,
          ),
        ...moving(
          noon.add(const Duration(minutes: 40)),
          const Duration(hours: 2),
        ),
      ];
      expect(
        ownoopSleep(desk, now: noon.add(const Duration(hours: 6))),
        isEmpty,
      );
    });

    test(
      'a strap with no sleep state (the 4.0) is staged from its movement',
      () {
        final noState = [
          for (final r in night(bedLocal))
            OwnoopSensorRecord(
              timestamp: r.timestamp,
              heartRate: r.heartRate,
              rrMs: r.rrMs,
              gravity: r.gravity,
            ),
        ];
        final sleeps = ownoopSleep(
          noState,
          now: bedLocal.add(const Duration(hours: 10)),
        );
        expect(sleeps, hasLength(1));
        expect(sleeps.single.data.totalSleep.inHours, greaterThanOrEqualTo(3));
        expect(sleeps.single.data.date, DateTime(2026, 12, 11));
      },
    );

    test('a night is final once the wrist moves again after it', () {
      final records = night(bedLocal);
      // Now is the moment of the last record: no 30 minutes have passed, but
      // ten minutes of waking movement follow the night.
      final sleeps = ownoopSleep(records, now: records.last.timestamp);
      expect(sleeps, hasLength(1));
    });

    test('a night that has just ended, with no movement after it, waits', () {
      final records = night(bedLocal)
          .where(
            (r) => r.timestamp.isBefore(
              bedLocal.add(const Duration(hours: 7, minutes: 10)),
            ),
          )
          .toList();
      expect(ownoopSleep(records, now: records.last.timestamp), isEmpty);
    });
  });
}
