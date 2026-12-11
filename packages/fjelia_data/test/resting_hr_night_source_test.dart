import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fjelia_core/services/source_priority.dart';
import 'package:fjelia_data/database.dart';
import 'package:test/test.dart';

void main() {
  test('a night can store a resting heart rate without any HRV', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    // rmssd is nullable since schema 80/81: a resting-HR-only row is valid.
    await db.saveRestingHrNight(DateTime.utc(2026, 12, 10), 'whoop', 45);
    final rhr = await db.getRestingHrNightsBySource(400);
    expect(rhr.single.source, 'whoop');
    expect(rhr.single.restingHr, 45);
    expect(rhr.single.rmssd, isNull);
    // It does not appear among HRV nights (no rmssd).
    expect(await db.getHrvNightsBySource(400), isEmpty);

    // Saving HRV for the same night and source keeps the resting HR.
    await db.saveHrvNight(DateTime.utc(2026, 12, 10), 'whoop', 40);
    final merged = (await db.getRestingHrNightsBySource(400)).single;
    expect(merged.restingHr, 45);
    expect(merged.rmssd, 40);
  });

  group('reapplyHrvNightPriority', () {
    // A priority the test controls, newest first wins by index.
    var order = ['garmin_api', 'whoop'];
    AppDatabase make() => AppDatabase(
      NativeDatabase.memory(),
      metricPriorityReader: (_) async => order,
    );

    test(
      're-picks the HRV and resting-HR winner by the current order',
      () async {
        order = ['garmin_api', 'whoop'];
        final db = make();
        addTearDown(db.close);
        final day = DateTime(2026, 12, 10);
        await db.upsertHrv(
          HrvRecordsCompanion(
            date: Value(day),
            hrvLastNight: const Value(50),
            restingHeartRate: const Value(52),
            source: const Value('garmin_api'),
          ),
        );
        await db.upsertHrv(
          HrvRecordsCompanion(
            date: Value(day),
            hrvLastNight: const Value(60),
            restingHeartRate: const Value(45),
            source: const Value('whoop'),
          ),
        );
        // Garmin leads the order, so it wins both metrics.
        var origins = await db.getMetricOrigins('hrv_records', day);
        expect(origins['hrv_last_night']?.source, 'garmin_api');
        expect(origins['resting_heart_rate']?.source, 'garmin_api');
        var row = await db.getHrvForDate(day);
        expect(row!.hrvLastNight, 50);
        expect(row.restingHeartRate, 52);

        // Promote Ownoop and re-pick.
        order = ['whoop', 'garmin_api'];
        final touched = await db.reapplyHrvNightPriority();
        expect(touched, 1);
        origins = await db.getMetricOrigins('hrv_records', day);
        expect(origins['hrv_last_night']?.source, 'whoop');
        expect(origins['resting_heart_rate']?.source, 'whoop');
        row = await db.getHrvForDate(day);
        expect(row!.hrvLastNight, 60);
        expect(row.restingHeartRate, 45);
      },
    );

    test('a night with a single source keeps that source', () async {
      order = ['garmin_api', 'whoop'];
      final db = make();
      addTearDown(db.close);
      final day = DateTime(2026, 12, 9);
      await db.upsertHrv(
        HrvRecordsCompanion(
          date: Value(day),
          restingHeartRate: const Value(48),
          source: const Value('whoop'),
        ),
      );
      order = ['whoop', 'garmin_api'];
      await db.reapplyHrvNightPriority();
      final origins = await db.getMetricOrigins('hrv_records', day);
      expect(origins['resting_heart_rate']?.source, 'whoop');
      expect((await db.getHrvForDate(day))!.restingHeartRate, 48);
    });

    test('counts the distinct nights it touched', () async {
      order = ['garmin_api', 'whoop'];
      final db = make();
      addTearDown(db.close);
      for (final d in [8, 9, 10]) {
        await db.saveRestingHrNight(DateTime.utc(2026, 12, d), 'whoop', 50);
      }
      // One night also has HRV from the same source: still one night.
      await db.saveHrvNight(DateTime.utc(2026, 12, 10), 'whoop', 42);
      expect(await db.reapplyHrvNightPriority(), 3);
    });
  });
}
