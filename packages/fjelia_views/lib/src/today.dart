import 'package:drift/drift.dart';
import 'package:fjelia_core/services/readiness.dart';
import 'package:fjelia_core/services/training_form.dart';
import 'package:fjelia_core/utils/week.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_core/utils/days.dart';

import 'package:fjelia_core/services/training_load.dart' show trainingLoadScale;

import 'activities.dart';
import 'day_scores.dart';
import 'training_load.dart';

/// Calendar days from [from] to [to]; local days are 23 or 25 hours long
/// when the clocks change.
int _calendarDays(DateTime from, DateTime to) => DateTime.utc(
  to.year,
  to.month,
  to.day,
).difference(DateTime.utc(from.year, from.month, from.day)).inDays;

/// Session states that count as planned for a day; skipped and superseded
/// sessions do not.
const plannedSessionStates = ['planned', 'adapted', 'completed'];

/// The morning check as the phone worked it out.
class ReadinessView {
  const ReadinessView({
    required this.level,
    required this.computedAt,
    required this.flags,
    this.hrvToday,
    this.hrvDropPct,
    this.restingHrToday,
    this.restingHrElevation,
    this.sleepScore,
  });

  final ReadinessLevel level;
  final DateTime computedAt;

  /// What pulled readiness down.
  final Set<ReadinessFlag> flags;
  final double? hrvToday;

  /// Below the 7-day baseline, in percent; negative when above.
  final double? hrvDropPct;
  final double? restingHrToday;

  /// Above the 7-day baseline, in beats per minute.
  final double? restingHrElevation;
  final int? sleepScore;
}

enum ReadinessFlag { hrv, restingHr, sleep, battery, skinTemperature, fatigue }

/// One planned session.
class PlannedSession {
  const PlannedSession({
    required this.id,
    required this.title,
    required this.sport,
    required this.date,
    required this.durationMin,
    required this.zone,
    required this.load,
    required this.done,
    this.stepsJson,
  });

  final String id;
  final String title;
  final String sport;
  final DateTime date;
  final int durationMin;
  final int zone;
  final int load;
  final bool done;
  final String? stepsJson;
}

/// One day of the current week.
class WeekDay {
  const WeekDay(this.date, this.planned, this.activities);
  final DateTime date;
  final List<PlannedSession> planned;
  final List<ActivityItem> activities;
}

/// The current week: what was done against the plan.
class WeekProgress {
  const WeekProgress(this.days);
  final List<WeekDay> days;

  Duration get done => days
      .expand((d) => d.activities)
      .fold(Duration.zero, (s, a) => s + a.duration);
  Duration get planned => Duration(
    minutes: days.expand((d) => d.planned).fold(0, (s, p) => s + p.durationMin),
  );
  double get doneLoad =>
      days.expand((d) => d.activities).fold(0, (s, a) => s + a.load);
  int get plannedLoad =>
      days.expand((d) => d.planned).fold(0, (s, p) => s + p.load);
}

/// The next race goal.
class GoalView {
  const GoalView({
    required this.id,
    required this.name,
    required this.date,
    required this.daysToGo,
    required this.priority,
    required this.sport,
    required this.distanceMeters,
    this.targetSeconds,
  });

  final String id;
  final String name;
  final DateTime date;
  final int daysToGo;

  /// `A`, `B` or `C`.
  final String priority;
  final String sport;
  final double distanceMeters;
  final int? targetSeconds;
}

/// The phone's three rings at the top of Status: last night's sleep score,
/// the energy left and the day's load against its scale.
class DayStatus {
  const DayStatus({
    this.sleep,
    this.energy,
    required this.load,
    required this.loadScale,
  });

  /// 0–100; null without a night.
  final double? sleep;

  /// 0–100; null before the night's values are in.
  final double? energy;

  /// The day's load (TRIMP) and where its ring is full.
  final double load, loadScale;
}

/// Everything the Today screen shows.
class TodayView {
  const TodayView({
    required this.date,
    required this.load,
    required this.today,
    required this.week,
    required this.recent,
    required this.form,
    this.readiness,
    this.nextGoal,
    this.status,
  });

  /// Sleep, energy and load as the phone's Status shows them.
  final DayStatus? status;

  /// How many days of [form] Today shows.
  static const formDays = 90;

  final DateTime date;

  /// Null until the phone has done today's morning check.
  final ReadinessView? readiness;
  final TrainingLoadSummary load;

  /// Fitness, fatigue and form over the last [formDays] days.
  final List<FormPoint> form;

  /// Today's planned sessions.
  final List<PlannedSession> today;
  final WeekProgress week;
  final GoalView? nextGoal;

  /// The newest activities.
  final List<ActivityItem> recent;

  /// Nothing synced or recorded yet.
  bool get isEmpty =>
      readiness == null && !load.hasHistory && today.isEmpty && recent.isEmpty;
}

