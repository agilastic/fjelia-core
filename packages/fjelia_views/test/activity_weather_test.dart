import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_core/models/garmin_data.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());
  final start = DateTime.utc(2026, 7, 1, 8);

  Future<void> reading(String key, int hour, double c) => db
      .into(db.weatherSnapshotRecords)
      .insert(
        WeatherSnapshotRecordsCompanion.insert(
          cacheKey: key,
          source: 'open-meteo',
          observedAt: start.add(Duration(hours: hour)),
          latitude: 52,
          longitude: 9,
          temperatureC: c,
          humidityPct: 50,
          wetBulbC: c - 5,
          rawJson: '{}',
        ),
      );

  Future<void> context({String? key}) => db
      .into(db.heatWorkoutContexts)
      .insert(
        HeatWorkoutContextsCompanion.insert(
          activityId: 'a',
          activityStart: start,
          source: 'garmin',
          isOutdoor: true,
          qualifies: true,
          durationMinutes: 150,
          temperatureC: const Value(24),
          scoreBefore: 10,
          scoreAfter: 22,
          weatherCacheKey: Value(key),
        ),
      );

  test('nothing looked up, nothing to show', () async {
    final w = await loadActivityWeather(db, 'a');
    expect(w.context, isNull);
    expect(w.air, isNull);
  });

  test('the readings during the activity give its range', () async {
    await reading('k0', 0, 24);
    await reading('k1', 1, 26);
    await reading('k2', 2, 28.5);
    await reading('later', 5, 31);
    await context(key: 'k0');
    final w = await loadActivityWeather(db, 'a');
    expect(w.readings, hasLength(3));
    expect(w.air, (low: 24.0, mean: 26.166666666666668, high: 28.5));
  });

  test(
    'on the computer, without the phone\'s cache: the start alone',
    () async {
      await context(key: 'k0');
      final w = await loadActivityWeather(db, 'a');
      expect(w.readings, isEmpty);
      expect(w.air, (low: 24.0, mean: 24.0, high: 24.0));
      expect(w.context!.scoreAfter - w.context!.scoreBefore, 12);
    },
  );

  test('the watch\'s own sensor: low, mean and high', () {
    final a = GarminActivity(
      id: 'a',
      name: 'A',
      type: 'running',
      startTime: start,
      duration: const Duration(minutes: 1),
      samples: [
        for (final t in const [20.0, 22.0, 27.0])
          ActivitySample(distanceMeters: 0, temperature: t),
      ],
    );
    expect(measuredTemperature(a), (low: 20.0, mean: 23.0, high: 27.0));
    expect(
      measuredTemperature(
        GarminActivity(
          id: 'b',
          name: 'B',
          type: 'running',
          startTime: start,
          duration: Duration.zero,
        ),
      ),
      isNull,
    );
  });
}
