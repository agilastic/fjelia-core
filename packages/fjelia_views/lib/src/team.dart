import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:drift/drift.dart';
import 'package:fjelia_core/models/planned_workout_presentation.dart';
import 'package:fjelia_core/services/activity_kind.dart';
import 'package:fjelia_core/services/best_efforts.dart';
import 'package:fjelia_core/utils/days.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_data/series_pack.dart';

import 'activity_cache.dart';
import 'health.dart';
import 'today.dart';

/// Kept separate from activity-derived data so revoking health sharing
/// removes thresholds, body mass and all night readings together.
class TeamHealth {
  const TeamHealth({
    this.hrv,
    this.hrvChange,
    this.rest,
    this.restChange,
    this.sleep,
    this.energy,
    this.spo2,
    this.respiration,
    this.temperature,
    this.weight,
    this.vo2,
    this.ftp,
    this.estimated = false,
  });
  final double? hrv,
      hrvChange,
      rest,
      restChange,
      sleep,
      energy,
      spo2,
      respiration,
      temperature,
      weight,
      vo2;
  final int? ftp;
  final bool estimated;
}

Future<TeamHealth> teamHealth(
  AppDatabase db,
  HealthView health,
  TodayView today,
) async {
  final date = today.date;
  final end = DateTime(date.year, date.month, date.day + 1);
  // A stale measurement must never be shown as today's.
  double? latest(HealthMetric m) => m.latest?.$1 == date ? m.latest!.$2 : null;
  final h = db.hrvRecords;
  final night =
      await (db.selectOnly(h)
            ..addColumns([h.respirationRate, h.spo2, h.skinTempDelta])
            ..where(
              h.date.isBiggerOrEqualValue(date) &
                  h.date.isSmallerThanValue(end),
            )
            ..orderBy([OrderingTerm.desc(h.date)])
            ..limit(1))
          .getSingleOrNull();
  final t = await (db.select(
    db.athleteThresholds,
  )..where((t) => t.athleteId.equals('self'))).getSingleOrNull();
  final w = db.wellnessRecords;
  final vo2 =
      await (db.selectOnly(w)
            ..addColumns([w.vo2max, w.vo2maxCycling])
            ..where(
              (w.vo2max.isNotNull() | w.vo2maxCycling.isNotNull()) &
                  w.date.isSmallerThanValue(end),
            )
            ..orderBy([OrderingTerm.desc(w.date)])
            ..limit(1))
          .getSingleOrNull();
  final scale = db.renphoRecords;
  final mass =
      await (db.selectOnly(scale)
            ..addColumns([scale.weight])
            ..where(
              scale.weight.isBiggerThanValue(0) &
                  scale.measuredAt.isSmallerThanValue(end),
            )
            ..orderBy([OrderingTerm.desc(scale.measuredAt)])
            ..limit(1))
          .getSingleOrNull();
  final hrv = latest(health.hrv), before = health.hrv.weekBefore;
  final rest = latest(health.restingHr);
  return TeamHealth(
    hrv: hrv,
    hrvChange: hrv != null && before != null && before > 0
        ? (hrv / before - 1) * 100
        : null,
    rest: rest,
    restChange: rest == null ? null : health.restingHr.change,
    sleep: latest(health.sleepHours),
    energy: today.status?.energy,
    spo2: night?.read(h.spo2),
    respiration: night?.read(h.respirationRate),
    temperature: night?.read(h.skinTempDelta),
    weight: mass?.read(scale.weight),
    vo2: vo2?.read(w.vo2max) ?? vo2?.read(w.vo2maxCycling),
    ftp: currentWorkoutFtp(t?.ftpWatts, t?.estimatedFtp),
    estimated: t?.ftpWatts == null,
  );
}

class TeamTraining {
  const TeamTraining(this.fitness, this.fatigue, this.zones);
  final double? fitness, fatigue;

  /// Time in the five HR zones, seconds, last seven local calendar days.
  final List<double> zones;
}

Future<TeamTraining> teamTraining(AppDatabase db, TodayView today) async {
  final d = today.date;
  final zones = List.filled(5, 0.0);
  final z = db.hrZoneSummaries;
  final rows =
      await (db.selectOnly(z)
            ..addColumns([z.zoneSecondsJson])
            ..where(
              z.startDate.isBiggerOrEqualValue(
                    DateTime(d.year, d.month, d.day - 6),
                  ) &
                  z.startDate.isSmallerThanValue(
                    DateTime(d.year, d.month, d.day + 1),
                  ) &
                  z.duplicate.not(),
            ))
          .get();
  for (final row in rows) {
    try {
      final data = jsonDecode(row.read(z.zoneSecondsJson)!);
      if (data is! List ||
          data.length != 5 ||
          data.any((v) => v is! num || !v.isFinite || v < 0)) {
        continue;
      }
      for (var i = 0; i < 5; i++) {
        zones[i] += (data[i] as num).toDouble();
      }
    } on FormatException {
      continue;
    }
  }
  final l = today.load;
  return TeamTraining(
    l.hasHistory ? l.ctl : null,
    l.hasHistory ? l.atl : null,
    zones,
  );
}

