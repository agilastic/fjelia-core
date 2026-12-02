import 'package:drift/drift.dart';
import 'package:fjelia_core/services/activity_kind.dart';
import 'package:fjelia_core/services/training_form.dart';
import 'package:fjelia_core/utils/days.dart';
import 'package:fjelia_data/database.dart';

import 'activities.dart';
import 'health.dart';
import 'insights.dart';
import 'roster.dart';

/// A first impression of the athlete for Today, for themselves and their
/// coach: body signals against their own baseline, what the last four weeks
/// held, how well the plan was followed, the fitness markers, and what needs
/// attention.
class AthleteSnapshot {
  const AthleteSnapshot({
    required this.hrv,
    required this.restingHr,
    required this.sleepHours,
    required this.weight,
    required this.weeks,
    required this.sportMix,
    required this.attention,
    this.sleepNeed,
    this.thresholds,
    this.vo2max,
    this.vo2maxCycling,
  });

  /// How many days the body signals cover.
  static const days = 28;

  final HealthMetric hrv, restingHr, sleepHours, weight;
  final SleepNeed? sleepNeed;

  /// The last four weeks of plan against done, this week last.
  final List<RosterWeek> weeks;

  /// Time per sport over the last [days] days, the most first.
  final List<(ActivityKind, Duration)> sportMix;
  final AthleteThreshold? thresholds;
  final double? vo2max, vo2maxCycling;

  /// What the athlete or coach should look at, the most urgent first.
  final List<AthleteAlert> attention;

  /// Sessions done of those planned in the finished weeks, percent; null
  /// without a plan.
  int? get adherence {
    final past = weeks.take(weeks.length - 1);
    final planned = past.fold(0, (s, w) => s + w.plannedSessions);
    if (planned == 0) return null;
    final done = past.fold(0, (s, w) => s + w.completedSessions);
    return (done / planned * 100).round().clamp(0, 100);
  }
}

/// The body-signal alerts: HRV more than 12 % below the week before,
/// resting heart rate 5 bpm or more above it, under 6 h of sleep on average
/// over the last three nights, and fitness rising more than 8 in a week.
Set<AthleteAlert> bodyAlerts({
  required HealthMetric hrv,
  required HealthMetric restingHr,
  required HealthMetric sleepHours,
  required List<FormPoint> form,
  required DateTime today,
}) {
  bool recent((DateTime, double)? v) =>
      v != null && today.difference(v.$1).inDays <= 1;
  final hrvBefore = hrv.weekBefore, rhrBefore = restingHr.weekBefore;
  final nights = sleepHours.series
      .where((n) => today.difference(n.$1).inDays < 3)
      .map((n) => n.$2)
      .toList();
  final n = form.length;
  final ramp = n < 8 ? 0.0 : form[n - 1].ctl - form[n - 8].ctl;
  return {
    if (recent(hrv.latest) &&
        hrvBefore != null &&
        hrv.latest!.$2 < hrvBefore * 0.88)
      AthleteAlert.lowHrv,
    if (recent(restingHr.latest) &&
        rhrBefore != null &&
        restingHr.latest!.$2 >= rhrBefore + 5)
      AthleteAlert.highRestingHr,
    if (nights.length >= 2 &&
        nights.reduce((a, b) => a + b) / nights.length < 6)
      AthleteAlert.shortSleep,
    if (ramp > 8) AthleteAlert.fastRamp,
  };
}

Future<AthleteSnapshot> loadAthleteSnapshot(
  AppDatabase db, {
  DateTime? now,
  bool mondayFirst = true,
}) async {
  final today = dayOf(now ?? DateTime.now());
  final health = await loadHealth(db, days: AthleteSnapshot.days, now: now);
  final summary = await loadAthleteSummary(db, '', now: now);
  final weeks = await loadPlannedVsDone(
    db,
    weeks: 4,
    mondayFirst: mondayFirst,
    now: now,
  );
  final since = DateTime(
    today.year,
    today.month,
    today.day - AthleteSnapshot.days + 1,
  );
  final mix = <ActivityKind, Duration>{};
  for (final a in await readActivityItems(db, since: since)) {
    mix[a.kind] = (mix[a.kind] ?? Duration.zero) + a.duration;
  }
  Future<WellnessRecord?> newestWith(
    Expression<bool> Function($WellnessRecordsTable) has,
  ) =>
      (db.select(db.wellnessRecords)
            ..where(has)
            ..orderBy([(r) => OrderingTerm.desc(r.date)])
            ..limit(1))
          .getSingleOrNull();
  return AthleteSnapshot(
    hrv: health.hrv,
    restingHr: health.restingHr,
    sleepHours: health.sleepHours,
    weight: health.weight,
    sleepNeed: health.sleepNeed,
    weeks: weeks,
    sportMix: [for (final e in mix.entries) (e.key, e.value)]
      ..sort((a, b) => b.$2.compareTo(a.$2)),
    thresholds: await (db.select(
      db.athleteThresholds,
    )..where((t) => t.athleteId.equals('self'))).getSingleOrNull(),
    vo2max: (await newestWith((r) => r.vo2max.isNotNull()))?.vo2max,
    vo2maxCycling: (await newestWith((r) => r.vo2maxCycling.isNotNull()))
        ?.vo2maxCycling,
    attention: AthleteAlert.values.where(summary.alerts.contains).toList(),
  );
}
