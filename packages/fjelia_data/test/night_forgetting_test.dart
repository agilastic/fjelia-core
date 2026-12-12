import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:test/test.dart';

/// A device's night can be taken back (it was found not to be a night), and
/// the summary then follows the devices that still have one.
void main() {
  var order = ['whoop', 'garmin_api'];
  AppDatabase make() => AppDatabase(
    NativeDatabase.memory(),
    metricPriorityReader: (_) async => order,
  );
  final day = DateTime(2026, 12, 12);

  setUp(() => order = ['whoop', 'garmin_api']);

  Future<void> seedNights(AppDatabase db) async {
    await db.upsertHrv(
      HrvRecordsCompanion(
        date: Value(day),
        hrvLastNight: const Value(38),
        restingHeartRate: const Value(49),
        source: const Value('garmin_api'),
      ),
    );
    // Ownoop: a resting heart rate only (its HRV had no clean stretch).
    await db.upsertHrv(
      HrvRecordsCompanion(
        date: Value(day),
        restingHeartRate: const Value(57),
        source: const Value('whoop'),
      ),
    );
  }

  group('a resting heart rate whose night is gone', () {
    test('goes, and the next device takes its place', () async {
      final db = make();
      addTearDown(db.close);
      await seedNights(db);
      var origins = await db.getMetricOrigins('hrv_records', day);
      expect(origins['resting_heart_rate']?.source, 'whoop');
      expect((await db.getHrvForDate(day))!.restingHeartRate, 57);

      await db.deleteHrvNightSource(day, 'whoop');
      await db.reapplyHrvNightPriority();

      origins = await db.getMetricOrigins('hrv_records', day);
      expect(origins['resting_heart_rate']?.source, 'garmin_api');
      final row = await db.getHrvForDate(day);
      expect(row!.restingHeartRate, 49);
      // What Garmin alone measured is as it was.
      expect(row.hrvLastNight, 38);
      expect(origins['hrv_last_night']?.source, 'garmin_api');
    });

    test('with no device left the value is empty, not stale', () async {
      final db = make();
      addTearDown(db.close);
      await db.upsertHrv(
        HrvRecordsCompanion(
          date: Value(day),
          restingHeartRate: const Value(57),
          source: const Value('whoop'),
        ),
      );
      await db.deleteHrvNightSource(day, 'whoop');
      await db.reapplyHrvNightPriority();
      expect((await db.getHrvForDate(day))!.restingHeartRate, isNull);
      expect(
        (await db.getMetricOrigins('hrv_records', day))['resting_heart_rate'],
        isNull,
      );
    });

    test('a value kept by hand is not taken for a gone night', () async {
      final db = make();
      addTearDown(db.close);
      await db.upsertHrv(
        HrvRecordsCompanion(
          date: Value(day),
          restingHeartRate: const Value(60),
          source: const Value('manual'),
        ),
      );
      await db.reapplyHrvNightPriority();
      expect((await db.getHrvForDate(day))!.restingHeartRate, 60);
    });

    test('every night that is still there is left as it is', () async {
      final db = make();
      addTearDown(db.close);
      await seedNights(db);
      await db.reapplyHrvNightPriority();
      expect((await db.getHrvForDate(day))!.restingHeartRate, 57);
      expect(
        (await db.getMetricOrigins(
          'hrv_records',
          day,
        ))['resting_heart_rate']?.source,
        'whoop',
      );
    });
  });

  group('a device\'s sleep night', () {
    Future<void> sleep(
      AppDatabase db,
      String source, {
      int minutes = 420,
      double? hrv,
    }) => db.upsertSleep(
      SleepRecordsCompanion(
        date: Value(day),
        totalSleepSeconds: Value(minutes * 60),
        deepSleepSeconds: const Value(0),
        remSleepSeconds: Value(60 * 60),
        lightSleepSeconds: Value((minutes - 60) * 60),
        awakeSleepSeconds: const Value(0),
        sleepStart: Value(day.subtract(const Duration(hours: 1))),
        sleepEnd: Value(day.add(const Duration(hours: 6))),
        phasesJson: const Value('[]'),
        avgOvernightHrv: Value(hrv),
        source: Value(source),
      ),
    );

    test('can be taken out; the row goes when nothing else is on it', () async {
      final db = make();
      addTearDown(db.close);
      await sleep(db, 'whoop');
      expect(await db.clearSleepNightFrom(day, 'whoop'), isTrue);
      expect(await db.getSleepForDate(day), isNull);
      expect(await db.getMetricOrigins('sleep_records', day), isEmpty);
    });

    test('is left alone when the night is another device\'s', () async {
      final db = make();
      addTearDown(db.close);
      await sleep(db, 'garmin_api');
      expect(await db.clearSleepNightFrom(day, 'whoop'), isFalse);
      expect((await db.getSleepForDate(day))!.totalSleepSeconds, 420 * 60);
    });

    test('keeps what another device wrote on the same day', () async {
      final db = make();
      addTearDown(db.close);
      await sleep(db, 'garmin_api', hrv: 41);
      await sleep(db, 'whoop', minutes: 440);
      expect((await db.getSleepForDate(day))!.totalSleepSeconds, 440 * 60);

      expect(await db.clearSleepNightFrom(day, 'whoop'), isTrue);
      final row = (await db.getSleepForDate(day))!;
      // The night is empty, so any device may write it again…
      expect(row.totalSleepSeconds, 0);
      expect(row.phasesJson, isNull);
      // …and Garmin's own figure stays.
      expect(row.avgOvernightHrv, 41);
      expect(row.source, 'garmin_api');
      await sleep(db, 'garmin_api');
      expect((await db.getSleepForDate(day))!.totalSleepSeconds, 420 * 60);
    });
  });
}
