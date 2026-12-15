import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  final today = DateTime(2026, 12, 15);

  String route(int points, {double step = .0001}) => jsonEncode([
    for (var i = 0; i < points; i++) {'lat': 52.3 + i * step, 'lng': 9.8},
  ]);

  test(
    'every route on one map, as the activity list filters them, thinned',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      Future<void> act(String id, String type, int daysBack, {String? gpx}) =>
          db
              .into(db.activityRecords)
              .insert(
                ActivityRecordsCompanion.insert(
                  activityId: id,
                  name: id,
                  type: type,
                  startDate: today.subtract(Duration(days: daysBack)),
                  durationSeconds: 3600,
                  gpxJson: Value(gpx),
                ),
              );
      // 1000 points 11 m apart: about every other one stays at 25 m.
      await act('run', 'running', 1, gpx: route(1000));
      await act('ride', 'cycling', 2, gpx: route(10, step: .01));
      await act('old run', 'running', 400, gpx: route(10, step: .01));
      await act('gym', 'strength_training', 3);

      final all = await loadRoutesMap(db, today: today);
      expect(
        [for (final r in all.routes) r.item.id],
        ['run', 'ride', 'old run'],
      );
      final run = all.routes.first.points;
      expect(run.length, inInclusiveRange(300, 600));
      expect(run.first, (52.3, 9.8));
      expect(run.last.$1, closeTo(52.3 + 999 * .0001, 1e-9));

      final runs = await loadRoutesMap(
        db,
        filter: SportFilter.run,
        also: const ActivityListFilter(period: ActivityPeriod.thisYear),
        today: today,
      );
      expect([for (final r in runs.routes) r.item.id], ['run']);
    },
  );

  test('thinning keeps the ends and drops points closer than the spacing', () {
    final line = [for (var i = 0; i < 5; i++) (52.0 + i * .00001, 9.0)];
    expect(thinRoute(line), [line.first, line.last]);
    expect(thinRoute(line.take(2).toList()), line.take(2).toList());
  });
}
