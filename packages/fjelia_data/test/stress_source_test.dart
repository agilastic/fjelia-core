import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:test/test.dart';

/// Garmin's stress and the strap's share a 0–100 scale, not its meaning: a
/// history is only compared within the newest day's source.
void main() {
  test('days of another source lose their stress in a comparison', () async {
    final db = AppDatabase(
      NativeDatabase.memory(),
      metricPriorityReader: (_) async => ['whoop', 'garmin_api'],
    );
    addTearDown(db.close);
    for (var d = 1; d <= 3; d++) {
      await db.upsertHrv(
        HrvRecordsCompanion(
          date: Value(DateTime(2026, 12, d)),
          stressLevel: const Value(25),
          hrvLastNight: const Value(50),
          source: const Value('garmin_api'),
        ),
      );
    }
    // The strap's stress of the 4th (its night HRV is not there).
    await db.saveDeviceNight(DateTime(2026, 12, 4), 'whoop', {
      'stress_level': 40,
    });
    await db.deriveHrvNight(DateTime(2026, 12, 4));
    final rows = await db.getHrvRange(400);
    final same = await db.withSameStressSource(rows);
    expect([for (final r in same) r.stressLevel], [null, null, null, 40]);
    // The HRV is not touched by the stress filter.
    expect([for (final r in same) r.hrvLastNight], [50, 50, 50, null]);
  });
}
