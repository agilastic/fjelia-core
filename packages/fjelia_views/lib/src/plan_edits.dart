import 'dart:math';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';
import 'package:fjelia_core/services/strength/strength_templates.dart'
    show strengthTemplateById;
import 'package:fjelia_core/models/strength_workout.dart';
import 'package:fjelia_core/models/workout_draft.dart';
import 'package:fjelia_core/services/plan_workout_builder.dart';
import 'package:fjelia_core/services/season/goal_set.dart';
import 'package:fjelia_core/services/season/season_goal.dart';
import 'package:fjelia_core/services/strength/strength_plan_edits.dart';
import 'package:fjelia_core/services/workout_semantics.dart';
import 'package:fjelia_core/utils/week.dart';
import 'package:fjelia_data/database.dart';

import 'workout_replacement.dart';

import 'package:fjelia_core/utils/days.dart';

import 'strength_plans.dart';

/// The skip reasons a sport change records, the same as the phone's.
const replacedWithAnotherSport = 'Replaced with another sport';
const restInsteadOfReplacement = 'Rest recommended for replacement';

/// Why a plan edit was not made.
sealed class PlanEditRefused implements Exception {
  const PlanEditRefused();
}

/// The day belongs to an event: the race itself or the rest day before it.
class EventDayRefused extends PlanEditRefused {
  const EventDayRefused(this.event);
  final String event;
}

/// The athlete is away that day; [kind] is the absence's.
class AbsenceRefused extends PlanEditRefused {
  const AbsenceRefused(this.kind);
  final String kind;
}

/// The session is already done and stays where it was done.
class DoneRefused extends PlanEditRefused {
  const DoneRefused();
}

/// A plan edit one by one failed for [session]; nothing was changed.
class PlanShiftRefused extends PlanEditRefused {
  const PlanShiftRefused(this.session, this.reason);
  final String session;
  final PlanEditRefused reason;
}

