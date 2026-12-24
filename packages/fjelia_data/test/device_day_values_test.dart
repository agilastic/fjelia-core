import 'package:drift/drift.dart' hide isNull, isNotNull;

import 'dart:io';

import 'package:drift/native.dart';
import 'package:fjelia_core/models/heart_rate.dart';
import 'package:fjelia_core/services/wear_timeline.dart';
import 'package:fjelia_data/database.dart';
import 'package:test/test.dart';

/// Each device keeps its own values of a day; the day shows, per metric, the
/// highest-ranked device's, and a change of the priority loses nothing.
void main() {
  final day = DateTime(2026, 12, 11);
  var order = <String>[];
  late AppDatabase db;
  setUp(
    () => db = AppDatabase(
      NativeDatabase.memory(),
      metricPriorityReader: (_) async => order,
    ),
  );
  tearDown(() => db.close());

  Future<void> garmin() => db.upsertWellness(
    WellnessRecordsCompanion(
      date: Value(day),
      steps: const Value(16235),
      activeCalories: const Value(640),
      source: const Value('garmin_api'),
    ),
  );
  Future<void> strap() => db
      .saveDeviceDay(day, 'whoop', {'steps': 18160})
      .then((_) => db.deriveWellnessDay(day));

  Future<WellnessRecord> stored() async => (await db.getWellnessForDate(day))!;

  Future<void> coros(int steps) => db
      .saveDeviceDay(day, 'coros', {'steps': steps.toDouble()})
      .then((_) => db.deriveWellnessDay(day));
  Future<String?> stepsSource() async =>
      (await db.getMetricOrigins('wellness_records', day))['steps']?.source;

  test('heart rate is stored even when the day cannot be picked (the device '
      'order unreadable while the phone is locked)', () async {
    order = ['whoop'];
    await db.close();
    var locked = false;
    db = AppDatabase(
      NativeDatabase.memory(),
      metricPriorityReader: (_) async =>
          locked ? throw StateError('locked') : order,
    );
    await strap();
    locked = true;
    // A strap's chunk is acknowledged only when this completes.
    await db.saveHeartRateSamples([
      TimedHeartRate(DateTime(2026, 12, 11, 3), 48, 'whoop'),
    ]);
    expect(await db.select(db.heartRateSamples).get(), hasLength(1));
    expect((await stored()).steps, 18160);
  });

  test('the higher-ranked device wins each metric, in either order', () async {
    order = ['coros', 'garmin_api'];
    await coros(18160);
    await garmin();
    var r = await stored();
    // Coros has steps only: calories from Garmin.
    expect((r.steps, r.activeCalories), (18160, 640));
    expect(await stepsSource(), 'coros');

    await db.close();
    db = AppDatabase(
      NativeDatabase.memory(),
      metricPriorityReader: (_) async => order,
    );
    await garmin();
    await coros(18160);
    r = await stored();
    expect((r.steps, r.activeCalories), (18160, 640));
  });

  test('switching the priority brings the other device back', () async {
    Future<void> calories(String source, double kcal) => db
        .saveDeviceDay(day, source, {'active_calories': kcal})
        .then((_) => db.deriveWellnessDay(day));
    order = ['coros', 'garmin_api'];
    await calories('garmin_api', 640);
    await calories('coros', 710);
    expect((await stored()).activeCalories, 710);
    order = ['garmin_api', 'coros'];
    expect(await db.reapplyDayPriority(), 1);
    expect((await stored()).activeCalories, 640);
    order = ['coros', 'garmin_api'];
    await db.reapplyDayPriority();
    expect((await stored()).activeCalories, 710);
  });

  test('the strap\'s steps count like a device\'s: the most steps win, '
      'whatever the priority', () async {
    order = ['garmin_api', 'whoop'];
    await strap();
    expect((await stored()).steps, 18160);
    await garmin();
    // A watch worn for part of the day counts that part only.
    expect((await stored()).steps, 18160);
    expect(await stepsSource(), 'whoop');
    await strap();
    expect((await stored()).steps, 18160);
    // Both kept, each on its own.
    final kept = {
      for (final r in await db.select(db.deviceDayValues).get())
        if (r.metric == 'steps') r.source: r.value,
    };
    expect(kept, {'whoop': 18160, 'garmin_api': 16235});
  });

  test('a device with fewer steps gives way to one with more', () async {
    order = ['coros', 'garmin_api'];
    await garmin();
    await coros(7);
    expect((await stored()).steps, 16235);
    await coros(4200);
    expect((await stored()).steps, 16235);
    await coros(17000);
    expect((await stored()).steps, 17000);
  });

  test('under 1,000 on every device: the most', () async {
    order = ['coros', 'whoop'];
    await coros(120);
    await db.saveDeviceDay(day, 'whoop', {'steps': 640});
    await db.deriveWellnessDay(day);
    expect((await stored()).steps, 640);
  });

  test('a value entered by hand stays', () async {
    order = ['whoop', 'garmin_api'];
    await db.upsertWellness(
      WellnessRecordsCompanion(
        date: Value(day),
        steps: const Value(9000),
        source: const Value('manual'),
      ),
    );
    await strap();
    expect((await stored()).steps, 9000);
  });

  test(
    'a higher-ranked value stored before devices kept their own stays',
    () async {
      order = ['garmin_api', 'whoop'];
      // As written before schema 86: the merged row only.
      await db
          .into(db.wellnessRecords)
          .insert(
            WellnessRecordsCompanion.insert(
              date: day,
              steps: const Value(16235),
              source: const Value('garmin_api'),
            ),
          );
      await db
          .into(db.summaryMetricOrigins)
          .insert(
            SummaryMetricOriginsCompanion.insert(
              summaryTable: 'wellness_records',
              date: day,
              metric: 'steps',
              source: 'garmin_api',
              quality: 'observed',
              updatedAt: DateTime(2026, 12, 12),
            ),
          );
      // Steps: the most win, also against a value stored before.
      await strap();
      expect((await stored()).steps, 18160);
      // Other metrics: the stored measured value stays against an estimate.
      await db
          .into(db.summaryMetricOrigins)
          .insertOnConflictUpdate(
            SummaryMetricOriginsCompanion.insert(
              summaryTable: 'wellness_records',
              date: day,
              metric: 'active_calories',
              source: 'garmin_api',
              quality: 'observed',
              updatedAt: DateTime(2026, 12, 12),
            ),
          );
      await db.customStatement(
        'UPDATE wellness_records SET active_calories = 640',
      );
      await db.saveDeviceDay(day, 'whoop', {'active_calories': 900});
      order = ['whoop', 'garmin_api'];
      await db.reapplyDayPriority();
      expect((await stored()).activeCalories, 640);
    },
  );

  test(
    'days picked under the old rule are picked again once, on opening',
    () async {
      order = ['whoop', 'garmin_api'];
      final dir = Directory.systemTemp.createTempSync('day_pick');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/db.sqlite');
      AppDatabase open() => AppDatabase(
        NativeDatabase(file),
        metricPriorityReader: (_) async => order,
      );
      var fileDb = open();
      await fileDb.saveDeviceDay(day, 'garmin_api', {'steps': 5142});
      await fileDb.saveDeviceDay(day, 'whoop', {'steps': 7});
      // As the old rule left it: the strap's 7 steps on the day.
      await fileDb
          .into(fileDb.wellnessRecords)
          .insert(
            WellnessRecordsCompanion.insert(date: day, steps: const Value(7)),
          );
      await fileDb
          .into(fileDb.summaryMetricOrigins)
          .insertOnConflictUpdate(
            SummaryMetricOriginsCompanion.insert(
              summaryTable: 'wellness_records',
              date: day,
              metric: 'steps',
              source: 'whoop',
              quality: 'derived',
              updatedAt: DateTime(2026, 12, 18),
            ),
          );
      await fileDb.customStatement(
        "DELETE FROM derivation_marks WHERE derivation = 'day_pick'",
      );
      await fileDb.close();

      fileDb = open();
      expect((await fileDb.getWellnessForDate(day))!.steps, 5142);
      expect(
        (await fileDb.derivationMark('fjelia', 'day_pick'))?.algoVersion,
        AppDatabase.dayPickVersion,
      );
      await fileDb.close();
    },
  );

  test('the strap\'s steps are marked as worked out by Fjelia', () async {
    await strap();
    final [row] = await db.select(db.deviceDayValues).get();
    expect((row.source, row.metric, row.kind), ('whoop', 'steps', 'derived'));
  });

  test('steps of a band worn all day and a watch worn for a run: each slot '
      'from the device worn in it', () async {
    order = ['garmin_api', 'whoop'];
    // The band: 100 a slot, 1,600 in the three slots of the run.
    await db.saveDeviceDay(day, 'whoop', {
      'steps': 14100,
      for (var s = 0; s < wearSlotsPerDay; s++)
        stepsSlotMetric(s): s >= 68 && s < 71 ? 1600 : 100,
    });
    // The watch: a day total, worn from 17:00 to 17:45.
    await db.saveDeviceDay(day, 'garmin_api', {'steps': 5100});
    await db.saveHeartRateSamples([
      for (var m = 0; m < 24 * 60; m += 5)
        TimedHeartRate(day.add(Duration(minutes: m)), 60 + m % 7 * 3, 'whoop'),
      for (var m = 0; m < 45; m += 2)
        TimedHeartRate(
          day.add(Duration(hours: 17, minutes: m)),
          140 + m % 5 * 3,
          'garmin_api',
        ),
    ]);
    expect((await stored()).steps, 93 * 100 + 3 * 1700);
    expect(await stepsSource(), 'whoop');
  });
}
