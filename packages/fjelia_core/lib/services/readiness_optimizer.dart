/// What the morning readiness makes of today, with the week in view: a key
/// session (intervals, tempo, long) goes to the next day that suits it and
/// an easy session from there comes to today, or it becomes an easy run
/// when no day suits; an easy session stays as it is; strength loses sets;
/// red advises recovery or rest. Only proposed: the athlete decides.
///
/// 16 Dec 2026: the rule before cut every session by 15 % (a 6 × 2 min
/// fartlek by one repetition, 49 → 45 min), which spared nothing and spoiled
/// the key session. Pure computation.
library;

import '../models/plan_views.dart';
import '../models/strength_workout.dart' show isStrengthSport;
import 'plan_workout_builder.dart';
import 'readiness.dart';
import 'session_adaptation.dart';
import 'workout_semantics.dart';

/// How far ahead a key session may be moved.
const readinessMoveDays = 6;

/// A session at least this long counts as a long one (a key session).
const readinessLongMinutes = 100;

/// Minutes in zone 4 or above that make a session a key session.
const readinessHardMinutes = 4;

/// What happens to one of today's sessions.
enum ReadinessMove {
  /// Stays as planned.
  keep,

  /// Goes to [ReadinessStep.moveTo]; [ReadinessStep.swapIn] comes to today.
  move,

  /// The same session, changed ([ReadinessStep.change]): fewer sets, an easy
  /// run instead of intervals, recovery or rest.
  change,
}

/// One of today's sessions, as readiness would have it.
class ReadinessStep {
  const ReadinessStep.keep(this.session)
    : move = ReadinessMove.keep,
      change = null,
      moveTo = null,
      swapIn = null;
  const ReadinessStep.changed(this.session, SessionChange this.change)
    : move = ReadinessMove.change,
      moveTo = null,
      swapIn = null;
  const ReadinessStep.moved(this.session, DateTime this.moveTo, {this.swapIn})
    : move = ReadinessMove.move,
      change = null;

  final PlannedSessionView session;
  final ReadinessMove move;
  final SessionChange? change;
  final DateTime? moveTo;

  /// The easy session from [moveTo] that comes to today in its place.
  final PlannedSessionView? swapIn;
}

/// Whether [s] is a key session: tempo or harder as its main zone (3 and
/// up), hard minutes (zone 4 or above) or a long endurance session.
/// Strength never is.
bool isKeySession(PlannedSessionView s) {
  if (isStrengthSport(s.sport)) return false;
  if (s.primaryZone >= 3) return true;
  if (s.plannedDurationMin >= readinessLongMinutes) return true;
  final w = WorkoutSemantics.of(s.stepsJson, sport: s.sport);
  var hard = 0.0;
  for (final MapEntry(key: zone, value: seconds) in w.zoneSeconds.entries) {
    if (zone >= 4) hard += seconds;
  }
  return hard >= readinessHardMinutes * 60;
}

DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

/// Today's [today] sessions as [readiness] would have them, with the
/// sessions of the next days in [ahead] (planned ones; others are ignored),
/// the athlete's rest weekdays ([restWeekdays], 1 = Monday) and race days
/// ([raceDays]). Empty when readiness is green or nothing would change.
List<ReadinessStep> optimizeReadinessDay({
  required DateTime day,
  required ReadinessResult readiness,
  required List<PlannedSessionView> today,
  List<PlannedSessionView> ahead = const [],
  Set<int> restWeekdays = const {},
  List<DateTime> raceDays = const [],
}) {
  if (readiness.level == ReadinessLevel.green) return const [];
  final red = readiness.level == ReadinessLevel.red;
  final rest = red && readiness.severity == TrainingSeverity.rest;
  final start = _day(day);
  final races = {for (final r in raceDays) _day(r)};
  final open = [
    for (final s in ahead)
      if (s.status == 'planned' && _day(s.sessionDate).isAfter(start)) s,
  ];
  List<PlannedSessionView> on(DateTime d) => [
    for (final s in open)
      if (_day(s.sessionDate) == d) s,
  ];
  final taken = <DateTime>{};
  final swapped = <String>{};

  /// The first day ahead that suits a key session: a training
  /// day without a key session, none the day before or after, no race in
  /// the two days after; with one easy session to swap, or none.
  ({DateTime day, PlannedSessionView? swap})? slotFor() {
    for (var i = 1; i <= readinessMoveDays; i++) {
      final d = DateTime(start.year, start.month, start.day + i);
      if (taken.contains(d) || restWeekdays.contains(d.weekday)) continue;
      if (races.contains(d) ||
          races.contains(d.add(const Duration(days: 1))) ||
          races.contains(d.add(const Duration(days: 2)))) {
        continue;
      }
      final there = on(d);
      if (there.any(isKeySession)) continue;
      // A key session the day before or after, planned or moved there now
      // (tomorrow's day before is today, which the key session leaves).
      final before = DateTime(d.year, d.month, d.day - 1);
      final after = DateTime(d.year, d.month, d.day + 1);
      if (i > 1 && (taken.contains(before) || on(before).any(isKeySession))) {
        continue;
      }
      if (taken.contains(after) || on(after).any(isKeySession)) continue;
      final easy = [
        for (final s in there)
          if (!isStrengthSport(s.sport) && !swapped.contains(s.id)) s,
      ];
      if (there.length > 1) continue;
      return (day: d, swap: easy.isEmpty ? null : easy.first);
    }
    return null;
  }

  final steps = <ReadinessStep>[];
  for (final s in today) {
    if (s.status != 'planned' && s.status != 'adapted') continue;
    if (rest) {
      final c = ReadinessAdaptation.change(s, readiness);
      steps.add(
        c == null ? ReadinessStep.keep(s) : ReadinessStep.changed(s, c),
      );
      continue;
    }
    if (isKeySession(s) && s.status == 'planned') {
      final slot = slotFor();
      if (slot != null) {
        taken.add(slot.day);
        if (slot.swap case final w?) swapped.add(w.id);
        steps.add(ReadinessStep.moved(s, slot.day, swapIn: slot.swap));
        continue;
      }
      steps.add(
        ReadinessStep.changed(s, red ? _recovery(s, readiness) : _easy(s)),
      );
      continue;
    }
    if (isStrengthSport(s.sport) || red) {
      final c = ReadinessAdaptation.change(s, readiness);
      steps.add(
        c == null ? ReadinessStep.keep(s) : ReadinessStep.changed(s, c),
      );
      continue;
    }
    // An easy session on a yellow day: easy already.
    steps.add(ReadinessStep.keep(s));
  }
  return steps.every((x) => x.move == ReadinessMove.keep) ? const [] : steps;
}

/// [s] as an easy session of the same sport and length (zone 2).
SessionChange _easy(PlannedSessionView s) {
  final minutes = s.plannedDurationMin.clamp(20, 75);
  final steps = PlanWorkoutBuilder.steadySteps(minutes, 2);
  final w = WorkoutSemantics.of(steps, sport: s.sport);
  return SessionChange(
    rest: false,
    level: 1,
    duration: minutes,
    zone: 2,
    title: 'Easy ${ReadinessAdaptation.sportLabel(s.sport)} ($minutes min)',
    steps: steps,
    trimp: w.isEmpty ? null : w.legacyLoad.round(),
    notes:
        'Your recovery is not where a hard session needs it, and no later '
        'day this week suits it. Run easy today; the volume stays, the '
        'intensity goes.',
    shift: 2 - s.primaryZone,
  );
}

SessionChange _recovery(PlannedSessionView s, ReadinessResult readiness) =>
    ReadinessAdaptation.change(s, readiness) ?? _easy(s);
