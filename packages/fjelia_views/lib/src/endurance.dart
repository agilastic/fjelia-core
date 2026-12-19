import 'dart:isolate';
import 'dart:math' as math;

import 'package:fjelia_core/services/activity_kind.dart';
import 'package:fjelia_core/services/sample_series.dart';
import 'package:fjelia_data/database.dart';

import 'activities.dart';
import 'activity_cache.dart';

const enduranceDurations = [60, 180, 300, 600, 1200, 1800];

EffortWindows effortWindows(List<double> values) {
  final out = <int, ({double best, List<double> hours})>{};
  for (final seconds in enduranceDurations) {
    if (seconds > values.length) break;
    var sum = 0.0, valid = 0, best = 0.0;
    final hours = List<double>.filled(3, 0);
    for (var i = 0; i < values.length; i++) {
      if (values[i].isFinite) {
        sum += values[i];
        valid++;
      }
      if (i >= seconds && values[i - seconds].isFinite) {
        sum -= values[i - seconds];
        valid--;
      }
      if (valid != seconds) continue;
      best = math.max(best, sum / seconds);
      final hour = i ~/ 3600;
      if (hour < 3 && i % 3600 >= seconds - 1) {
        hours[hour] = math.max(hours[hour], sum / seconds);
      }
    }
    if (best > 0) out[seconds] = (best: best, hours: hours);
  }
  return out;
}

class EnduranceEffort {
  const EnduranceEffort(this.seconds, this.best, this.source, this.changes);
  final int seconds;
  final double best;
  final ActivityItem source;

  /// Mean percentage change against hour one, only within the same
  /// recording. Different hours can have different numbers of pairs.
  final List<({int pairs, double? percent})> changes;
}

class EnduranceView {
  const EnduranceView(this.efforts);
  final List<EnduranceEffort> efforts;

  /// Slope of best distance against time over 3–20 min. Require at
  /// least three durations and a positive finite distance intercept.
  double? get criticalSpeed {
    final points = efforts
        .where((p) => p.seconds >= 180 && p.seconds <= 1200)
        .toList();
    if (points.length < 3) return null;
    final t = points.fold(0.0, (s, p) => s + p.seconds) / points.length;
    final d =
        points.fold(0.0, (s, p) => s + p.seconds * p.best) / points.length;
    var xx = 0.0, xy = 0.0;
    for (final p in points) {
      final dt = p.seconds - t;
      xx += dt * dt;
      xy += dt * (p.seconds * p.best - d);
    }
    final speed = xy / xx;
    if (!speed.isFinite ||
        speed <= 0 ||
        d - speed * t <= 0 ||
        points.any((p) => speed >= p.best)) {
      return null;
    }
    return speed;
  }
}

Future<EnduranceView> loadEndurance(
  AppDatabase db, {
  required DateTime from,
  required DateTime to,
  required bool running,
}) async {
  final kind = running ? ActivityKind.running : ActivityKind.cycling;
  final items =
      (await readActivityItems(
            db,
            since: from,
            before: DateTime(to.year, to.month, to.day + 1),
          ))
          .where(
            (a) =>
                a.kind == kind &&
                a.duration.inSeconds >= enduranceDurations.first,
          )
          .toList();
  final cache = ActivityCache.of(db).windows;
  final ids = [
    for (final a in items)
      if (!cache.containsKey(a.id)) a.id,
  ];
  final a = db.activityRecords;
  for (var i = 0; i < ids.length; i += 12) {
    final rows =
        await (db.selectOnly(a)
              ..addColumns([a.activityId, a.metricsJson])
              ..where(a.activityId.isIn(ids.skip(i).take(12))))
            .get();
    final batch = [
      for (final row in rows)
        (
          row.read(a.activityId)!,
          row.readWithConverter<String?, String>(a.metricsJson),
        ),
    ];
    cache.addAll(await _compute(batch, running));
  }
  final efforts = <EnduranceEffort>[];
  for (final seconds in enduranceDurations) {
    final valid = [
      for (final item in items)
        if (cache[item.id]?[seconds] case final w?) (item, w),
    ];
    if (valid.isEmpty) continue;
    final best = valid.reduce((a, b) => a.$2.best >= b.$2.best ? a : b);
    final changes = <({int pairs, double? percent})>[];
    for (final hour in [1, 2]) {
      final ratios = [
        for (final (_, w) in valid)
          if (w.hours.first > 0 && w.hours[hour] > 0)
            (w.hours[hour] / w.hours.first - 1) * 100,
      ];
      changes.add((
        pairs: ratios.length,
        percent: ratios.isEmpty
            ? null
            : ratios.reduce((a, b) => a + b) / ratios.length,
      ));
    }
    efforts.add(EnduranceEffort(seconds, best.$2.best, best.$1, changes));
  }
  return EnduranceView(efforts);
}

Future<Map<String, EffortWindows>> _compute(
  List<(String, String?)> batch,
  bool running,
) => Isolate.run(
  () => {
    for (final (id, json) in batch)
      id: effortWindows(
        running
            ? SampleSeries.fromMetrics(json).speed
            : SampleSeries.fromMetrics(json).power,
      ),
  },
);
