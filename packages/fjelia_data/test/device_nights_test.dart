import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:test/test.dart';

void main() {
  final day = DateTime(2026, 12, 12);
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<Map<String, HrvNightSource>> nights() async => {
    for (final n in await db.select(db.hrvNightSources).get()) n.source: n,
  };

  test(
    'each device keeps its whole night, whatever the order of writes',
    () async {
      // Garmin writes everything; the strap writes later with fewer values.
      await db.upsertHrv(
        HrvRecordsCompanion(
          date: Value(day),
          hrvLastNight: const Value(38),
          restingHeartRate: const Value(49),
          spo2: const Value(97),
          respirationRate: const Value(13.6),
          stressLevel: const Value(21),
          skinTempDelta: const Value(0.2),
          source: const Value('garmin_api'),
        ),
      );
      await db.upsertHrv(
        HrvRecordsCompanion(
          date: Value(day),
          hrvLastNight: const Value(60),
          restingHeartRate: const Value(45),
          skinTempDelta: const Value(-0.4),
          source: const Value('whoop'),
        ),
      );
      final all = await nights();
      final garmin = all['garmin_api']!;
      expect(
        [garmin.rmssd, garmin.restingHr, garmin.spo2, garmin.stressLevel],
        [38, 49, 97, 21],
      );
      expect(garmin.respirationRate, 13.6);
      expect(garmin.skinTempDelta, 0.2);
      expect(garmin.kind, 'measured');
      final strap = all['whoop']!;
      expect([strap.rmssd, strap.restingHr], [60, 45]);
      expect(strap.skinTempDelta, -0.4, reason: 'a negative shift is a value');
      expect(strap.spo2, isNull, reason: 'nothing is borrowed from Garmin');
      expect(strap.kind, 'derived');
    },
  );

  test(
    'a later write of one value leaves the rest of the device row',
    () async {
      await db.saveDeviceNight(day, 'fjelia_ecg', {'hrv_last_night': 36});
      await db.saveDeviceNight(day, 'fjelia_ecg', {'resting_heart_rate': 47});
      final row = (await nights())['fjelia_ecg']!;
      expect([row.rmssd, row.restingHr], [36, 47]);
      expect(row.kind, 'derived', reason: 'worked out from the H10 ECG');
    },
  );

  test('migration to 82 gives each device the values it reported', () async {
    final dir = Directory.systemTemp.createTempSync('device_nights');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/app.db');
    var old = AppDatabase(NativeDatabase(file));
    // The merged row of version 81: Garmin's SpO2 and stress, the strap's
    // resting heart rate, and the origin of each.
    // Written as version 81 left it: one merged row, origins per metric,
    // and the strap's resting heart rate in its night row.
    final t = day.millisecondsSinceEpoch ~/ 1000;
    await old.customStatement(
      'INSERT INTO hrv_records (date, spo2, stress_level, resting_heart_rate, '
      "source) VALUES (?, 97, 21, 45, 'mixed')",
      [t],
    );
    for (final (metric, source) in [
      ('spo2', 'garmin_api'),
      ('stress_level', 'garmin_api'),
      ('resting_heart_rate', 'whoop'),
    ]) {
      await old.customStatement(
        'INSERT INTO summary_metric_origins (summary_table, date, metric, '
        "source, quality, updated_at) VALUES ('hrv_records', ?, ?, ?, "
        "'observed', ?)",
        [t, metric, source, t],
      );
    }
    await old.saveRestingHrNight(day, 'whoop', 45);
    for (final column in [
      'spo2',
      'respiration_rate',
      'stress_level',
      'skin_temp_delta',
      'kind',
    ]) {
      await old.customStatement(
        'ALTER TABLE hrv_night_sources DROP COLUMN $column',
      );
    }
    await old.customStatement('PRAGMA user_version = 81');
    await old.close();

    old = AppDatabase(NativeDatabase(file));
    addTearDown(old.close);
    final all = {
      for (final n in await old.select(old.hrvNightSources).get()) n.source: n,
    };
    expect(all['garmin_api']?.spo2, 97);
    expect(all['garmin_api']?.stressLevel, 21);
    expect(all['garmin_api']?.kind, 'measured');
    expect(all['whoop']?.restingHr, 45);
    expect(all['whoop']?.kind, 'derived');
  });
}
