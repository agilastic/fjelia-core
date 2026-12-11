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
    final sleeps = ownoopSleep(
      night(bed),
      // now is during the night: not settled, nothing recorded past the end.
      now: bed.add(const Duration(hours: 3)),
    );
    expect(sleeps, isEmpty);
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
}
