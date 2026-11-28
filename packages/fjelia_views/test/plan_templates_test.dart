import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  late AppDatabase coach, ana;
  setUp(() {
    coach = AppDatabase(NativeDatabase.memory());
    ana = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() async {
    await coach.close();
    await ana.close();
  });

  Future<void> session(AppDatabase db, String id, DateTime day) => db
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
          title: 'Run $id',
          plannedDurationMin: 50,
          plannedTrimp: 50,
          sessionLevel: 2,
        ),
      );

  test('a block of weeks, kept and planned again from another start', () async {
    // Two weeks of the coach's own plan, Monday 2 November on.
    await session(coach, 'a', DateTime(2026, 11, 3));
    await session(coach, 'b', DateTime(2026, 11, 12));
    await session(coach, 'later', DateTime(2026, 11, 20));
    final id = await coach.savePlanTemplate(
      coach,
      name: 'Base block',
      start: DateTime(2026, 11, 2),
      weeks: 2,
    );
    final [kept] = await coach.planTemplates();
    expect(
      (kept.id, kept.name, kept.weeks, kept.sessions),
      (id, 'Base block', 2, 2),
    );

    // Ana is away on the second session's day: the first still plans.
    await ana
        .into(ana.absences)
        .insert(
          AbsencesCompanion.insert(
            kind: 'vacation',
            startDay: DateTime(2026, 12, 17),
            endDay: DateTime(2026, 12, 17),
            createdAt: DateTime(2026, 12),
          ),
        );
    final planned = await coach.applyPlanTemplate(
      id!,
      ana,
      start: DateTime(2026, 12, 7),
    );
    expect(planned, 1);
    final [s] = await ana.select(ana.trainingSessions).get();
    expect((s.title, s.sessionDate), ('Run a', DateTime(2026, 12, 8)));
    expect(s.modifiedBy, 'coach');

    expect(
      await coach.savePlanTemplate(
        coach,
        name: 'Empty',
        start: DateTime(2027),
        weeks: 1,
      ),
      isNull,
    );
    await coach.deletePlanTemplate(id);
    expect(await coach.planTemplates(), isEmpty);
  });
}
