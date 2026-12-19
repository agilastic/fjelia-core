import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:drift/drift.dart';
import 'package:fjelia_core/services/activity_kind.dart';
import 'package:fjelia_core/services/activity_metrics.dart'
    show CriticalPower, fitCriticalPower;
import 'package:fjelia_core/services/best_efforts.dart';
import 'package:fjelia_core/services/load_balance.dart';
import 'package:fjelia_core/services/training_form.dart';
import 'package:fjelia_core/utils/days.dart';
import 'package:fjelia_core/utils/week.dart';
import 'package:fjelia_data/database.dart';

import 'activities.dart';
import 'activity_cache.dart';
import 'sport_stats.dart';
import 'today.dart' show plannedSessionStates;
import 'training_load.dart';

/// How far back Analysis looks. [all] starts at the first day with training
/// load; a period of the athlete's own choosing is given to [loadAnalysis]
/// as from and to instead.
enum AnalysisRange {
  sixWeeks(42),
  threeMonths(91),
  sixMonths(182),
  year(365),
  twoYears(730),
  fiveYears(1826),
  all(0);

  const AnalysisRange(this.days);
  final int days;
}

/// The best average power per duration in a span and in the one before:
/// this year and last ([loadPowerCurve]), or Analysis' period and the as
/// long one before it.
class PowerCurve {
  const PowerCurve({
    required this.current,
    required this.previous,
    this.weightKg,
  });

  /// Watts by duration in seconds ([powerCurveDurations]).
  final Map<int, double> current;
  final Map<int, double> previous;

  /// The latest weight, for watts per kilogram.
  final double? weightKg;

  bool get isEmpty => current.isEmpty && previous.isEmpty;

  /// Critical power and W′ of each curve.
  CriticalPower? get currentCp => fitCriticalPower(current);
  CriticalPower? get previousCp => fitCriticalPower(previous);
}

/// What the zone time of Analysis is added up by: the smallest of these
/// that gives at most [AnalysisView.zonePeriodsMax] bars over the period.
enum ZoneUnit { week, month, quarter, year }

/// Time in heart-rate zones 1–5 in one week (or month, quarter, year: see
/// [AnalysisView.zoneUnit]).
class ZoneWeek {
  const ZoneWeek(this.start, this.seconds);
  final DateTime start;
  final List<double> seconds;

  double get total => seconds.fold(0, (a, b) => a + b);

  /// Share of zones 1 and 2, 0–1; null without heart rate.
  double? get easyShare =>
      total == 0 ? null : (seconds[0] + seconds[1]) / total;

  /// Easy, moderate and hard, and how polarised; null under five minutes.
  IntensityShares? get shares => intensityShares(seconds);
}

/// A threshold as measured or estimated on a day.
class ThresholdPoint {
  const ThresholdPoint({
    required this.date,
    required this.source,
    this.lt1Bpm,
    this.lt2Bpm,
    this.lt2PaceSec,
    this.vo2PaceSec,
    this.ftpWatts,
  });
  final DateTime date;
  final String source;
  final int? lt1Bpm;
  final int? lt2Bpm;

  /// Seconds per km.
  final int? lt2PaceSec, vo2PaceSec;
  final int? ftpWatts;

  /// The same values as [o]: no change.
  bool sameAs(ThresholdPoint o) =>
      lt1Bpm == o.lt1Bpm &&
      lt2Bpm == o.lt2Bpm &&
      lt2PaceSec == o.lt2PaceSec &&
      vo2PaceSec == o.vo2PaceSec &&
      ftpWatts == o.ftpWatts;
}

/// [points] (oldest first) without those that change nothing: the same
/// values as the one before from the same source.
List<ThresholdPoint> changesOnly(List<ThresholdPoint> points) {
  final last = <String, ThresholdPoint>{};
  final out = <ThresholdPoint>[];
  for (final p in points) {
    if (last[p.source]?.sameAs(p) ?? false) continue;
    last[p.source] = p;
    out.add(p);
  }
  return out;
}

/// Select a single section for a lazy screen. Range-only panels fetch
/// their own data with the same calendar bounds.
enum AnalysisPart { all, form, load, zones, power, records, thresholds, range }

/// Everything the Analysis screen shows.
class AnalysisView {
  const AnalysisView({
    this.part = AnalysisPart.all,
    required this.range,
    required this.today,
    required this.from,
    required this.to,
    this.custom = false,
    required this.form,
    required this.forecast,
    required this.load,
    required this.powerCurve,
    required this.zoneWeeks,
    required this.records,
    required this.thresholds,
    this.activities = const [],
    this.loadWeeks = const [],
    this.zoneUnit = ZoneUnit.week,
  });

