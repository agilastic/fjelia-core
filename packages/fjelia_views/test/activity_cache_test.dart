import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  late AppDatabase db;
  final now = DateTime(2026, 11, 25, 9);
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  String watts(DateTime start, int seconds, int w) => jsonEncode([
    for (var i = 0; i <= seconds; i++)
      {
        't': start.toUtc().millisecondsSinceEpoch + i * 1000,
        'w': w,
        'hr': 140,
        'd': i * (w == 215 ? 8 : 10),
      },
  ]);

  Future<void> ride(String id, DateTime start, int w) => db
      .into(db.activityRecords)
      .insert(
        ActivityRecordsCompanion.insert(
          activityId: id,
          name: 'Ride',
          type: 'cycling',
          startDate: start,
          durationSeconds: 1800,
          distanceMeters: Value(1800.0 * (w == 215 ? 8 : 10)),
          avgWatts: Value(w.toDouble()),
          trainingLoad: const Value(40),
          metricsJson: Value(watts(start, 1800, w)),
        ),
      );

  test(
    'same ID versus different ID control in three athlete databases',
    () async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      final original = db;
      Future<List<num?>> read(String id, int w) async {
        await ride(id, now, w);
        final watts = (await loadPowerCurve(db, now: now)).current[1200];
        final record = (await loadSportStats(
          db,
          now,
        ))[StatsSport.ride]!.efforts.first.allTime;
        final efficiency = (await loadTrend(
          db,
          TrendMetric.efficiencyFactor,
          from: DateTime(2026, 11, 1),
          to: DateTime(2026, 11, 30),
        )).single.value;
        return [watts, record, efficiency];
      }

      final first = await read('same', 215);
      db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final second = await read('same', 305);
      db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final control = await read('different', 305);
      db = original;
      expect(first, [215, 1250, closeTo(215 / 140, 0.001)]);
      expect(control, [305, 1000, closeTo(305 / 140, 0.001)]);
      expect(second, control);
      await db
          .update(db.activityRecords)
          .write(
            ActivityRecordsCompanion(
              metricsJson: Value(watts(now, 1800, 305)),
              avgWatts: const Value(305.0),
            ),
          );
      expect((await loadPowerCurve(db, now: now)).current[1200], 305);
      expect(
        (await loadSportStats(db, now))[StatsSport.ride]!.efforts.first.allTime,
        1000,
      );
      expect(
        (await loadTrend(
          db,
          TrendMetric.efficiencyFactor,
          from: DateTime(2026, 11, 1),
          to: DateTime(2026, 11, 30),
        )).single.value,
        closeTo(305 / 140, 0.001),
      );
    },
  );
}
