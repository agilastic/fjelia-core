import 'package:drift/native.dart';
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
}