  final AnalysisPart part;
  final AnalysisRange range;
  final DateTime today;

  /// The days shown, both included. [to] is [today] unless a past period was
  /// chosen; only then is there no forecast.
  final DateTime from, to;

  /// A period the athlete chose rather than one of the [AnalysisRange]s.
  final bool custom;

  /// Fitness, fatigue and form over [range], through today; each point's
  /// load is the day's.
  final List<FormPoint> form;

  /// The next [forecastDays] with the planned sessions and rest otherwise.
  final List<FormPoint> forecast;
  final TrainingLoadSummary load;
  final PowerCurve powerCurve;

  /// The zone time from [from] to [to] by [zoneUnit], oldest first.
  final List<ZoneWeek> zoneWeeks;
  final ZoneUnit zoneUnit;

  /// Totals, best efforts and longest activities, for running and riding.
  final Map<StatsSport, SportStats> records;

  /// Every threshold change, oldest first (the chart's FTP line needs the
  /// one in force before the period too).
  final List<ThresholdPoint> thresholds;

  /// The thresholds of the period: the one in force at its start and the
  /// changes in it.
  List<ThresholdPoint> get thresholdsInPeriod {
    final before = [
      for (final t in thresholds)
        if (t.date.isBefore(from)) t,
    ];
    return [
      ?before.lastOrNull,
      for (final t in thresholds)
        if (!t.date.isBefore(from) && !t.date.isAfter(to)) t,
    ];
  }

  /// The activities from [from] to [to], newest first: what each day's load
  /// in [form] is made of.
  final List<ActivityItem> activities;

  /// The weeks from [from] to [to], oldest first: their load, ramp rate,
  /// monotony and strain.
  final List<LoadWeek> loadWeeks;

  static const forecastDays = 45;

  /// Six months by week.
  static const zonePeriodsMax = 27;

  bool get isEmpty =>
      !load.hasHistory && records.values.every((s) => s.allTime.count == 0);

  /// Share of easy time over the period, 0–1; null without heart rate.
  double? get easyShare {
    final total = zoneWeeks.fold(0.0, (s, w) => s + w.total);
    if (total == 0) return null;
    return zoneWeeks.fold(0.0, (s, w) => s + w.seconds[0] + w.seconds[1]) /
        total;
  }

  /// Easy, moderate and hard over the period, and how polarised.
  IntensityShares? get shares => intensityShares([
    for (var z = 0; z < 5; z++) zoneWeeks.fold(0.0, (s, w) => s + w.seconds[z]),
  ]);
}

