import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:test/test.dart';

void main() {
  test('old weather goes unless a workout or its heat needs it', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    Future<void> weather(String key, DateTime at) => db.upsertWeatherSnapshot(
      WeatherSnapshotRecordsCompanion.insert(
        cacheKey: key,
        source: 'Bright Sky (DWD)',
        observedAt: at,
        latitude: 52.3,
        longitude: 9.8,
        temperatureC: 20,
        humidityPct: 60,
        wetBulbC: 15,
        rawJson: '{}',
      ),
    );
    final old = DateTime(2026, 6, 1, 10);
    await weather('plain', old);
    await weather('heat', old.add(const Duration(hours: 5)));
    await weather('during-run', old.add(const Duration(days: 1)));
    await weather('recent', DateTime(2026, 12, 10, 10));
    await db
        .into(db.heatWorkoutContexts)
        .insert(
          HeatWorkoutContextsCompanion.insert(
            activityId: 'x',
            activityStart: old,
            weatherCacheKey: const Value('heat'),
            source: 'test',
            isOutdoor: true,
            qualifies: false,
            durationMinutes: 60,
            scoreBefore: 0,
            scoreAfter: 0,
          ),
        );
    await db
        .into(db.activityRecords)
        .insert(
          ActivityRecordsCompanion.insert(
            activityId: 'run',
            name: 'Run',
            type: 'running',
            startDate: old.add(const Duration(days: 1, minutes: -30)),
            durationSeconds: 3600,
          ),
        );
    expect(await db.forgetWeatherSnapshots(before: DateTime(2026, 11, 14)), 1);
    final left = {
      for (final r in await db.select(db.weatherSnapshotRecords).get())
        r.cacheKey,
    };
    expect(left, {'heat', 'during-run', 'recent'});
  });
}
