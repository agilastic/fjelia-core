import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:test/test.dart';

/// Blood pressure readings name their provider and whether Fjelia worked
/// them out, like every device night.
void main() {
  final at = DateTime(2026, 12, 12, 8);

  BpMeasurementsCompanion reading(int minute, String type, {String? source}) =>
      BpMeasurementsCompanion.insert(
        measuredAt: at.add(Duration(minutes: minute)),
        systolic: 120 + minute,
        diastolic: 70,
        heartRate: 60,
        measurementType: Value(type),
        source: Value.absentIfNull(source),
      );

  test('a reading without a provider gets the one its type names', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.insertBpMeasurements([
      reading(0, 'POD'),
      reading(1, 'OMRON'),
      reading(2, 'MANUAL'),
      reading(3, 'CUFF', source: 'hilo_ble'),
      BpMeasurementsCompanion.insert(
        measuredAt: at.add(const Duration(minutes: 4)),
        systolic: 130,
        diastolic: 80,
        heartRate: 61,
      ),
    ]);
    final rows = await (db.select(
      db.bpMeasurements,
    )..orderBy([(t) => OrderingTerm.asc(t.measuredAt)])).get();
    expect(rows.map((r) => r.source), [
      'aktiia',
      'omron',
      'manual',
      'hilo_ble',
      'aktiia',
    ]);
    expect(rows.every((r) => r.kind == 'measured'), isTrue);
  });

  test('migration to 84 names the provider of every stored reading', () async {
    final dir = Directory.systemTemp.createTempSync('bp_source');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/app.db');
    var db = AppDatabase(NativeDatabase(file));
    final t = at.millisecondsSinceEpoch ~/ 1000;
    await db.customStatement('ALTER TABLE bp_measurements DROP COLUMN source');
    await db.customStatement('ALTER TABLE bp_measurements DROP COLUMN kind');
    for (final (i, type) in [
      'POD',
      'OFFLINE',
      'BLE_STANDARD',
      'REPORT',
    ].indexed) {
      await db.customStatement(
        'INSERT INTO bp_measurements (measured_at, systolic, diastolic, '
        'heart_rate, measurement_type) VALUES (?, 120, 70, 60, ?)',
        [t + i * 60, type],
      );
    }
    await db.customStatement('PRAGMA user_version = 83');
    await db.close();

    db = AppDatabase(NativeDatabase(file));
    addTearDown(db.close);
    final rows = await (db.select(
      db.bpMeasurements,
    )..orderBy([(t) => OrderingTerm.asc(t.measuredAt)])).get();
    expect(rows.map((r) => (r.source, r.kind)), [
      ('aktiia', 'measured'),
      ('hilo_ble', 'derived'),
      ('ble_bp_monitor', 'measured'),
      ('aktiia', 'measured'),
    ]);
  });
}
