import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_core/services/training_load.dart'
    show effectiveLoadFromSummary;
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

  test(
    'the 12-week load chart: whole weeks, zeros, the calendar\'s load',
    () async {
      Future<void> act(String id, DateTime at, String type, double? load) => db
          .into(db.activityRecords)
          .insert(
            ActivityRecordsCompanion.insert(
              activityId: id,
              name: id,
              type: type,
              startDate: at,
              durationSeconds: 3600,
              trainingLoad: Value(load),
              avgHeartRate: const Value(140),
            ),
          );
      // Saturday 19 December 2026; this week starts on Monday 14 December.
      final now = DateTime(2026, 12, 19, 12);
      await act('now-run', DateTime(2026, 12, 15, 8), 'running', 100);
      await act('now-ride', DateTime(2026, 12, 16, 8), 'cycling', 50);
      await act('last', DateTime(2026, 12, 8, 8), 'running', 200);
      // Not possible in an hour (above every minute in zone 5): heart rate
      // decides, as in the calendar.
      await act('typo', DateTime(2026, 12, 9, 8), 'running', 2880);
      // Monday of the oldest of 12 weeks, more than 84 days ago.
      await act('oldest', DateTime(2026, 9, 28, 8), 'running', 70);

      final w = await loadWeeklyLoad(db, now: now);
      expect(w.weeks, hasLength(12));
      expect(w.weeks.first.label, 'W40');
      expect(w.weeks.first.load, 70);
      expect(w.weeks.last.label, 'W51');
      expect(w.weeks.last.isCurrent, isTrue);
      expect(w.weeks.where((x) => x.load == 0), hasLength(9));
      expect(w.currentLoad, 150);
      final heartRate = effectiveLoadFromSummary(
        durationSeconds: 3600,
        averageHeartRate: 140,
      );
      expect(w.previousLoad, closeTo(200 + heartRate, 1e-9));
      expect([for (final s in w.sports) s.sport], ['running', 'cycling']);

      final totals = await loadTotals(db, count: 2, now: now);
      expect(totals[1].load, w.previousLoad);
    },
  );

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
