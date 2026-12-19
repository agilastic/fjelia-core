import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_core/models/planned_workout_presentation.dart';
import 'package:fjelia_core/models/workout_profile.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  final date = DateTime(2026, 12, 16);
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  test('target choice and manual vs estimated FTP', () {
    expect(
      workoutUsesPower(sport: 'cycling', indoor: true, targetMetric: 'hr'),
      isFalse,
    );
    expect(
      workoutUsesPower(sport: 'cycling', indoor: false, bikeMetric: 'power'),
      isTrue,
    );
    expect(workoutUsesPower(sport: 'cycling', indoor: true), isTrue);
    expect(
      workoutUsesPower(sport: 'running', indoor: true, targetMetric: 'power'),
      isFalse,
    );
    expect(currentWorkoutFtp(200, 218.9), 200);
    expect(currentWorkoutFtp(null, 218.9), 219);
    expect(currentWorkoutFtp(null, null), isNull);
  });

  test(
    'execution stops at an unknown boundary and skips missing heart rate',
    () {
      const step = WorkoutBlock(seconds: 4, zone: 2, label: 'Work');
      final steps = executionSteps(
        [
          step,
          step,
          const WorkoutBlock(
            seconds: 5,
            zone: 1,
            label: 'Rest',
            estimated: true,
          ),
          step,
        ],
        [120, 140, double.nan, 0],
        [90, 115, 140, 155, 170],
      );
      expect(steps, hasLength(2));
      expect(steps.first.inZone, 1);
      expect(steps.first.measured, 2);
      expect(steps.first.meanHr, 130);
      expect(steps.last.inZone, isNull);
      expect(steps.last.meanHr, isNull);
    },
  );

  test(
    'linked workouts only, same-day search and pagination, form skips records',
    () async {
      for (final id in ['a', 'b', 'c']) {
        await db
            .into(db.activityRecords)
            .insert(
              ActivityRecordsCompanion.insert(
                activityId: id,
                name: 'Morning $id',
                type: 'running',
                startDate: date,
                durationSeconds: 2400,
                trainingLoad: const Value(48),
              ),
            );
      }
      await db
          .into(db.trainingSessions)
          .insert(
            TrainingSessionsCompanion.insert(
              id: 'session',
              planId: 'p',
              athleteId: 'self',
              sessionDate: date,
              sessionNumber: 1,
              weekNumber: 1,
              sport: 'running',
              sessionType: 'easy',
              phase: 'base',
              primaryZone: 2,
              title: 'Run',
              plannedDurationMin: 50,
              plannedTrimp: 50,
              sessionLevel: 2,
            ),
          );
      await db
          .into(db.sessionActuals)
          .insert(
            SessionActualsCompanion.insert(
              sessionId: 'session',
              activityId: const Value('b'),
              executionScore: const Value(87),
            ),
          );
      final linked = await loadExecutions(db, from: date, to: date);
      expect(linked.single.activity.id, 'b');
      expect(linked.single.actual.executionScore, 87);
      expect(
        (await readActivityItems(
          db,
          search: 'morning',
          limit: 1,
          offset: 1,
        )).single.id,
        'b',
      );
      expect(await readActivityItems(db, search: 'cycling'), isEmpty);
      final form = await loadAnalysis(db, part: AnalysisPart.form, now: date);
      expect(form.records, isEmpty);
      expect(form.activities, hasLength(3));
      expect(form.form.last.load, 144);
      final records = await loadAnalysis(
        db,
        part: AnalysisPart.records,
        now: date,
      );
      expect(records.form, isEmpty);
      expect(records.records[StatsSport.run]!.allTime.count, 3);
      final data = await loadCommandData(db, 'Ana', now: date);
      final row = commandRowFor(
        data,
        person: 'ana',
        name: 'Ana',
        now: date,
        lastSync: date,
        activities: false,
      );
      expect(row.recent, isEmpty);
      expect(row.weeks, isEmpty);
      expect(row.compliance7, isNull);
      expect(row.summary!.lastActivity, isNull);
      expect(row.summary!.past, isEmpty);
      expect(
        coachReviews([row], date).where((e) => e.activity != null),
        isEmpty,
      );
    },
  );

  test('review acknowledgements survive a new day but not a new message or another athlete', () async {
    CommandRow row(String person, DateTime at) => commandRowFor(
      null,
      person: person,
      name: 'Ana',
      waiting: 1,
      messageAt: at,
      now: date,
      lastSync: date,
    );
    CoachReviewItem event(String person, DateTime at) =>
        coachReviews([row(person, at)], date).single;
    final first = event('a', date);
    final marks = {first.key: -1};
    final tomorrow = date.add(const Duration(days: 1));
    expect(first.status(marks, tomorrow), ReviewStatus.reviewed);
    expect(event('a', tomorrow).status(marks, tomorrow), ReviewStatus.pending);
    expect(event('b', date).status(marks, date), ReviewStatus.pending);
    marks[first.key] = tomorrow.millisecondsSinceEpoch;
    expect(first.status(marks, date), ReviewStatus.later);
    expect(first.status(marks, tomorrow), ReviewStatus.pending);
  });

  test(
    'endurance compares full windows within each hour and skips missing speed',
    () {
      final windows = effortWindows([
        ...List.filled(3600, 4.0),
        ...List.filled(1800, 3.0),
      ]);
      expect(windows[600]!.best, 4);
      expect(windows[600]!.hours, [4, 3, 0]);
      expect(effortWindows([...List.filled(59, 4.0), double.nan]), isEmpty);
    },
  );

  test('running speed model and predictions require usable anchors', () {
    final item = ActivityItem(
      id: 'a',
      name: 'Run',
      sport: 'running',
      start: date,
      duration: const Duration(hours: 1),
      load: 50,
    );
    expect(
      EnduranceView([
        for (final t in [180, 300, 600, 1200])
          EnduranceEffort(t, 4 + 150 / t, item, const []),
      ]).criticalSpeed,
      closeTo(4, 0.001),
    );
    expect(const EnduranceView([]).criticalSpeed, isNull);
    const zero = StatsTotals(0, 0, 0, 0);
    const stats = SportStats(
      sport: StatsSport.run,
      last4PerWeek: zero,
      year: zero,
      allTime: zero,
      efforts: [BestEffort('5K', 5000, period: 1200)],
    );
    expect(stats.raceEstimates['10 km'], inInclusiveRange(2490, 2510));
  });
}
