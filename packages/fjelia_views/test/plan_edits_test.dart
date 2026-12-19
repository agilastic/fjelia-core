import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_core/models/strength_workout.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  late AppDatabase db;
  late PlanEdits edits;
  final now = DateTime(2026, 11, 25, 9);
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    edits = PlanEdits(db, clock: () => now);
  });
  tearDown(() => db.close());

  Future<TrainingSession> session(
    String id,
    DateTime day, {
    String status = 'planned',
  }) async {
    await db
        .into(db.trainingSessions)
        .insert(
          TrainingSessionsCompanion.insert(
            id: id,
            planId: 'p',
            athleteId: 'self',
            sessionDate: day,
            sessionNumber: 1,
            weekNumber: 1,
            sport: 'running',
            sessionType: 'easy',
            phase: 'base',
            primaryZone: 2,
            title: 'Session $id',
            plannedDurationMin: 50,
            plannedTrimp: 50,
            sessionLevel: 2,
            status: Value(status),
          ),
        );
    return edits.session(id);
  }

  test(
    'a move keeps the first date and refuses days that cannot take it',
    () async {
      final s = await session('s', DateTime(2026, 11, 26));
      final moved = await edits.moveToDate(s, DateTime(2026, 11, 28));
      expect(moved.sessionDate, DateTime(2026, 11, 28));
      expect(moved.sessionDateOriginal, startsWith('2026-11-26'));
      expect(moved.modifiedBy, 'athlete');

      await db
          .into(db.absences)
          .insert(
            AbsencesCompanion.insert(
              kind: 'vacation',
              startDay: DateTime(2026, 11, 30),
              endDay: DateTime(2026, 12, 2),
              createdAt: now,
            ),
          );
      await expectLater(
        edits.moveToDate(moved, DateTime(2026, 12, 1)),
        throwsA(
          isA<AbsenceRefused>().having((e) => e.kind, 'kind', 'vacation'),
        ),
      );
      await db
          .into(db.raceGoals)
          .insert(
            RaceGoalsCompanion.insert(
              id: 'g',
              athleteId: 'self',
              name: 'Nikolauslauf',
              primarySport: 'running',
              distanceM: 10000,
              raceDate: DateTime(2026, 12, 6),
              priority: 'A',
              source: 'athlete',
              createdAt: now,
            ),
          );
      await expectLater(
        edits.moveToDate(moved, DateTime(2026, 12, 5)), // the day before
        throwsA(isA<EventDayRefused>()),
      );
      final done = await session(
        'd',
        DateTime(2026, 11, 24),
        status: 'completed',
      );
      await expectLater(
        edits.moveToDate(done, DateTime(2026, 11, 27)),
        throwsA(isA<DoneRefused>()),
      );
    },
  );

  test('copy, rest, restore and notes', () async {
    final s = await session('s', DateTime(2026, 11, 26));
    final copy = await edits.copyToDate(s, DateTime(2026, 11, 27));
    expect(copy.id, isNot('s'));
    expect(copy.title, 'Session s');
    expect(copy.addedByAthlete, isTrue);
    final rest = await edits.markRest(s);
    expect(rest.status, 'skipped');
    expect((await edits.restore(rest)).status, 'planned');
    expect(
      (await edits.setNotes(s, ' Legs heavy ')).athleteNotes,
      'Legs heavy',
    );
    await edits.delete(copy);
    expect(await db.select(db.trainingSessions).get(), hasLength(1));
  });

  test('a plan moves as one piece, or not at all', () async {
    for (var i = 0; i < 5; i++) {
      await session('s$i', DateTime(2026, 11, 26 + i * 2));
    }
    await session('done', DateTime(2026, 11, 24), status: 'completed');
    expect(await edits.shiftPlan('p', 7, from: DateTime(2026, 11, 25)), 5);
    final dates = [
      for (final s in await (db.select(
        db.trainingSessions,
      )..orderBy([(t) => OrderingTerm(expression: t.sessionDate)])).get())
        s.sessionDate.day,
    ];
    expect(dates, [24, 3, 5, 7, 9, 11]);
    await db
        .into(db.absences)
        .insert(
          AbsencesCompanion.insert(
            kind: 'illness',
            startDay: DateTime(2026, 12, 12),
            endDay: DateTime(2026, 12, 12),
            createdAt: now,
          ),
        );
    await expectLater(
      edits.shiftPlan('p', 3, from: DateTime(2026, 11, 25)),
      throwsA(isA<PlanShiftRefused>()),
    );
    final after = await (db.select(
      db.trainingSessions,
    )..orderBy([(t) => OrderingTerm(expression: t.sessionDate)])).get();
    expect([for (final s in after) s.sessionDate.day], dates); // unchanged
  });

  test(
    'a week copies into another, leaving out days that cannot take it',
    () async {
      await session('a', DateTime(2026, 11, 23));
      await session('b', DateTime(2026, 11, 25));
      await db
          .into(db.absences)
          .insert(
            AbsencesCompanion.insert(
              kind: 'vacation',
              startDay: DateTime(2026, 12, 2),
              endDay: DateTime(2026, 12, 2),
              createdAt: now,
            ),
          );
      final copies = await edits.copyWeek(
        DateTime(2026, 11, 23),
        DateTime(2026, 11, 30),
      );
      expect(copies.single.sessionDate, DateTime(2026, 11, 30));
    },
  );

  // Run with TZ=Europe/Berlin to cover both clock changes.
  for (final start in [DateTime(2026, 3, 23), DateTime(2026, 10, 19)]) {
    test(
      'copy week starting $start keeps weekdays and excludes next Monday',
      () async {
        DateTime day(int offset) =>
            DateTime(start.year, start.month, start.day + offset);
        await session('monday', start);
        await session('sunday', day(6));
        await session('next', day(7));
        final copies = await edits.copyWeek(start);
        expect(copies.map((s) => s.sessionDate), [day(7), day(13)]);
      },
    );
  }

  test('build a workout, save it to the library and plan it again', () async {
    const draft = WorkoutDraft([
      DraftStep(kind: DraftStepKind.warmup, zone: 1, seconds: 600),
      DraftRepeat(
        times: 4,
        steps: [
          DraftStep(kind: DraftStepKind.interval, zone: 4, seconds: 300),
          DraftStep(kind: DraftStepKind.recovery, zone: 1, seconds: 120),
        ],
      ),
      DraftStep(kind: DraftStepKind.cooldown, zone: 1, seconds: 300),
    ]);
    final made = await edits.create(
      DateTime(2026, 11, 27),
      sport: 'running',
      title: 'Threshold 4 × 5 min',
      draft: draft,
    );
    expect(made.plannedDurationMin, 43);
    expect(made.addedByAthlete, isTrue);
    expect(made.plannedTrimp, greaterThan(43));
    final shorter = await edits.setSteps(made, WorkoutDraft.starter);
    expect(shorter.plannedDurationMin, 45);
    expect(shorter.primaryZone, 2);

    final id = await edits.saveToLibrary(
      name: 'Threshold 4 × 5 min',
      sport: 'running',
      draft: draft,
    );
    final library = await loadWorkoutLibrary(db);
    expect(library['running']!.single.durationMin, 43);
    // Its steps for a preview, and what it is for, to group by.
    expect(library['running']!.single.stepsJson, isNotNull);
    expect(LibraryKind.of('key', 'tempo'), LibraryKind.tempo);
    expect(LibraryKind.of('long', 'endurance'), LibraryKind.endurance);
    expect(LibraryKind.of('key', 'str-bike-base-a'), LibraryKind.strength);
    expect(LibraryKind.of('assessment', null), LibraryKind.test);
    final planned = await edits.planFromLibrary(id, DateTime(2026, 12, 1));
    expect(planned.title, 'Threshold 4 × 5 min');
    expect(planned.sessionDate, DateTime(2026, 12, 1));

    // A coach's own library, planned into an athlete's database.
    final athlete = AppDatabase(NativeDatabase.memory());
    addTearDown(athlete.close);
    final given = await PlanEdits(athlete)
        .planFromLibrary(id, DateTime(2026, 12, 3), from: db);
    expect(given.title, 'Threshold 4 × 5 min');
    expect(await loadWorkoutLibrary(athlete), isEmpty);
    expect(
      (await db.select(db.workoutTemplates).getSingle()).usageCount,
      2,
      reason: 'counted in the library it came from',
    );
  });

  test('a coach gives a session to another athlete\'s plan', () async {
    final athlete = AppDatabase(NativeDatabase.memory());
    addTearDown(athlete.close);
    await athlete
        .into(athlete.trainingPlans)
        .insert(
          TrainingPlansCompanion.insert(
            id: 'ana-plan',
            athleteId: 'self',
            status: 'active',
            startDate: DateTime(2026, 11, 2),
            endDate: DateTime(2027, 3, 1),
            generatedAt: DateTime(2026, 11, 1),
          ),
        );
    final run = await session('s', DateTime(2026, 11, 26));
    final copy = await PlanEdits(athlete)
        .copyFrom(db, run, DateTime(2026, 11, 27));
    expect(copy.id, isNot('s'));
    expect(copy.planId, 'ana-plan');
    expect(copy.sessionDate, DateTime(2026, 11, 27));
    expect(copy.weekNumber, 4);
    expect((copy.title, copy.plannedDurationMin), ('Session s', 50));
    expect((copy.modifiedBy, copy.addedByAthlete), ('coach', false));
    // The coach's own plan keeps its session.
    expect((await edits.session('s')).sessionDate, DateTime(2026, 11, 26));

    // A strength session brings its exercises.
    final plan = const StrengthWorkoutPlan(blocks: [])
        .addExercise(builtInStrengthVariants.first);
    final lift = await edits.createStrength(
      DateTime(2026, 11, 26),
      title: 'Strength',
      plan: plan,
    );
    final given = await PlanEdits(athlete)
        .copyFrom(db, lift, DateTime(2026, 11, 28));
    final theirs = await StrengthPlans(athlete)
        .load(StrengthPlanOwner.session(given.id));
    expect(
      theirs!.plan.blocks.single.exercises.single.variantId,
      builtInStrengthVariants.first.id,
    );
  });

  test(
    'a planned workout replaced from the library, edited, and put back',
    () async {
      final s = await session('s', DateTime(2026, 12, 4));
      final ride = WorkoutDraft([
        const DraftStep(kind: DraftStepKind.warmup, zone: 1, seconds: 600),
        const DraftStep(kind: DraftStepKind.interval, zone: 3, seconds: 2400),
        const DraftStep(kind: DraftStepKind.cooldown, zone: 1, seconds: 600),
      ]);
      final id = await edits.saveToLibrary(
        name: 'Tempo Ride',
        sport: 'cycling',
        draft: ride,
      );
      final taken = (await edits.libraryWorkout(id))!;
      expect(taken.name, 'Tempo Ride');
      expect(taken.sport, 'cycling');
      expect(taken.draft.items, hasLength(3));

      final replaced = await edits.setWorkout(
        s,
        draft: taken.draft,
        title: taken.name,
        sport: taken.sport,
      );
      await edits.countLibraryUse(id);
      expect(replaced.title, 'Tempo Ride');
      expect(replaced.sport, 'cycling');
      expect(replaced.plannedDurationMin, 60);
      expect(replaced.primaryZone, 3);
      expect(replaced.sessionDate, s.sessionDate, reason: 'its day stays');
      expect((await loadWorkoutLibrary(db))['cycling']!.single.id, id);
      expect((await db.select(db.workoutTemplates).getSingle()).usageCount, 1);

      final back = await edits.restoreWorkout(s);
      expect(back.title, 'Session s');
      expect(back.sport, 'running');
      expect(back.plannedDurationMin, 50);
      expect(back.stepsJson, isNull);

      final done = await session(
        'd',
        DateTime(2026, 11, 20),
        status: 'completed',
      );
      expect(
        () => edits.setWorkout(done, draft: ride),
        throwsA(isA<DoneRefused>()),
      );
    },
  );

  test(
    'a strength workout from the library is planned with its exercises',
    () async {
      await db
          .into(db.workoutTemplates)
          .insert(
            WorkoutTemplatesCompanion.insert(
              id: 'fb',
              sport: 'strength',
              sessionType: 'key',
              subType: const Value('str-full-base-b'),
              targetPhase: 'base',
              name: 'Full-Body Strength B — Base',
              description: '',
              stepsJson: '[]',
              parameterizedFor: 'any',
              estimatedDurationMin: 50,
              estimatedTss: 8,
              source: 'fjelia',
              createdAt: DateTime(2026),
            ),
          );
      final s = await edits.planFromLibrary('fb', DateTime(2026, 12, 3));
      expect(s.sport, 'strength');
      expect(s.title, 'Full-Body Strength B — Base');
      final plan = (await StrengthPlans(
        db,
      ).load(StrengthPlanOwner.session(s.id)))!.plan;
      final names = [
        for (final b in plan.blocks)
          for (final e in b.exercises) e.name,
      ];
      expect(names, hasLength(5));
      expect(names.first, 'Deadlift');
    },
  );
}