/// Analysis over [range], or over the athlete's own period from [from] to
/// [to] (both days included; [to] at most today). Fitness, fatigue and form
/// are always worked out from the whole history, so any period shows them
/// right from its first day.
Future<AnalysisView> loadAnalysis(
  AppDatabase db, {
  AnalysisPart part = AnalysisPart.all,
  AnalysisRange range = AnalysisRange.sixMonths,
  DateTime? from,
  DateTime? to,
  bool mondayFirst = true,
  DateTime? now,
}) async {
  final today = dayOf(now ?? DateTime.now());
  bool wants(AnalysisPart p) => part == AnalysisPart.all || part == p;
  final history =
      wants(AnalysisPart.form) ||
          wants(AnalysisPart.load) ||
          (range == AnalysisRange.all && from == null)
      ? await readTrainingLoadHistory(db, now: today)
      : TrainingLoadHistory(const {}, const []);
  final custom = from != null;
  final last = to == null || dayOf(to).isAfter(today) ? today : dayOf(to);
  final first = custom
      ? dayOf(from)
      : range == AnalysisRange.all
      ? (history.points.isEmpty ? today : dayOf(history.points.first.date))
      : DateTime(today.year, today.month, today.day - range.days + 1);
  final form = [
    for (final p in history.points)
      if (!p.date.isBefore(first) && !p.date.isAfter(last)) p,
  ];

  // The plan ahead, for the forecast.
  final s = db.trainingSessions;
  final until = DateTime(
    today.year,
    today.month,
    today.day + AnalysisView.forecastDays + 1,
  );
  final planned = <DateTime, double>{};
  if (wants(AnalysisPart.form) && last == today) {
    for (final x
        in await (db.select(s)..where(
              (t) =>
                  t.athleteId.equals('self') &
                  t.sessionDate.isBiggerThanValue(today) &
                  t.sessionDate.isSmallerThanValue(until) &
                  t.status.isIn(plannedSessionStates),
            ))
            .get()) {
      final d = dayOf(x.sessionDate.toLocal());
      planned[d] = (planned[d] ?? 0) + x.plannedTrimp;
    }
  }
  // Only a period that ends today goes on into the plan ahead.
  final forecast =
      !wants(AnalysisPart.form) || history.points.isEmpty || last != today
      ? const <FormPoint>[]
      : projectTrainingForm(
          history.points.last,
          planned: planned,
          days: AnalysisView.forecastDays,
        );

  final zones = wants(AnalysisPart.zones)
      ? await _zonePeriods(db, first, last, mondayFirst)
      : (unit: ZoneUnit.week, periods: const <ZoneWeek>[]);
  return AnalysisView(
    part: part,
    range: range,
    today: today,
    from: first,
    to: last,
    custom: custom,
    form: form,
    forecast: forecast,
    loadWeeks: !wants(AnalysisPart.load)
        ? const []
        : [
            for (final w in loadWeeks(
              [
                for (final p in history.points)
                  if (!p.date.isAfter(last)) p,
              ],
              from: first,
              mondayFirst: mondayFirst,
            ))
              if (!w.start.isAfter(last)) w,
          ],
    load: TrainingLoadSummary.of(history),
    powerCurve: wants(AnalysisPart.power)
        ? await _periodPowerCurve(db, first, last)
        : const PowerCurve(current: {}, previous: {}),
    zoneUnit: zones.unit,
    zoneWeeks: zones.periods,
    records: wants(AnalysisPart.records)
        ? await loadSportStats(db, today, from: first, to: last)
        : const {},
    activities: !wants(AnalysisPart.form)
        ? const []
        : await readActivityItems(
            db,
            since: first,
            before: DateTime(last.year, last.month, last.day + 1),
          ),
    thresholds: !wants(AnalysisPart.form) && !wants(AnalysisPart.thresholds)
        ? const []
        : changesOnly([
            for (final r in await (db.select(
              db.thresholdRecords,
            )..orderBy([(t) => OrderingTerm(expression: t.date)])).get())
              ThresholdPoint(
                date: dayOf(r.date.toLocal()),
                source: r.source,
                lt1Bpm: r.lt1Bpm,
                lt2Bpm: r.lt2Bpm,
                lt2PaceSec: r.lt2PaceSec,
                vo2PaceSec: r.vo2PaceSec,
                ftpWatts: r.ftpWatts,
              ),
          ]),
  );
}

/// Each ride since [from] with its power curve (watts by seconds), worked
/// out once per activity in a background isolate.
Future<List<(String, DateTime, Map<int, double>)>> rideCurvesSince(
  AppDatabase db,
  DateTime from, {
  DateTime? before,
}) async {
  final a = db.activityRecords;
  final rides = [
    for (final r
        in await (db.selectOnly(a)
              ..addColumns([a.activityId, a.type, a.startDate])
              ..where(
                a.avgWatts.isBiggerThanValue(0) &
                    a.startDate.isBiggerOrEqualValue(from) &
                    (before == null
                        ? const Constant(true)
                        : a.startDate.isSmallerThanValue(before)),
              ))
            .get())
      if (activityKind(r.read(a.type)!) == ActivityKind.cycling)
        (r.read(a.activityId)!, r.read(a.startDate)!.toLocal()),
  ];
  final curves = ActivityCache.of(db).curves;
  final todo = [
    for (final (id, _) in rides)
      if (!curves.containsKey(id)) id,
  ];
  for (var i = 0; i < todo.length; i += 20) {
    final ids = todo.sublist(i, math.min(todo.length, i + 20));
    final batch = [
      for (final r
          in await (db.selectOnly(a)
                ..addColumns([a.activityId, a.metricsJson])
                ..where(a.activityId.isIn(ids)))
              .get())
        (
          r.read(a.activityId)!,
          r.readWithConverter<String?, String>(a.metricsJson) ?? '',
        ),
    ];
    for (final (id, curve) in await Isolate.run(
      () => [for (final (id, json) in batch) (id, meanMaxPower(json))],
    )) {
      curves[id] = curve;
    }
  }
  return [for (final (id, start) in rides) (id, start, curves[id] ?? {})];
}

/// The best of [curves] at each duration.
Map<int, double> bestOf(Iterable<Map<int, double>> curves) {
  final best = <int, double>{};
  for (final curve in curves) {
    for (final MapEntry(key: d, value: w) in curve.entries) {
      if (w > (best[d] ?? 0)) best[d] = w;
    }
  }
  return best;
}

