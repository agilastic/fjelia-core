import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  test('the power curve carries the latest weight and fits CP', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    for (final (day, kg) in [(1, 72.0), (20, 71.2)]) {
      await db
          .into(db.renphoRecords)
          .insert(
            RenphoRecordsCompanion.insert(
              measuredAt: DateTime(2026, 11, day),
              weight: Value(kg),
              rawJson: '{}',
            ),
          );
    }
    final curve = await loadPowerCurve(db, now: DateTime(2026, 12, 1));
    expect(curve.weightKg, 71.2);
    final made = PowerCurve(
      thisYear: {
        for (final t in [180, 300, 600, 1200]) t: 280 + 20000 / t,
      },
      lastYear: const {},
    );
    expect(made.thisYearCp!.cp, closeTo(280, .01));
    expect(made.lastYearCp, isNull);
  });
}
