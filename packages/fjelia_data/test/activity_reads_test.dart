import 'dart:convert';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:test/test.dart';

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  final start = DateTime(2026, 3, 1, 8);
  final samples = jsonEncode([
    {'t': start.millisecondsSinceEpoch, 'hr': 120},
  ]);
  final route = jsonEncode([
    {'lat': 1.0, 'lng': 2.0},
  ]);

  Future<void> add(String id, DateTime at, {bool withRoute = true}) => db
      .into(db.activityRecords)
      .insert(
        ActivityRecordsCompanion.insert(
          activityId: id,
          name: id,
          type: 'running',
          startDate: at,
          durationSeconds: 60,
          metricsJson: Value(samples),
          gpxJson: Value(withRoute ? route : null),
        ),
      );

  test(
    'summaries leave route and samples out, each can be read alone',
    () async {
      await add('a', start);
      await add('b', start.add(const Duration(days: 1)), withRoute: false);
      final all = await db.activitiesWithoutSeries();
      expect([for (final a in all) a.activityId], ['a', 'b']);
      expect(
        all.every((a) => a.metricsJson == null && a.gpxJson == null),
        true,
      );
      expect(
        [
          for (final a in await db.activitiesWithoutSeries(ids: ['b', 'x']))
            a.activityId,
        ],
        ['b'],
      );
      expect(await db.activitiesWithoutSeries(ids: const []), isEmpty);
      expect(await db.activitySamples('a'), samples);
      expect(await db.activityRoute('a'), route);
      expect(await db.activityRoute('b'), isNull);
      expect(await db.activityIdsWithoutRoute(), {'b'});
      expect(
        [for (final a in await db.getActivitiesForMonth(2026, 3)) a.activityId],
        ['b', 'a'],
      );
    },
  );

  test('a day is read by index, not through the whole table', () async {
    Future<String> plan(String sql) async => [
      for (final r in await db.customSelect('EXPLAIN QUERY PLAN $sql').get())
        r.read<String>('detail'),
    ].join(' ');
    expect(
      await plan(
        'SELECT * FROM heart_rate_samples '
        'WHERE measured_at >= 1 AND measured_at < 2',
      ),
      contains('idx_heart_rate_time'),
    );
    expect(
      await plan('SELECT * FROM bp_measurements WHERE measured_at >= 1'),
      contains('idx_bp_time'),
    );
    expect(
      await plan('SELECT * FROM activity_records WHERE start_date >= 1'),
      contains('idx_activities_start'),
    );
  });
}
