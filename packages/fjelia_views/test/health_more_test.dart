import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());
  final now = DateTime(2026, 11, 29, 15);
  final today = DateTime(2026, 11, 29);

  test('energy: the newest day with a curve, as stored', () async {
    int at(int hour) => DateTime(2026, 11, 29, hour).millisecondsSinceEpoch;
    await db
        .into(db.wellnessRecords)
        .insert(
          WellnessRecordsCompanion.insert(
            date: today,
            bodyBatteryJson: Value(
              jsonEncode([
                [at(12), 55],
                [at(6), 80],
                [at(14), 140], // not a level: left out
              ]),
            ),
            bodyBatteryCharged: const Value(60),
            bodyBatteryDrained: const Value(35),
          ),
        );
    final e = (await loadHealth(db, now: now)).energy!;
    expect(e.date, today);
    expect([for (final s in e.samples) s.$2], [80, 55]);
    expect(e.samples.first.$1.hour, 6);
    expect((e.current, e.charged, e.drained), (55, 60, 35));
  });

  test('body composition: the newest reading, every value', () async {
    Future<void> scale(DateTime at, double weight, {double? muscle}) => db
        .into(db.renphoRecords)
        .insert(
          RenphoRecordsCompanion.insert(
            measuredAt: at,
            weight: Value(weight),
            muscleMass: Value(muscle),
            bodyWater: const Value(58.2),
            visceralFat: const Value(6),
            bmr: const Value(1650),
            rawJson: '{}',
          ),
        );
    await scale(DateTime(2026, 11, 20), 72, muscle: 55);
    await scale(DateTime(2026, 11, 28, 7), 71.4, muscle: 55.6);
    final b = (await loadHealth(db, now: now)).body!;
    expect(b.at, DateTime(2026, 11, 28, 7));
    expect(
      (b.muscleMass, b.bodyWater, b.visceralFat, b.bmr),
      (55.6, 58.2, 6.0, 1650.0),
    );
    expect(b.protein, isNull, reason: 'not measured');
  });

  test(
    'blood pressure: by hour of day, and how far it falls at night',
    () async {
      Future<void> bp(DateTime at, int sys, int dia) => db
          .into(db.bpMeasurements)
          .insert(
            BpMeasurementsCompanion.insert(
              measuredAt: at,
              systolic: sys,
              diastolic: dia,
              heartRate: 60,
            ),
          );
      // Two days: 130 by day, 110 at night (15 % lower); one reading of
      // a day without night stays out of the dip.
      for (final d in [27, 28]) {
        await bp(DateTime(2026, 11, d, 9), 130, 80);
        await bp(DateTime(2026, 11, d, 2), 110, 70);
      }
      await bp(DateTime(2026, 11, 29, 9), 140, 90);
      final r = (await loadHealth(db, now: now)).rhythm!;
      expect(r.nightDip, closeTo(15.4, 0.1));
      expect(r.byHour.map((h) => h.$1), [2, 9]);
      final nine = r.byHour.last;
      expect(nine.$2, closeTo(133.3, 0.1));
      expect(nine.$3, closeTo(83.3, 0.1));
    },
  );

  test('blood pressure by day: the cloud\'s summary where it has one, '
      'else the offline estimates, else every reading', () async {
    Future<void> bp(DateTime at, int sys, int dia, String type) => db
        .into(db.bpMeasurements)
        .insert(
          BpMeasurementsCompanion.insert(
            measuredAt: at,
            systolic: sys,
            diastolic: dia,
            heartRate: 60,
            measurementType: Value(type),
          ),
        );
    await db
        .into(db.dailyBpSummaries)
        .insert(
          DailyBpSummariesCompanion.insert(
            date: DateTime(2026, 11, 27),
            avgSystolic: 121,
            avgDiastolic: 75,
            avgHeartRate: 60,
            maxSystolic: 130,
            minSystolic: 110,
            count: 40,
            rawJson: '{}',
          ),
        );
    await bp(DateTime(2026, 11, 27, 9), 150, 95, 'OFFLINE');
    // Offline beside Hilo's: the offline ones.
    await bp(DateTime(2026, 11, 28, 9), 130, 80, 'OFFLINE');
    await bp(DateTime(2026, 11, 28, 10), 126, 78, 'OFFLINE');
    await bp(DateTime(2026, 11, 28, 10), 140, 90, 'POD');
    // A day of the bracelet's readings only.
    await bp(DateTime(2026, 11, 29, 9), 118, 72, 'POD');
    final days = (await loadHealth(db, now: now)).bloodPressure;
    expect(
      [for (final d in days) (d.date.day, d.systolic, d.diastolic, d.count)],
      [(27, 121.0, 75.0, 40), (28, 128.0, 79.0, 2), (29, 118.0, 72.0, 1)],
    );
  });

  test('sleep: last night against the need, as the phone scores it', () async {
    await db
        .into(db.sleepRecords)
        .insert(
          SleepRecordsCompanion.insert(
            date: DateTime(2026, 11, 29),
            totalSleepSeconds: 7 * 3600,
            deepSleepSeconds: 3600,
            remSleepSeconds: 5400,
            lightSleepSeconds: 4 * 3600 + 1800,
            awakeSleepSeconds: 1200,
            sleepNeedSeconds: const Value(8 * 3600),
          ),
        );
    final s = (await loadHealth(db, now: now)).sleepNeed!;
    expect(s.slept, const Duration(hours: 7));
    expect(s.need, const Duration(hours: 8));
    expect(s.performance, 88);
    expect(s.score, greaterThan(0));
  });

  test('nothing measured: none of the four', () async {
    final h = await loadHealth(db, now: now);
    expect((h.energy, h.body, h.rhythm, h.sleepNeed), (null, null, null, null));
    expect(h.isEmpty, isTrue);
  });
}