/// [mondayFirst] follows the athlete's calendar week setting.
Future<TodayView> loadToday(
  AppDatabase db, {
  DateTime? now,
  bool mondayFirst = true,
}) async {
  final date = dayOf(now ?? DateTime.now());
  final start = weekStartOf(date, mondayFirst: mondayFirst);
  final end = DateTime(start.year, start.month, start.day + 7);
  final history = await readTrainingLoadHistory(db, now: date);

  final s = db.trainingSessions;
  final sessions =
      await (db.select(s)
            ..where(
              (t) =>
                  t.athleteId.equals('self') &
                  t.sessionDate.isBiggerOrEqualValue(start) &
                  t.sessionDate.isSmallerThanValue(end) &
                  t.status.isIn(plannedSessionStates),
            )
            ..orderBy([
              (t) => OrderingTerm(expression: t.sessionDate),
              (t) => OrderingTerm(expression: t.sessionNumber),
            ]))
          .get();
  final planned = [
    for (final x in sessions)
      PlannedSession(
        id: x.id,
        title: x.title,
        sport: x.sport,
        date: dayOf(x.sessionDate.toLocal()),
        durationMin: x.plannedDurationMin,
        zone: x.primaryZone,
        load: x.plannedTrimp,
        done: x.status == 'completed',
        stepsJson: x.stepsJson,
      ),
  ];
  final recent = await readActivityItems(db, limit: 5);
  final thisWeek = await readActivityItems(db, since: start);
  final week = WeekProgress([
    for (var i = 0; i < 7; i++)
      () {
        final day = DateTime(start.year, start.month, start.day + i);
        return WeekDay(
          day,
          [
            for (final p in planned)
              if (p.date == day) p,
          ],
          [
            for (final a in thisWeek)
              if (dayOf(a.start) == day) a,
          ],
        );
      }(),
  ]);

  final goal =
      await (db.select(db.raceGoals)
            ..where(
              (g) =>
                  g.athleteId.equals('self') &
                  g.raceDate.isBiggerOrEqualValue(date),
            )
            ..orderBy([(g) => OrderingTerm(expression: g.raceDate)])
            ..limit(1))
          .getSingleOrNull();

  // The phone's Status rings, from the same calculation. The age only
  // splits the load into zones, which the rings do not show.
  final scores = await loadDayScores(db, date, age: 30, today: date);
  final summary = TrainingLoadSummary.of(history);
  final night = await db.getHrvForDate(date);
  final status = DayStatus(
    sleep: scores.sleep?.score.toDouble(),
    energy: night?.computedEnergie,
    load: scores.strain.score,
    loadScale: trainingLoadScale(scores.strain.score, summary.optimalHigh),
  );

  return TodayView(
    date: date,
    status: status,
    readiness: _readiness(
      await (db.select(db.dailyReadinessRecords)
            ..where(
              (r) =>
                  r.athleteId.equals('self') &
                  r.date.isBiggerOrEqualValue(date) &
                  r.date.isSmallerThanValue(date.add(const Duration(days: 1))),
            )
            ..orderBy([(r) => OrderingTerm.desc(r.computedAt)])
            ..limit(1))
          .getSingleOrNull(),
    ),
    load: summary,
    form: history.points.length > TodayView.formDays
        ? history.points.sublist(history.points.length - TodayView.formDays)
        : history.points,
    today: [
      for (final p in planned)
        if (p.date == date) p,
    ],
    week: week,
    nextGoal: goal == null
        ? null
        : GoalView(
            id: goal.id,
            name: goal.name,
            date: dayOf(goal.raceDate.toLocal()),
            daysToGo: _calendarDays(date, goal.raceDate.toLocal()),
            priority: goal.priority,
            sport: goal.primarySport,
            distanceMeters: goal.distanceM,
            targetSeconds: goal.targetFinishSeconds,
          ),
    recent: recent,
  );
}

ReadinessView? _readiness(DailyReadinessRecord? r) {
  if (r == null) return null;
  final level = ReadinessLevel.values.asNameMap()[r.level];
  if (level == null) return null;
  return ReadinessView(
    level: level,
    computedAt: r.computedAt.toLocal(),
    flags: {
      if (r.flagHrv) ReadinessFlag.hrv,
      if (r.flagHr) ReadinessFlag.restingHr,
      if (r.flagSleep) ReadinessFlag.sleep,
      if (r.flagBattery) ReadinessFlag.battery,
      if (r.flagSkinTemp) ReadinessFlag.skinTemperature,
      if (r.flagFatigue) ReadinessFlag.fatigue,
    },
    hrvToday: r.hrvToday,
    hrvDropPct: r.hrvDropPct,
    restingHrToday: r.restingHrToday,
    restingHrElevation: r.restingHrElevation,
    sleepScore: r.sleepScore,
  );
}
