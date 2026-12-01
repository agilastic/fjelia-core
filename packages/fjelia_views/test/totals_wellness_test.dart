import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  test('totals by week, empty weeks included, newest first', () async {
    Future<void> act(String id, DateTime at, String type) => db
        .into(db.activityRecords)
        .insert(
          ActivityRecordsCompanion.insert(
            activityId: id,
            name: id,
            type: type,
            startDate: at,
            durationSeconds: 3600,
            distanceMeters: const Value(10000),
            totalElevation: const Value(150),
            trainingLoad: const Value(60),
          ),
        );
    // Tuesday 1 December 2026; the week starts on Monday 30 November.
    await act('a', DateTime(2026, 11, 30, 8), 'running');
    await act('b', DateTime(2026, 12, 1, 8), 'cycling');
    await act('c', DateTime(2026, 11, 17, 8), 'running');
    final now = DateTime(2026, 12, 1, 12);
    final weeks = await loadTotals(db, count: 3, now: now);
    expect(
      [for (final w in weeks) w.start],
      [DateTime(2026, 11, 30), DateTime(2026, 11, 23), DateTime(2026, 11, 16)],
    );
    expect([for (final w in weeks) w.activities], [2, 0, 1]);
    expect(weeks.first.meters, 20000);
    final runs = await loadTotals(
      db,
      by: TotalsBy.month,
      sport: SportFilter.run,
      count: 2,
      now: now,
    );
    expect([for (final m in runs) m.activities], [0, 2]);
  });

  test('stress, blood oxygen, breathing and skin temperature', () async {
    await db
        .into(db.hrvRecords)
        .insert(
          HrvRecordsCompanion.insert(
            date: DateTime(2026, 11, 30),
            stressLevel: const Value(28),
            spo2: const Value(96),
            respirationRate: const Value(14.2),
            skinTempDelta: const Value(-0.3),
          ),
        );
    final w = await loadWellnessMetrics(db, now: DateTime(2026, 12, 1));
    expect(w.stress.latest?.$2, 28);
    expect(w.spo2.latest?.$2, 96);
    expect(w.respiration.latest?.$2, 14.2);
    expect(w.skinTemp.latest?.$2, -0.3);
  });
}