/// Changes to planned sessions that only touch the database, shared by the
/// phone and the computer. The rules are the same wherever the athlete
/// edits: a session never lands on an event day or a day away, and a
/// done session stays where it was done. Telling watch platforms is the
/// phone's part and follows when it syncs.
class PlanEdits {
  PlanEdits(this.db, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;
  final AppDatabase db;

  /// Today, for which goals are still ahead; tests set their own.
  final DateTime Function() _clock;

  /// Every goal of the athlete, read once.
  Future<GoalSet> goalSet({String athleteId = 'self', DateTime? today}) async {
    final rows = await (db.select(
      db.raceGoals,
    )..where((t) => t.athleteId.equals(athleteId))).get();
    return GoalSet([
      for (final r in rows) SeasonGoal.fromRow(r),
    ], today: today ?? _clock());
  }

  /// Throws when nothing may be planned on [day].
  Future<void> checkDay(DateTime day, {GoalSet? goals}) async {
    final target = dayOf(day);
    // An event day, or the rest day before it, belongs to the event.
    final event = (goals ?? await goalSet()).eventBlocking(target);
    if (event != null) throw EventDayRefused(event.name);
    // Nor a day the athlete is ill, injured or away.
    final away = await db.absencesBetween(target, target);
    if (away.isNotEmpty) throw AbsenceRefused(away.first.kind);
  }

  Future<TrainingSession> session(String id) => (db.select(
    db.trainingSessions,
  )..where((t) => t.id.equals(id))).getSingle();

  Future<TrainingSession> moveDay(TrainingSession session, int days) {
    final d = session.sessionDate;
    return moveToDate(session, DateTime(d.year, d.month, d.day + days));
  }

  /// Moves a session to [day] (the date only; the steps stay as they are).
  /// The first date it was planned for is kept, and the week number follows
  /// the plan's calendar weeks.
  Future<TrainingSession> moveToDate(
    TrainingSession session,
    DateTime day, {
    GoalSet? goals,
  }) async {
    if (session.status == 'completed') throw const DoneRefused();
    final d = session.sessionDate;
    final target = dayOf(day);
    await checkDay(target, goals: goals);
    final week = await _week(session, target);
    await (db.update(
      db.trainingSessions,
    )..where((t) => t.id.equals(session.id))).write(
      TrainingSessionsCompanion(
        sessionDate: Value(target),
        sessionDateOriginal: Value(
          session.sessionDateOriginal ?? d.toIso8601String(),
        ),
        priorSessionDate: Value(d.toIso8601String()),
        weekNumber: Value(week),
        isMovedFromDifferentWeek: Value(week != session.weekNumber),
        dateModified: Value(DateTime.now()),
        modifiedBy: const Value('athlete'),
      ),
    );
    return this.session(session.id);
  }

  /// A copy of [session] on [day], planned and not yet done.
  Future<TrainingSession> copyToDate(
    TrainingSession session,
    DateTime day,
  ) async {
    final target = dayOf(day);
    await checkDay(target);
    final id = _newId();
    await db
        .into(db.trainingSessions)
        .insert(
          session
              .toCompanion(true)
              .copyWith(
                id: Value(id),
                sessionDate: Value(target),
                weekNumber: Value(await _week(session, target)),
                status: const Value('planned'),
                sessionDateOriginal: const Value(null),
                priorSessionDate: const Value(null),
                isMovedFromDifferentWeek: const Value(false),
                garminWorkoutId: const Value(null),
                garminAlternativeId: const Value(null),
                addedByAthlete: const Value(true),
                dateModified: Value(DateTime.now()),
                modifiedBy: const Value('athlete'),
              ),
        );
    return this.session(id);
  }

  /// [session], from another database (the coach's own, or another
  /// athlete's), planned on [day] in this database's active plan: a coach
  /// giving one session to several athletes. A strength session brings its
  /// exercises.
  Future<TrainingSession> copyFrom(
    AppDatabase source,
    TrainingSession session,
    DateTime day,
  ) async {
    final target = dayOf(day);
    await checkDay(target);
    final plan =
        await (db.select(db.trainingPlans)
              ..where(
                (p) => p.athleteId.equals('self') & p.status.equals('active'),
              )
              ..orderBy([(p) => OrderingTerm.desc(p.generatedAt)])
              ..limit(1))
            .getSingleOrNull();
    final id = _newId();
    await db
        .into(db.trainingSessions)
        .insert(
          session
              .toCompanion(true)
              .copyWith(
                id: Value(id),
                planId: Value(plan?.id ?? 'athlete'),
                athleteId: const Value('self'),
                sessionDate: Value(target),
                weekNumber: Value(
                  plan == null ? 1 : _weekFrom(plan.startDate, target),
                ),
                status: const Value('planned'),
                sessionDateOriginal: const Value(null),
                priorSessionDate: const Value(null),
                isMovedFromDifferentWeek: const Value(false),
                garminWorkoutId: const Value(null),
                garminAlternativeId: const Value(null),
                addedByAthlete: const Value(false),
                dateModified: Value(DateTime.now()),
                modifiedBy: const Value('coach'),
              ),
        );
    final strength = await StrengthPlans(source)
        .load(StrengthPlanOwner.session(session.id));
    if (strength != null) {
      await StrengthPlans(
        db,
      ).save(StrengthPlanOwner.session(id), strength.plan, expectedRevision: 0);
    }
    return this.session(id);
  }

  /// Removes a session, such as a copy the athlete made. A session the plan
  /// made is better marked as rest, so the plan knows it was let go.
  Future<void> delete(TrainingSession session) async {
    if (session.status == 'completed') throw const DoneRefused();
    await (db.delete(
      db.trainingSessions,
    )..where((t) => t.id.equals(session.id))).go();
  }

  /// Marks a planned session as rest, with [reason].
  Future<TrainingSession> markRest(
    TrainingSession session, {
    String reason = 'Marked as rest',
  }) async {
    if (session.status == 'completed') throw const DoneRefused();
    await db.transaction(() async {
      await (db.update(
        db.trainingSessions,
      )..where((t) => t.id.equals(session.id))).write(
        TrainingSessionsCompanion(
          status: const Value('skipped'),
          dateModified: Value(DateTime.now()),
          modifiedBy: const Value('athlete'),
        ),
      );
      await db
          .into(db.sessionActuals)
          .insertOnConflictUpdate(
            SessionActualsCompanion.insert(
              sessionId: session.id,
              skipReason: Value(reason),
            ),
          );
    });
    return this.session(session.id);
  }

  /// Replaces a planned session with [preview]'s workout in another sport,
  /// as the phone's Change Sport does: the original is skipped with
  /// [reason] and linked from the replacement, so [restore] takes the
  /// replacement away again. With [remainderLabel] and a partial
  /// replacement, the rest of the original is planned too, easy, in the
  /// original sport. Taking the original off a watch's calendar is the
  /// phone's part when it syncs.
  Future<TrainingSession> replaceWithSport(
    WorkoutReplacementPreview preview, {
    String reason = replacedWithAnotherSport,
    String? remainderLabel,
  }) async {
    final session = preview.source;
    if (!const {'planned', 'adapted'}.contains(session.status)) {
      throw StateError('Only a planned workout can be replaced.');
    }
    if (preview.targetSport == session.sport) {
      throw ArgumentError.value(
        preview.targetSport,
        'sport',
        'Choose another sport.',
      );
    }
    final now = DateTime.now();
    final id = const Uuid().v4();
    String titled(String label) =>
        '$label · '
        '${session.title.replaceFirst(RegExp(r'\s*\(\d+\s*min\)$'), '')}';
    final replacement = session
        .toCompanion(true)
        .copyWith(
          id: Value(id),
          sport: Value(preview.targetSport),
          title: Value(titled(preview.targetLabel)),
          sessionNotes: const Value(null),
          athleteNotes: const Value(null),
          warmUp: const Value(null),
          mainSet: const Value(null),
          coolDown: const Value(null),
          plannedDurationMin: Value(preview.durationMin),
          plannedTrimp: Value(preview.targetLoad),
          stepsJson: Value(preview.stepsJson),
          hrRangesJson: const Value(null),
          paceRangesJson: const Value(null),
          powerRangesJson: const Value(null),
          targetMetric: const Value(null),
          adaptationTrigger: const Value('athlete_replacement'),
          originalSessionId: Value(session.id),
          garminWorkoutId: const Value(null),
          garminAlternativeId: const Value(null),
          multiSportWorkoutId: const Value(null),
          status: const Value('planned'),
          createdByCoach: const Value(false),
          adjustedByCoach: const Value(false),
          addedByAthlete: const Value(true),
          dateModified: Value(now),
          modifiedBy: const Value('athlete'),
        );
    await db.transaction(() async {
      await (db.update(
        db.trainingSessions,
      )..where((t) => t.id.equals(session.id))).write(
        TrainingSessionsCompanion(
          status: const Value('skipped'),
          dateModified: Value(now),
          modifiedBy: const Value('athlete'),
        ),
      );
      await db
          .into(db.sessionActuals)
          .insertOnConflictUpdate(
            SessionActualsCompanion.insert(
              sessionId: session.id,
              skipReason: Value(reason),
            ),
          );
      await db.into(db.trainingSessions).insert(replacement);
      if (remainderLabel != null && preview.isPartial) {
        await db
            .into(db.trainingSessions)
            .insert(
              replacement.copyWith(
                id: Value(const Uuid().v4()),
                sport: Value(preview.remainderSport),
                title: Value(titled(remainderLabel)),
                plannedDurationMin: Value(preview.remainderMin),
                plannedTrimp: Value(preview.remainderLoad),
                stepsJson: Value(preview.remainderStepsJson),
                // The rest is easy volume; the hard part went with the
                // replacement.
                primaryZone: Value(session.primaryZone.clamp(1, 2)),
              ),
            );
      }
    });
    return this.session(id);
  }

  /// Plans a skipped session again. A sport replacement made from it goes
  /// with the skip; one that is already done keeps the original skipped.
  Future<TrainingSession> restore(TrainingSession session) async {
    if (session.status != 'skipped') return session;
    final replacements =
        await (db.select(db.trainingSessions)..where(
              (t) =>
                  t.originalSessionId.equals(session.id) &
                  t.adaptationTrigger.equals('athlete_replacement'),
            ))
            .get();
    for (final r in replacements) {
      final actual = await (db.select(
        db.sessionActuals,
      )..where((t) => t.sessionId.equals(r.id))).getSingleOrNull();
      if (r.status == 'completed' || actual?.completedAt != null) {
        throw StateError('The replacement workout is already done.');
      }
    }
    await db.transaction(() async {
      for (final r in replacements) {
        await (db.delete(
          db.sessionActuals,
        )..where((t) => t.sessionId.equals(r.id))).go();
        await (db.delete(
          db.trainingSessions,
        )..where((t) => t.id.equals(r.id))).go();
      }
      final actual = await (db.select(
        db.sessionActuals,
      )..where((t) => t.sessionId.equals(session.id))).getSingleOrNull();
      if (actual != null && actual.completedAt == null) {
        await (db.delete(
          db.sessionActuals,
        )..where((t) => t.sessionId.equals(session.id))).go();
      }
      await (db.update(
        db.trainingSessions,
      )..where((t) => t.id.equals(session.id))).write(
        TrainingSessionsCompanion(
          status: const Value('planned'),
          dateModified: Value(DateTime.now()),
          modifiedBy: const Value('athlete'),
        ),
      );
    });
    return this.session(session.id);
  }

  Future<TrainingSession> setNotes(
    TrainingSession session,
    String notes,
  ) async {
    await (db.update(
      db.trainingSessions,
    )..where((t) => t.id.equals(session.id))).write(
      TrainingSessionsCompanion(
        athleteNotes: Value(notes.trim().isEmpty ? null : notes.trim()),
        dateModified: Value(DateTime.now()),
        modifiedBy: const Value('athlete'),
      ),
    );
    return this.session(session.id);
  }

  /// Turns an outdoor session into its indoor form (treadmill, trainer) or
  /// back. The steps stay.
  Future<TrainingSession> setIndoor(
    TrainingSession session,
    bool indoor,
  ) async {
    if (session.indoor == indoor) return session;
    await (db.update(
      db.trainingSessions,
    )..where((t) => t.id.equals(session.id))).write(
      TrainingSessionsCompanion(
        indoor: Value(indoor),
        dateModified: Value(DateTime.now()),
        modifiedBy: const Value('athlete'),
      ),
    );
    return this.session(session.id);
  }

  /// Sets the main target of a ride, `hr` or `power`. The steps keep their
  /// zones and the other value stays in the step note.
  Future<TrainingSession> setTargetMetric(
    TrainingSession session,
    String metric,
  ) async {
    if (session.targetMetric == metric) return session;
    await (db.update(
      db.trainingSessions,
    )..where((t) => t.id.equals(session.id))).write(
      TrainingSessionsCompanion(
        targetMetric: Value(metric),
        dateModified: Value(DateTime.now()),
        modifiedBy: const Value('athlete'),
      ),
    );
    return this.session(session.id);
  }

  /// Moves every session of [planId] from [from] on by [days], as one
  /// piece: when one of them cannot go (an event day, a day away), none
  /// moves. Done sessions stay. Returns how many moved.
  Future<int> shiftPlan(String planId, int days, {required DateTime from}) =>
      db.transaction(() async {
        final start = dayOf(from);
        final sessions =
            await (db.select(db.trainingSessions)..where(
                  (t) =>
                      t.planId.equals(planId) &
                      t.sessionDate.isBiggerOrEqualValue(start) &
                      t.status.isIn(const ['planned', 'adapted', 'skipped']),
                ))
                .get();
        final goals = await goalSet();
        for (final s in sessions) {
          final d = s.sessionDate.toLocal();
          try {
            await checkDay(
              DateTime(d.year, d.month, d.day + days),
              goals: goals,
            );
          } on PlanEditRefused catch (e) {
            throw PlanShiftRefused(s.title, e);
          }
        }
        for (final s in sessions) {
          await moveDay(s, days);
        }
        return sessions.length;
      });

  /// Copies the planned sessions of the week starting [from] into the week
  /// starting [to] (by default the following week). Days that cannot take
  /// one are left out. A local week can be 167 or 169 hours long.
  Future<List<TrainingSession>> copyWeek(DateTime from, [DateTime? to]) async {
    final start = dayOf(from);
    final end = DateTime(start.year, start.month, start.day + 7);
    final destination = to ?? end;
    final sessions =
        await (db.select(db.trainingSessions)
              ..where(
                (t) =>
                    t.athleteId.equals('self') &
                    t.sessionDate.isBiggerOrEqualValue(start) &
                    t.sessionDate.isSmallerThanValue(end) &
                    t.status.isIn(const ['planned', 'adapted', 'completed']),
              )
              ..orderBy([(t) => OrderingTerm(expression: t.sessionDate)]))
            .get();
    final copies = <TrainingSession>[];
    final offset = DateTime.utc(
      destination.year,
      destination.month,
      destination.day,
    ).difference(DateTime.utc(start.year, start.month, start.day)).inDays;
    for (final s in sessions) {
      final d = s.sessionDate.toLocal();
      try {
        copies.add(
          await copyToDate(s, DateTime(d.year, d.month, d.day + offset)),
        );
      } on PlanEditRefused {
        // That day cannot take it; the rest of the week still copies.
      }
    }
    return copies;
  }

  /// Replaces the steps of [session] with [draft]; its duration, main
  /// zone and load follow from the steps as the plan counts them.
  Future<TrainingSession> setSteps(
    TrainingSession session,
    WorkoutDraft draft,
  ) async {
    if (session.status == 'completed') throw const DoneRefused();
    final semantics = draft.semantics(sport: session.sport);
    await (db.update(
      db.trainingSessions,
    )..where((t) => t.id.equals(session.id))).write(
      TrainingSessionsCompanion(
        stepsJson: Value(draft.toStepsJson()),
        plannedDurationMin: Value(semantics.totalMinutes),
        plannedTrimp: Value(semantics.legacyLoad.round()),
        primaryZone: Value(semantics.dominantZone ?? session.primaryZone),
        dateModified: Value(DateTime.now()),
        modifiedBy: const Value('athlete'),
      ),
    );
    return this.session(session.id);
  }

  /// Puts a whole other workout in place of [session]'s: [draft]'s steps
  /// and, when given, another [title] and [sport] (a workout taken from the
  /// library). Its day and place in the plan stay; its duration, main zone
  /// and load follow from the steps.
  Future<TrainingSession> setWorkout(
    TrainingSession session, {
    required WorkoutDraft draft,
    String? title,
    String? sport,
  }) async {
    if (session.status == 'completed') throw const DoneRefused();
    final semantics = draft.semantics(sport: sport ?? session.sport);
    final name = title?.trim();
    await (db.update(
      db.trainingSessions,
    )..where((t) => t.id.equals(session.id))).write(
      TrainingSessionsCompanion(
        title: name == null || name.isEmpty
            ? const Value.absent()
            : Value(name),
        sport: sport == null ? const Value.absent() : Value(sport),
        stepsJson: Value(draft.toStepsJson()),
        plannedDurationMin: Value(semantics.totalMinutes),
        plannedTrimp: Value(semantics.legacyLoad.round()),
        primaryZone: Value(semantics.dominantZone ?? session.primaryZone),
        dateModified: Value(DateTime.now()),
        modifiedBy: const Value('athlete'),
      ),
    );
    return this.session(session.id);
  }

  /// Puts back the workout [before] had (an undo of [setWorkout]): name,
  /// sport, steps, duration, zone and load as they were.
  Future<TrainingSession> restoreWorkout(TrainingSession before) async {
    await (db.update(
      db.trainingSessions,
    )..where((t) => t.id.equals(before.id))).write(
      TrainingSessionsCompanion(
        title: Value(before.title),
        sport: Value(before.sport),
        stepsJson: Value(before.stepsJson),
        plannedDurationMin: Value(before.plannedDurationMin),
        plannedTrimp: Value(before.plannedTrimp),
        primaryZone: Value(before.primaryZone),
        dateModified: Value(DateTime.now()),
        modifiedBy: const Value('athlete'),
      ),
    );
    return session(before.id);
  }

  /// The library workout [templateId] was used once more: the library
  /// lists the most used first.
  Future<void> countLibraryUse(String templateId) async {
    final t = await (db.select(
      db.workoutTemplates,
    )..where((w) => w.id.equals(templateId))).getSingleOrNull();
    if (t == null) return;
    await (db.update(db.workoutTemplates)..where((w) => w.id.equals(t.id)))
        .write(WorkoutTemplatesCompanion(usageCount: Value(t.usageCount + 1)));
  }

  /// The steps of the library workout [templateId], to edit before they
  /// are planned; null when it has none or is gone.
  Future<({String name, String sport, WorkoutDraft draft})?> libraryWorkout(
    String templateId,
  ) async {
    final t = await (db.select(
      db.workoutTemplates,
    )..where((w) => w.id.equals(templateId))).getSingleOrNull();
    if (t == null) return null;
    final draft = WorkoutDraft.fromStepsJson(t.stepsJson);
    if (draft == null) return null;
    return (name: t.name, sport: t.sport, draft: draft);
  }

  /// A new workout of [sport] on [day], built from [draft]. It belongs to
  /// the active plan when there is one.
  /// A strength workout on [day] with [plan], kept in the strength plan
  /// store under the new session. Its planned time comes from the plan and
  /// its load counts that time at zone 3, as the season planner does.
  Future<TrainingSession> createStrength(
    DateTime day, {
    required String title,
    required StrengthWorkoutPlan plan,
  }) async {
    final minutes = strengthPlanMinutes(plan);
    final session = await create(
      day,
      sport: 'strength',
      title: title,
      draft: const WorkoutDraft([]),
    );
    await (db.update(
      db.trainingSessions,
    )..where((t) => t.id.equals(session.id))).write(
      TrainingSessionsCompanion(
        stepsJson: const Value(null),
        primaryZone: const Value(3),
        plannedDurationMin: Value(minutes),
        plannedTrimp: Value(
          (minutes * WorkoutSemantics.zoneWeights[2]).round(),
        ),
      ),
    );
    await StrengthPlans(db)
        .save(StrengthPlanOwner.session(session.id), plan, expectedRevision: 0);
    return this.session(session.id);
  }

  Future<TrainingSession> create(
    DateTime day, {
    required String sport,
    required String title,
    required WorkoutDraft draft,
  }) async {
    final target = dayOf(day);
    await checkDay(target);
    final plan =
        await (db.select(db.trainingPlans)
              ..where(
                (p) => p.athleteId.equals('self') & p.status.equals('active'),
              )
              ..orderBy([(p) => OrderingTerm.desc(p.generatedAt)])
              ..limit(1))
            .getSingleOrNull();
    final semantics = draft.semantics(sport: sport);
    final zone = semantics.dominantZone ?? 2;
    final id = _newId();
    await db
        .into(db.trainingSessions)
        .insert(
          TrainingSessionsCompanion.insert(
            id: id,
            planId: plan?.id ?? 'athlete',
            athleteId: 'self',
            sessionDate: target,
            sessionNumber: 1,
            weekNumber: plan == null ? 1 : _weekFrom(plan.startDate, target),
            sport: sport,
            sessionType: 'custom',
            phase: 'base',
            primaryZone: zone,
            title: title,
            plannedDurationMin: semantics.totalMinutes,
            plannedTrimp: semantics.legacyLoad.round(),
            sessionLevel: PlanWorkoutBuilder.sessionLevel(
              'custom',
              zone,
              'base',
            ),
            stepsJson: Value(draft.toStepsJson()),
            addedByAthlete: const Value(true),
            dateModified: Value(DateTime.now()),
            modifiedBy: const Value('athlete'),
          ),
        );
    return session(id);
  }

  /// Keeps [draft] in the workout library as [name].
  Future<String> saveToLibrary({
    required String name,
    required String sport,
    required WorkoutDraft draft,
    String description = '',
  }) async {
    final semantics = draft.semantics(sport: sport);
    final id = _newId();
    await db
        .into(db.workoutTemplates)
        .insert(
          WorkoutTemplatesCompanion.insert(
            id: id,
            sport: sport,
            sessionType: 'custom',
            targetPhase: 'any',
            name: name,
            description: description,
            stepsJson: draft.toStepsJson(),
            parameterizedFor: 'self',
            estimatedDurationMin: semantics.totalMinutes,
            estimatedTss: semantics.legacyLoad.round(),
            source: 'athlete',
            createdAt: DateTime.now(),
          ),
        );
    return id;
  }

  /// Plans the library workout [templateId] on [day]; [from] is the
  /// database whose library holds it (a coach's own, for an athlete's
  /// plan), this one when left out.
  Future<TrainingSession> planFromLibrary(
    String templateId,
    DateTime day, {
    AppDatabase? from,
  }) async {
    final library = from ?? db;
    final t = await (library.select(
      library.workoutTemplates,
    )..where((w) => w.id.equals(templateId))).getSingle();
    // A strength workout is its programme session: its exercises and sets,
    // not the placeholder steps the library keeps for it.
    final programme = strengthTemplateById(t.subType);
    final made = programme != null
        ? await createStrength(day, title: t.name, plan: programme.build())
        : await create(
            day,
            sport: t.sport,
            title: t.name,
            draft:
                WorkoutDraft.fromStepsJson(t.stepsJson) ?? WorkoutDraft.starter,
          );
    await (library.update(library.workoutTemplates)
          ..where((w) => w.id.equals(t.id)))
        .write(WorkoutTemplatesCompanion(usageCount: Value(t.usageCount + 1)));
    return made;
  }

  int _weekFrom(DateTime planStart, DateTime target) {
    final anchor = weekStartOf(planStart);
    return (DateTime.utc(target.year, target.month, target.day)
                    .difference(
                      DateTime.utc(anchor.year, anchor.month, anchor.day),
                    )
                    .inDays ~/
                7 +
            1)
        .clamp(1, 156);
  }

  /// Calendar weeks from the plan's anchor, as the plan generator counts.
  Future<int> _week(TrainingSession session, DateTime target) async {
    final plan = await (db.select(
      db.trainingPlans,
    )..where((t) => t.id.equals(session.planId))).getSingleOrNull();
    if (plan == null) return session.weekNumber;
    final anchor = weekStartOf(plan.startDate);
    return (DateTime.utc(target.year, target.month, target.day)
                    .difference(
                      DateTime.utc(anchor.year, anchor.month, anchor.day),
                    )
                    .inDays ~/
                7 +
            1)
        .clamp(1, 156);
  }

  static final _random = Random.secure();

  static String _newId() {
    String hex(int bytes) => [
      for (var i = 0; i < bytes; i++)
        _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
    return '${hex(4)}-${hex(2)}-${hex(2)}-${hex(2)}-${hex(6)}';
  }
}