enum TeamSport {
  cycling(ActivityKind.cycling, [5, 30, 60, 300, 1800]),
  running(ActivityKind.running, [400, 1000, 5000, 10000, 21097.5, 42195]),
  swimming(ActivityKind.swimming, [50, 100, 200, 400, 800, 1500]);

  const TeamSport(this.kind, this.targets);
  final ActivityKind kind;

  /// Durations in seconds for riding, distances in meters otherwise.
  final List<double> targets;
}

enum TeamPeriod { days28, days90, season, all }

/// A null entry means the recording cannot establish an effort.
/// Running and swimming use elapsed moving seconds for the distance.
class TeamProfile {
  const TeamProfile(this.sport, this.current, this.previous);
  final TeamSport sport;
  final List<double?> current, previous;

  List<double?> values({
    bool prior = false,
    bool perKg = false,
    TeamHealth? health,
  }) {
    final data = prior ? previous : current;
    if (sport != TeamSport.cycling) return data;
    final kg = health?.weight;
    return [
      for (final v in [...data, prior ? null : health?.ftp?.toDouble()])
        if (!perKg)
          v
        else if (v != null && kg != null && kg > 0)
          v / kg
        else
          null,
    ];
  }
}

/// One bounded batch per worker. Only packed sample strings cross isolates.
Future<List<(String, Map<double, double>)>> _batch(
  List<(String, String)> packed,
  TeamSport sport,
) => Isolate.run(() {
  final out = <(String, Map<double, double>)>[];
  for (final (id, raw) in packed) {
    try {
      final json = unpackSeries(raw);
      out.add((
        id,
        sport == TeamSport.cycling
            ? {
                for (final e in meanMaxPower(json).entries)
                  e.key.toDouble(): e.value,
              }
            : bestEfforts(
                json,
                sport == TeamSport.running
                    ? [for (final t in runEffortDistances) t.$2]
                    : sport.targets,
              ),
      ));
    } on Object {
      out.add((id, {}));
    }
  }
  return out;
});

Future<TeamProfile?> loadTeamProfile(
  AppDatabase db,
  TeamSport sport,
  TeamPeriod period, {
  DateTime? now,
  bool Function()? cancelled,
}) async {
  final day = dayOf(now ?? DateTime.now());
  final end = DateTime(day.year, day.month, day.day + 1);
  final days = period == TeamPeriod.days28 ? 28 : 90;
  final start = switch (period) {
    TeamPeriod.season => DateTime(day.year),
    TeamPeriod.all => null,
    _ => DateTime(end.year, end.month, end.day - days),
  };
  final prior = switch (period) {
    TeamPeriod.season => DateTime(day.year - 1),
    TeamPeriod.all => null,
    _ => DateTime(end.year, end.month, end.day - days * 2),
  };
  final priorEnd = period == TeamPeriod.season
      ? DateTime(day.year - 1, day.month, day.day + 1)
      : start;
  final a = db.activityRecords;
  final cache = ActivityCache.of(db);
  final list =
      await (db.selectOnly(a)
            ..addColumns([a.activityId, a.type, a.startDate])
            ..where(
              a.metricsJson.isNotNull() &
                  a.startDate.isSmallerThanValue(end) &
                  (prior == null
                      ? const Constant(true)
                      : a.startDate.isBiggerOrEqualValue(prior)),
            ))
          .get();
  final records = <String, bool>{};
  for (final r in list) {
    if (activityKind(r.read(a.type)!) != sport.kind) continue;
    final date = r.read(a.startDate)!;
    final current = start == null || !date.isBefore(start);
    if (!current && priorEnd != null && !date.isBefore(priorEnd)) continue;
    records[r.read(a.activityId)!] = current;
  }
  final cycling = sport == TeamSport.cycling;
  final missing = [
    for (final id in records.keys)
      if (cycling
          ? !cache.curves.containsKey(id)
          : !cache.efforts.containsKey(id))
        id,
  ];
  for (var i = 0; i < missing.length; i += 12) {
    if (cancelled?.call() == true) return null;
    final ids = missing.sublist(i, math.min(i + 12, missing.length));
    final batch =
        await (db.selectOnly(a)
              ..addColumns([a.activityId, a.metricsJson])
              ..where(a.activityId.isIn(ids)))
            .get();
    if (cancelled?.call() == true) return null;
    for (final (id, v) in await _batch([
      for (final r in batch)
        (r.read(a.activityId)!, r.read(a.metricsJson) ?? ''),
    ], sport)) {
      if (cycling) {
        cache.curves[id] = {for (final e in v.entries) e.key.toInt(): e.value};
      } else {
        cache.efforts[id] = v;
      }
    }
  }
  final current = List<double?>.filled(sport.targets.length, null);
  final previous = List<double?>.filled(sport.targets.length, null);
  for (final e in records.entries) {
    final best = e.value ? current : previous;
    for (final (i, t) in sport.targets.indexed) {
      final v = cycling
          ? (cache.curves[e.key]?[t.toInt()])
          : (cache.efforts[e.key]?[t]);
      if (v == null || !v.isFinite || v <= 0) continue;
      if (best[i] == null || (cycling ? v > best[i]! : v < best[i]!)) {
        best[i] = v;
      }
    }
  }
  return TeamProfile(sport, current, previous);
}
