import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  test('each year added up day by day, this year up to today', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    Future<void> act(String id, DateTime at, String type, double km) => db
        .into(db.activityRecords)
        .insert(
          ActivityRecordsCompanion.insert(
            activityId: id,
            name: id,
            type: type,
            startDate: at,
            durationSeconds: 3600,
            distanceMeters: Value(km * 1000),
            totalElevation: const Value(100),
          ),
        );
    await act('a', DateTime(2025, 1, 2, 8), 'running', 10);
    await act('b', DateTime(2025, 3, 1, 8), 'running', 20);
    await act('c', DateTime(2026, 1, 5, 8), 'running', 15);
    await act('d', DateTime(2026, 2, 1, 8), 'cycling', 60);
    final now = DateTime(2026, 3, 1, 12);
    final [last, current] = await loadYearProgress(db, years: 2, now: now);
    expect(last.year, 2025);
    expect(last.totals, hasLength(365));
    expect(last.total, 30);
    expect(last.onDayOf(now), 30, reason: 'by 1 March last year');
    expect(current.totals, hasLength(60));
    expect(current.total, 75);
    final runs = await loadYearProgress(
      db,
      years: 2,
      now: now,
      sport: SportFilter.run,
      metric: ProgressMetric.elevation,
    );
    expect(runs.last.total, 100);
  });
}
