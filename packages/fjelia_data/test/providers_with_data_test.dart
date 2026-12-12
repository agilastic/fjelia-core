import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:test/test.dart';

void main() {
  test('lists every provider with data, once, by its key', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    expect(await db.providersWithData(), isEmpty);
    final day = DateTime(2026, 12, 12);
    await db.upsertHrv(
      HrvRecordsCompanion(
        date: Value(day),
        hrvLastNight: const Value(38),
        source: const Value('garmin_api'),
      ),
    );
    await db.saveDeviceNight(day, 'whoop', {'hrv_last_night': 60});
    await db.saveDeviceNight(day, 'ownoop', {'resting_heart_rate': 45});
    await db.insertBpMeasurements([
      BpMeasurementsCompanion.insert(
        measuredAt: day,
        systolic: 120,
        diastolic: 70,
        heartRate: 60,
        measurementType: const Value('OMRON'),
      ),
    ]);
    await db.upsertHrv(
      HrvRecordsCompanion(date: Value(day), computedEnergie: const Value(50)),
      metricSources: const {'computed_energie': 'computed'},
    );
    expect(await db.providersWithData(), {'garmin', 'ownoop', 'omron'});
  });
}
