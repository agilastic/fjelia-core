import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  late AppDatabase db;
  late PlanEdits edits;
  late TrainingSession original;
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    edits = PlanEdits(db);
    await db
        .into(db.trainingSessions)
        .insert(
          TrainingSessionsCompanion.insert(
            id: 'long',
            planId: 'p',
            athleteId: 'self',
            sessionDate: DateTime(2026, 12, 5),
            sessionNumber: 1,
            weekNumber: 1,
            sport: 'cycling_road',
            sessionType: 'long',
            phase: 'base',
            primaryZone: 3,
            title: 'Long Ride (160 min)',
            plannedDurationMin: 160,
            plannedTrimp: 200,
            sessionLevel: 2,
          ),
        );
    original = await edits.session('long');
  });
  tearDown(() => db.close());

  WorkoutReplacementPreview preview({int remainder = 0}) =>
      WorkoutReplacementPreview(
        source: original,
        targetSport: 'indoor_rowing',
        targetLabel: 'Indoor Rowing',
        objective: WorkoutObjective.longEndurance,
        durationMin: 60,
        targetLoad: 89,
        stepsJson: '[]',
        usedAthleteHistory: false,
        historyActivityCount: 0,
        historySampleCount: 0,
        warnings: const [],
        suggestRest: false,
        equivalentMin: 135,
        remainderMin: remainder,
        remainderSport: 'indoor_cycling',
        remainderLoad: 111,
        remainderStepsJson: '[{"zoneNumber": 2}]',
      );

  test(
    'the replacement is planned, linked, and the original skipped',
    () async {
      final r = await edits.replaceWithSport(preview());
      expect(r.sport, 'indoor_rowing');
      expect(r.title, 'Indoor Rowing · Long Ride');
      expect(r.plannedDurationMin, 60);
      expect(r.originalSessionId, 'long');
      expect(r.adaptationTrigger, 'athlete_replacement');
      final skipped = await edits.session('long');
      expect(skipped.status, 'skipped');
      final actual = await (db.select(
        db.sessionActuals,
      )..where((t) => t.sessionId.equals('long'))).getSingle();
      expect(actual.skipReason, replacedWithAnotherSport);
    },
  );

  test('a split plans the rest easy, and restore removes both', () async {
    await edits.replaceWithSport(
      preview(remainder: 100),
      remainderLabel: 'Indoor Cycling',
    );
    final linked = await (db.select(
      db.trainingSessions,
    )..where((t) => t.originalSessionId.equals('long'))).get();
    expect(linked, hasLength(2));
    final rest = linked.firstWhere((s) => s.sport == 'indoor_cycling');
    expect(rest.plannedDurationMin, 100);
    expect(rest.primaryZone, 2);

    final back = await edits.restore(await edits.session('long'));
    expect(back.status, 'planned');
    final all = await db.select(db.trainingSessions).get();
    expect(all.map((s) => s.id), ['long']);
  });

  test('a replacement already done keeps the original skipped', () async {
    final r = await edits.replaceWithSport(preview());
    await (db.update(db.trainingSessions)..where((t) => t.id.equals(r.id)))
        .write(const TrainingSessionsCompanion(status: Value('completed')));
    expect(
      () async => edits.restore(await edits.session('long')),
      throwsStateError,
    );
  });

  test('the sports offered instead', () {
    expect(replacementSportIds('running'), [
      'elliptical',
      'cycling_road',
      'indoor_cycling',
      'indoor_rowing',
    ]);
    expect(replacementSportIds('cycling_road', ['running']).first, 'running');
    expect(replacementSportIds('strength_training'), isEmpty);
    expect(supportsSportChange('yoga'), isFalse);
  });
}
