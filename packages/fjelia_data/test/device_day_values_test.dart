import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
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

  test('the higher-ranked device wins each metric, in either order', () async {
    order = ['whoop', 'garmin_api'];
    await strap();
    await garmin();
    var r = await stored();
    // The strap has steps only: calories from Garmin.
    expect((r.steps, r.activeCalories), (18160, 640));
    expect(
      (await db.getMetricOrigins('wellness_records', day))['steps']?.source,
      'whoop',
    );

    await db.close();
    db = AppDatabase(
      NativeDatabase.memory(),
      metricPriorityReader: (_) async => order,
    );
    await garmin();
    await strap();
    r = await stored();
    expect((r.steps, r.activeCalories), (18160, 640));
  });

  test('switching the priority brings the other device back', () async {
    order = ['whoop', 'garmin_api'];
    await garmin();
    await strap();
    expect((await stored()).steps, 18160);
    order = ['garmin_api', 'whoop'];
    expect(await db.reapplyDayPriority(), 1);
    expect((await stored()).steps, 16235);
    order = ['whoop', 'garmin_api'];
    await db.reapplyDayPriority();
    expect((await stored()).steps, 18160);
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
      await strap();
      expect((await stored()).steps, 16235);
      order = ['whoop', 'garmin_api'];
      await db.reapplyDayPriority();
      expect((await stored()).steps, 18160);
    },
  );

  test('the strap\'s steps are marked as worked out by Fjelia', () async {
    await strap();
    final [row] = await db.select(db.deviceDayValues).get();
    expect((row.source, row.metric, row.kind), ('whoop', 'steps', 'derived'));
  });
}
