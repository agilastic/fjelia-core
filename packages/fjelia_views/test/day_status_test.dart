import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_core/services/training_load.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  final today = DateTime(2026, 12, 14);

  test('Today carries the phone\'s rings: sleep score, energy, load', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db
        .into(db.sleepRecords)
        .insert(
          SleepRecordsCompanion.insert(
            date: today,
            totalSleepSeconds: 7 * 3600,
            deepSleepSeconds: 5400,
            remSleepSeconds: 5400,
            lightSleepSeconds: 14400,
            awakeSleepSeconds: 1200,
          ),
        );
    await db
        .into(db.hrvRecords)
        .insert(
          HrvRecordsCompanion.insert(
            date: today,
            hrvLastNight: const Value(45),
            restingHeartRate: const Value(48),
            computedEnergie: const Value(84),
          ),
        );
    await db
        .into(db.activityRecords)
        .insert(
          ActivityRecordsCompanion.insert(
            activityId: 'run',
            name: 'Run',
            type: 'running',
            startDate: today.add(const Duration(hours: 7)),
            durationSeconds: 3000,
            trainingLoad: const Value(60),
          ),
        );

    final view = await loadToday(db, now: today.add(const Duration(hours: 9)));
    final status = view.status!;
    // The same numbers as the shared day scores the phone shows.
    final scores = await loadDayScores(db, today, age: 30, today: today);
    expect(status.sleep, scores.sleep!.score.toDouble());
    expect(status.sleep, inInclusiveRange(1, 100));
    expect(status.energy, 84);
    expect(status.load, scores.strain.score);
    expect(status.load, greaterThan(0));
    expect(
      status.loadScale,
      trainingLoadScale(status.load, view.load.optimalHigh),
    );
  });

  test('without a night: no sleep, no energy; the load is 0', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final status = (await loadToday(db, now: today)).status!;
    expect(status.sleep, isNull);
    expect(status.energy, isNull);
    expect(status.load, 0);
  });
}