/// The best ride power per duration this year and last, as of [now]: the
/// same curve on the phone and the computer.
Future<PowerCurve> loadPowerCurve(AppDatabase db, {DateTime? now}) =>
    _powerCurve(db, dayOf(now ?? DateTime.now()));

Future<PowerCurve> _powerCurve(AppDatabase db, DateTime today) async {
  final rides = await rideCurvesSince(db, DateTime(today.year - 1));
  return PowerCurve(
    weightKg: await _weight(db),
    current: bestOf([
      for (final (_, start, c) in rides)
        if (start.year == today.year) c,
    ]),
    previous: bestOf([
      for (final (_, start, c) in rides)
        if (start.year != today.year) c,
    ]),
  );
}

Future<double?> _weight(AppDatabase db) async =>
    (await (db.select(db.renphoRecords)
              ..where((t) => t.weight.isNotNull())
              ..orderBy([(t) => OrderingTerm.desc(t.measuredAt)])
              ..limit(1))
            .getSingleOrNull())
        ?.weight;

/// The best ride power per duration from [first] to [last] (whole days),
/// against the as long span just before.
Future<PowerCurve> _periodPowerCurve(
  AppDatabase db,
  DateTime first,
  DateTime last,
) async {
  final days =
      DateTime.utc(
        last.year,
        last.month,
        last.day,
      ).difference(DateTime.utc(first.year, first.month, first.day)).inDays +
      1;
  final before = DateTime(first.year, first.month, first.day - days);
  final end = DateTime(last.year, last.month, last.day + 1);
  final rides = await rideCurvesSince(db, before, before: end);
  return PowerCurve(
    weightKg: await _weight(db),
    current: bestOf([
      for (final (_, start, c) in rides)
        if (!start.isBefore(first) && start.isBefore(end)) c,
    ]),
    previous: bestOf([
      for (final (_, start, c) in rides)
        if (start.isBefore(first)) c,
    ]),
  );
}

/// The zone time from [first] to [last] by the smallest [ZoneUnit] that
/// gives at most [AnalysisView.zonePeriodsMax] periods; each workout with
/// the zones of its day.
Future<({ZoneUnit unit, List<ZoneWeek> periods})> _zonePeriods(
  AppDatabase db,
  DateTime first,
  DateTime last,
  bool mondayFirst,
) async {
  DateTime startOf(DateTime d, ZoneUnit u) => switch (u) {
    ZoneUnit.week => weekStartOf(d, mondayFirst: mondayFirst),
    ZoneUnit.month => DateTime(d.year, d.month),
    ZoneUnit.quarter => DateTime(d.year, (d.month - 1) ~/ 3 * 3 + 1),
    ZoneUnit.year => DateTime(d.year),
  };
  DateTime next(DateTime d, ZoneUnit u) => switch (u) {
    ZoneUnit.week => DateTime(d.year, d.month, d.day + 7),
    ZoneUnit.month => DateTime(d.year, d.month + 1),
    ZoneUnit.quarter => DateTime(d.year, d.month + 3),
    ZoneUnit.year => DateTime(d.year + 1),
  };
  List<DateTime> starts(ZoneUnit u) => [
    for (var d = startOf(first, u); !d.isAfter(last); d = next(d, u)) d,
  ];
  final unit = ZoneUnit.values.firstWhere(
    (u) => starts(u).length <= AnalysisView.zonePeriodsMax,
    orElse: () => ZoneUnit.year,
  );
  final periods = {for (final s in starts(unit)) s: List<double>.filled(5, 0)};
  final z = db.hrZoneSummaries;
  final end = DateTime(last.year, last.month, last.day + 1);
  for (final r
      in await (db.select(z)..where(
            (t) =>
                t.startDate.isBiggerOrEqualValue(startOf(first, unit)) &
                t.startDate.isSmallerThanValue(end) &
                t.duplicate.not(),
          ))
          .get()) {
    final into = periods[startOf(r.startDate.toLocal(), unit)];
    if (into == null) continue;
    try {
      final secs = (jsonDecode(r.zoneSecondsJson) as List).cast<num>();
      for (var i = 0; i < 5 && i < secs.length; i++) {
        into[i] += secs[i].toDouble();
      }
    } on Object {
      // A summary that does not read is left out.
    }
  }
  return (
    unit: unit,
    periods: [for (final e in periods.entries) ZoneWeek(e.key, e.value)],
  );
}
