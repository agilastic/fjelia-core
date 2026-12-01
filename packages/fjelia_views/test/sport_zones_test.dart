import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  test(
    'each sport with its own zones, power from FTP, pace from LT2',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db
          .into(db.hrZoneDefinitions)
          .insert(
            HrZoneDefinitionsCompanion.insert(
              sport: 'running',
              floorsJson: '[120,140,155,168,180]',
              method: 'lt2',
              source: 'test',
              effectiveFrom: DateTime(2026, 10, 1),
            ),
          );
      await db
          .into(db.thresholdRecords)
          .insert(
            ThresholdRecordsCompanion.insert(
              date: DateTime(2026, 11, 1),
              activityId: 'a',
              source: 'test',
              ftpWatts: const Value(300),
              lt2PaceSec: const Value(270),
            ),
          );
      final [run, ride, swim] = await loadSportZones(
        db,
        at: DateTime(2026, 12, 1),
      );
      expect(run.heartRate.first, (zone: 1, low: 120.0, high: 139.0));
      expect(run.heartRate.last.high, isNull);
      expect(run.ownZones, isTrue);
      expect(run.pace[3].low, (270 / 0.89).roundToDouble());
      // The ride's zones come from running, 5 beats lower.
      expect(ride.heartRate.first.low, 115);
      expect(ride.ownZones, isFalse);
      expect(ride.power[1], (zone: 2, low: 168.0, high: 225.0));
      expect(swim.heartRate.first.low, 110);
      expect(swim.power, isEmpty);
    },
  );
}
