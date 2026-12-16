import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_core/models/heart_rate.dart';
import 'package:fjelia_data/database.dart';
import 'package:test/test.dart';

/// Heart rate is stored thinned per source, every value within activities:
/// a strap's 66,000 values a day slowed every view (16 Dec 2026).
void main() {
  final t0 = DateTime(2026, 12, 16, 8);
  TimedHeartRate at(int s, double bpm, [String source = 'whoop']) =>
      TimedHeartRate(t0.add(Duration(seconds: s)), bpm, source);

  test('chunks thinned across their borders, activities in full', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.into(db.activityRecords).insert(
          ActivityRecordsCompanion.insert(
            activityId: 'run',
            name: 'Run',
            type: 'running',
            startDate: t0.add(const Duration(seconds: 1200)),
            durationSeconds: 300,
          ),
        );
    // Two 10-minute chunks of steady 60, then one with the run.
    await db.saveHeartRateSamples([for (var s = 0; s < 600; s++) at(s, 60)]);
    await db.saveHeartRateSamples(
        [for (var s = 600; s < 1200; s++) at(s, 60)]);
    await db.saveHeartRateSamples(
        [for (var s = 1200; s < 1800; s++) at(s, 60)]);
    final rows = await db.getHeartRateSamples(
        t0, t0.add(const Duration(hours: 1)));
    final seconds = [
      for (final r in rows) r.measuredAt.difference(t0).inSeconds,
    ];
    // Outside the run: the start, every 5 minutes and each chunk's end.
    expect(seconds.where((s) => s < 1200), [0, 300, 599, 899, 1199]);
    // The run (1200 to 1500): every second.
    expect(seconds.where((s) => s >= 1200 && s < 1500).length, 300);
    expect(seconds.where((s) => s >= 1500), [1799]);
  });

  test('each source thinned on its own', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.saveHeartRateSamples([
      for (var s = 0; s < 120; s++) at(s, 60),
      for (var s = 0; s < 120; s += 60) at(s, 80, 'garmin_api'),
    ]);
    final rows = await db.getHeartRateSamples(
        t0, t0.add(const Duration(hours: 1)));
    expect(rows.where((r) => r.source == 'whoop').length, 2);
    expect(rows.where((r) => r.source == 'garmin_api').length, 2);
  });
}
