import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('bp_time'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('version 78 reads stored Aktiia times as local wall clock', () async {
    final file = File('${dir.path}/app.db');
    // A cloud reading shown as 16:35 in the Hilo app, stored by version 77
    // as 16:35 UTC; the same reading from a Hilo report at local 16:35; and
    // a cuff reading of this phone, which was right all along.
    final wrong = DateTime.utc(2026, 12, 3, 16, 35);
    final right = DateTime(2026, 12, 3, 16, 35);
    final cuff = DateTime(2026, 12, 3, 9, 10);
    var db = AppDatabase(NativeDatabase(file));
    await db.batch(
      (b) => b.insertAll(db.bpMeasurements, [
        BpMeasurementsCompanion.insert(
          measuredAt: wrong,
          timezone: const Value('CET'),
          systolic: 137,
          diastolic: 76,
          heartRate: 58,
        ),
        BpMeasurementsCompanion.insert(
          measuredAt: right,
          systolic: 137,
          diastolic: 76,
          heartRate: 58,
          measurementType: const Value('REPORT'),
        ),
        BpMeasurementsCompanion.insert(
          measuredAt: cuff,
          systolic: 131,
          diastolic: 82,
          heartRate: 64,
          measurementType: const Value('CUFF'),
        ),
      ]),
    );
    // As if the file was last opened by version 77.
    await db.customStatement('PRAGMA user_version = 77');
    await db.close();

    db = AppDatabase(NativeDatabase(file));
    final rows = await (db.select(
      db.bpMeasurements,
    )..orderBy([(r) => OrderingTerm.asc(r.id)])).get();
    await db.close();
    expect(rows, hasLength(2));
    expect(rows.first.timezone, 'CET');
    expect(rows.first.measuredAt, right);
    expect(rows.last.measuredAt, cuff);
  });
}
