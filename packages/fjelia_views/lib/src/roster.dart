import 'package:fjelia_core/services/compliance.dart';
import 'package:fjelia_core/services/readiness.dart';
import 'package:fjelia_core/services/training_form.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_core/utils/days.dart';

import 'calendar.dart';
import 'athlete_snapshot.dart' show bodyAlerts;
import 'diary.dart';
import 'health.dart';
import 'today.dart';
import 'team.dart';

/// Why a coach should look at an athlete, the most urgent first.
enum AthleteAlert {
  /// Today's morning check says recover.
  redReadiness,

  /// Form is deep in fatigue.
  veryFatigued,

  /// HRV clearly below the week before.
  lowHrv,

  /// Resting heart rate clearly above the week before.
  highRestingHr,

  /// Little sleep over the last nights.
  shortSleep,

  /// Fitness rising faster than is safe.
  fastRamp,

  /// Two or more sessions missed in the last seven days.
  missedSessions,

  /// Nothing recorded for more than four days.
  quiet,
}

/// One day of an athlete's roster row.
class RosterDay {
  const RosterDay(this.date, this.compliance, [this.missed = const []]);
  final DateTime date;

  /// How each of the day's sessions and activities went, or will.
  final List<Compliance> compliance;

  /// The titles of the day's missed sessions, to say which.
  final List<String> missed;
}

/// One athlete in a coach's roster.
class AthleteSummary {
  const AthleteSummary({
    required this.name,
    required this.past,
    required this.ahead,
    required this.form,
    required this.formStatus,
    required this.alerts,
    this.health,
    this.training,
    this.readiness,
    this.lastActivity,
    this.latestNote,
    this.nextGoal,
  });

  final String name;

  /// The last seven days, oldest first, today last.
  final List<RosterDay> past;

  /// The next seven days.
  final List<RosterDay> ahead;
  final double form;
  final FormStatus formStatus;
  final TeamHealth? health;
  final TeamTraining? training;
  final ReadinessLevel? readiness;
  final DateTime? lastActivity;

  /// The newest thing the athlete wrote.
  final DiaryEntry? latestNote;
  final GoalView? nextGoal;
  final Set<AthleteAlert> alerts;

  int get missed => past
      .expand((d) => d.compliance)
      .where((c) => c == Compliance.missed)
      .length;
}

/// The roster row of the athlete whose data is in [db].
Future<AthleteSummary> loadAthleteSummary(
  AppDatabase db,
  String name, {
  DateTime? now,
  bool includeHealth = false,
  bool includeTraining = false,
}) async {
  final today = dayOf(now ?? DateTime.now());
  final from = DateTime(today.year, today.month, today.day - 6);
  final view = await loadCalendar(
    db,
    start: from,
    weeks: 2,
    focusStart: from,
    focusEnd: DateTime(today.year, today.month, today.day + 8),
    now: now,
  );
  final days = [
    for (final d in view.weeks.expand((w) => w.days))
      RosterDay(
        d.date,
        [
          for (final e in d.entries)
            ?switch (e) {
              SessionEntry(:final compliance) => compliance,
              ActivityEntry(:final compliance) => compliance,
              _ => null,
            },
        ],
        [
          for (final e in d.entries)
            if (e case SessionEntry(
              :final session,
              compliance: Compliance.missed,
            ))
              session.title,
        ],
      ),
  ];
  final todayView = await loadToday(db, now: now);
  final notes = await loadDiary(db);
  final activities = todayView.recent;
  final last = activities.isEmpty ? null : activities.first.start;
  final past = days.take(7).toList();
  final missed = past
      .expand((d) => d.compliance)
      .where((c) => c == Compliance.missed)
      .length;
  final health = await loadHealth(db, days: 14, now: now);
  final readiness = todayView.readiness?.level;
  final formStatus = todayView.load.status;
  return AthleteSummary(
    name: name,
    past: past,
    ahead: days.skip(7).take(7).toList(),
    form: todayView.load.tsb,
    formStatus: formStatus,
    health: includeHealth ? await teamHealth(db, health, todayView) : null,
    training: includeTraining ? await teamTraining(db, todayView) : null,
    readiness: readiness,
    lastActivity: last,
    latestNote: notes.isEmpty ? null : notes.first,
    nextGoal: todayView.nextGoal,
    alerts: {
      if (missed >= 2) AthleteAlert.missedSessions,
      if (readiness == ReadinessLevel.red) AthleteAlert.redReadiness,
      if (formStatus == FormStatus.veryFatigued) AthleteAlert.veryFatigued,
      if (last == null || today.difference(dayOf(last)).inDays > 4)
        AthleteAlert.quiet,
      ...bodyAlerts(
        hrv: health.hrv,
        restingHr: health.restingHr,
        sleepHours: health.sleepHours,
        form: todayView.form,
        today: today,
      ),
    },
  );
}
