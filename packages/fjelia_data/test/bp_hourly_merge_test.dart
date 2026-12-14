import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:test/test.dart';

void main() {
  final at = DateTime(2026, 12, 1, 9);

  BpMeasurementsCompanion reading(int minute, int sys, {String type = 'POD'}) =>
      BpMeasurementsCompanion.insert(
        measuredAt: at.add(Duration(minutes: minute)),
        systolic: sys,
        diastolic: 80,
        heartRate: 60,
        measurementType: Value(type),
      );

  test('older readings: one weighted mean per device and hour; the cuff '
      'stays; a late copy is not taken again', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.insertBpMeasurements([
      reading(0, 120),
      reading(15, 124),
      reading(30, 128),
      reading(45, 132),
      reading(20, 140, type: 'CUFF'),
      // After the cutoff: stays as measured.
      reading(24 * 60, 150),
      reading(24 * 60 + 10, 152),
    ]);
    final cutoff = at.add(const Duration(hours: 12));
    expect(await db.mergeBpHours(before: cutoff), 3);
    final rows = await (db.select(
      db.bpMeasurements,
    )..orderBy([(t) => OrderingTerm.asc(t.measuredAt)])).get();
    final mean = rows.firstWhere((r) => r.sampleCount > 1);
    expect((mean.systolic, mean.sampleCount, mean.source), (126, 4, 'aktiia'));
    expect(rows.where((r) => r.measurementType == 'CUFF'), hasLength(1));
    expect(rows, hasLength(4));
    // Again: nothing left to merge.
    expect(await db.mergeBpHours(before: cutoff), 0);
    // Aktiia sends a reading of that hour again: the mean has it already.
    expect(await db.insertBpMeasurements([reading(5, 121)]), 0);
    // A cuff reading of that hour is still taken.
    expect(await db.insertBpMeasurements([reading(50, 135, type: 'CUFF')]), 1);
  });
}
