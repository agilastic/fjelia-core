import 'package:fjelia_data/database.dart';

import 'activities.dart';

enum ExplorerMetric {
  minutes,
  km,
  load,
  heartRate,
  speed;

  double? value(ActivityItem item) => switch (this) {
    minutes => item.duration.inSeconds / 60,
    km => item.distanceMeters == null ? null : item.distanceMeters! / 1000,
    load => item.load,
    heartRate => item.avgHeartRate,
    speed =>
      item.distanceMeters == null || item.duration.inSeconds <= 0
          ? null
          : item.distanceMeters! * 3.6 / item.duration.inSeconds,
  };
}

typedef ExplorerPoint = ({ActivityItem activity, double x, double y});

Future<List<ExplorerPoint>> loadExplorer(
  AppDatabase db, {
  required DateTime from,
  required DateTime to,
  required ExplorerMetric x,
  required ExplorerMetric y,
  SportFilter sport = SportFilter.all,
}) async {
  final items = await readActivityItems(
    db,
    since: from,
    before: DateTime(to.year, to.month, to.day + 1),
  );
  final result = <ExplorerPoint>[];
  for (final a in items) {
    if (!sport.matches(a.kind)) continue;
    final vx = x.value(a), vy = y.value(a);
    if (vx == null || vy == null || !vx.isFinite || !vy.isFinite) continue;
    result.add((activity: a, x: vx, y: vy));
  }
  return result;
}
