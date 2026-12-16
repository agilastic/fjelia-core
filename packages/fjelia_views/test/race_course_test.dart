import 'dart:convert';

import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_core/models/workout_nutrition.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

/// 10 km due north: 5 km up at 8 %, 5 km back down, a point every 25 m.
String gpx() {
  const metresPerDegree = 111195.0;
  final b = StringBuffer('<gpx version="1.1">');
  b.write(
    '<wpt lat="${5000 / metresPerDegree}" lon="0"><name>Top</name></wpt>',
  );
  b.write('<trk><name>Hill</name><trkseg>');
  for (var m = 0.0; m <= 10000; m += 25) {
    final ele = m <= 5000 ? 100 + m * 0.08 : 500 - (m - 5000) * 0.08;
    b.write(
      '<trkpt lat="${m / metresPerDegree}" lon="0"><ele>$ele</ele></trkpt>',
    );
  }
  return '$b</trkseg></trk></gpx>';
}

class _Texts implements NutritionTexts {
  @override
  dynamic noSuchMethod(Invocation i) => i.memberName.toString();
}

void main() {
  late AppDatabase db;
  final now = DateTime(2026, 11, 26);
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await db
        .into(db.raceGoals)
        .insert(
          RaceGoalsCompanion.insert(
            id: 'g1',
            athleteId: 'self',
            name: 'Hill Race',
            primarySport: 'trail_running',
            distanceM: 10000,
            raceDate: DateTime(2027, 3, 1),
            priority: 'A',
            source: 'manual',
            createdAt: now,
          ),
        );
  });
  tearDown(() => db.close());

  Future<void> run(String id, double grade, double pace) => db
      .into(db.activityRecords)
      .insert(
        ActivityRecordsCompanion.insert(
          activityId: id,
          name: 'Run',
          type: 'trail_running',
          startDate: now.subtract(const Duration(days: 3)),
          durationSeconds: 3600,
          metricsJson: Value(
            jsonEncode([
              for (var s = 0; s <= 3600; s += 10)
                {
                  't': s * 1000,
                  'd': s / pace * 1000,
                  'ele': s / pace * 1000 * grade,
                },
            ]),
          ),
        ),
      );

  test('a course is added, analysed and predicted from own runs', () async {
    final edits = RaceCourseEdits(db);
    await edits.setFromGpx('g1', gpx(), startAt: DateTime(2027, 3, 1, 8));
    await edits.setCheckpoints('g1', [
      CourseCheckpoint(name: 'Top', km: 5, cutoff: DateTime(2027, 3, 1, 9)),
    ]);
    // Without runs there is no own table, so no prediction.
    var view = (await loadRaceCourse(db, 'g1', now: now))!;
    expect(view.profile!.gain, closeTo(400, 10));
    expect(view.prediction, isNull);

    await run('flat', 0, 330);
    await run('hill', 0.08, 480);
    view = (await loadRaceCourse(db, 'g1', now: now))!;
    final legs = view.prediction!.legs;
    expect(legs.map((l) => l.to), ['Top', 'Finish']);
    // 5 km up at the own 8:00/km hill pace: about 40 minutes.
    expect(legs.first.seconds, closeTo(2400, 120));
    // Cut-off an hour after the start: about 20 minutes to spare.
    expect(view.marginAt(view.plan!.legs.first)!.inMinutes, closeTo(20, 3));

    // Three minutes at the aid station and fuel per leg at the Fuel
    // planning's hourly rates.
    await RaceCourseEdits(db)
        .setSettings('g1', const RacePlanSettings(stopMinutes: 3));
    view = (await loadRaceCourse(db, 'g1', now: now, texts: _Texts()))!;
    final plan = view.plan!;
    expect(plan.seconds, closeTo(view.prediction!.seconds + 180, 1));
    // Readiness from the two runs of the last eight weeks.
    expect(view.readiness!.runs, 2);
    expect(view.readiness!.courseClimb, closeTo(400, 10));
    // Not run yet: no result.
    expect(view.result, isNull);
    final fuel = view.fuelFor(plan.legs.first)!;
    expect(
      fuel.carbs,
      closeTo(view.fuel!.carbs * plan.legs.first.seconds / 3600, 0.1),
    );
    expect(fuel.fluid, greaterThan(0));
  });

  test('checkpoints come from the library\'s aid stations', () {
    final c = checkpointsFromLibrary([
      {'name': 'Les Contamines', 'km': 31.2, 'cutoff': '2026-08-28T22:30:00Z'},
      {'name': 'no distance'},
    ]);
    expect(c.single.name, 'Les Contamines');
    expect(c.single.cutoff, DateTime.utc(2026, 8, 28, 22, 30));
  });

  test(
    'race goals come soonest first, with whether they have a course',
    () async {
      await RaceCourseEdits(db).setFromGpx('g1', gpx());
      final goals = await loadRaceGoals(db, now: now);
      expect(goals.single.goal.name, 'Hill Race');
      expect(goals.single.hasCourse, isTrue);
    },
  );

  test('after the race: each checkpoint as planned and as run', () async {
    await db
        .into(db.raceGoals)
        .insert(
          RaceGoalsCompanion.insert(
            id: 'done',
            athleteId: 'self',
            name: 'Past Race',
            primarySport: 'trail_running',
            distanceM: 10000,
            raceDate: DateTime(2026, 11, 22),
            priority: 'B',
            source: 'manual',
            createdAt: now,
          ),
        );
    await RaceCourseEdits(db).setFromGpx('done', gpx());
    await run('flat', 0, 330);
    await run('hill', 0.08, 480);
    // The race itself: 10 km in 90 minutes on race day.
    await db
        .into(db.activityRecords)
        .insert(
          ActivityRecordsCompanion.insert(
            activityId: 'race',
            name: 'Past Race',
            type: 'trail_running',
            startDate: DateTime(2026, 11, 22, 9),
            durationSeconds: 5400,
            metricsJson: Value(
              jsonEncode([
                for (var s = 0; s <= 5400; s += 10)
                  {'t': s * 1000, 'd': s / 540 * 1000},
              ]),
            ),
          ),
        );
    final view = (await loadRaceCourse(db, 'done', now: now))!;
    final r = view.result!;
    expect(r.legs.map((l) => l.planned.leg.to), ['Top', 'Finish']);
    expect(r.seconds, 5400);
    expect(r.legs.first.arrival, closeTo(2700, 15));
  });

  test('a course shared with or found in the library keeps its file and '
      'notes the library race', () async {
    final edits = RaceCourseEdits(db);
    await edits.setFromGpx('g1', gpx());
    final before = await db.select(db.raceCourses).getSingle();
    expect(before.libraryRaceId, isNull);
    await edits.setLibraryRace('g1', 'race-42');
    final after = await db.select(db.raceCourses).getSingle();
    expect(after.libraryRaceId, 'race-42');
    expect(after.courseJson, before.courseJson);
    expect(after.source, before.source);
  });

  test('the crew card: when the runner is due and what to hand over', () async {
    await RaceCourseEdits(db)
        .setFromGpx('g1', gpx(), startAt: DateTime(2027, 3, 1, 8));
    await RaceCourseEdits(db).setCheckpoints('g1', [
      CourseCheckpoint(name: 'Top', km: 5, cutoff: DateTime(2027, 3, 1, 9)),
    ]);
    await run('flat', 0, 330);
    await run('hill', 0.08, 480);
    final view = (await loadRaceCourse(db, 'g1', now: now, texts: _Texts()))!;
    final rows = crewCardRows(view)!;
    expect(rows.map((r) => r.name), ['Top', 'Finish']);
    expect(rows.first.clock, isNotNull);
    // Under 75 minutes the Fuel planning gives no carbohydrate; the entry
    // is there all the same.
    expect(rows.first.handOver, isNotNull);
    expect(rows.last.handOver, isNull);
    final pdf = await crewCardPdf(
      view,
      _CrewTexts(),
      regular: ByteData.sublistView(
        File('fonts/NotoSans-Regular.ttf').readAsBytesSync(),
      ),
      bold: ByteData.sublistView(
        File('fonts/NotoSans-Bold.ttf').readAsBytesSync(),
      ),
    );
    expect(String.fromCharCodes(pdf!.take(5)), '%PDF-');
    final out = Platform.environment['CREW_CARD_OUT'];
    if (out != null) File(out).writeAsBytesSync(pdf);
  });
}

class _CrewTexts implements CrewCardTexts {
  @override
  String get checkpoint => 'Checkpoint';
  @override
  String get km => 'km';
  @override
  String get upDown => 'Up / Down';
  @override
  String get arrival => 'Due';
  @override
  String get cutoff => 'Cut-off';
  @override
  String get handOver => 'Hand over for the next leg';
  @override
  String get finish => 'Finish';
  @override
  String start(String time) => 'Start $time';
  @override
  String finishRange(String time, String from, String to) =>
      'Finish $time ($from–$to)';
  @override
  String ahead(String time) => '$time ahead';
  @override
  String late(String time) => '$time late';
  @override
  String fuel(int carbs, String litres, int sodium) =>
      '$carbs g carbs · $litres l · $sodium mg sodium — Zażółć gęślą jaźń ťažký';
  @override
  String get footer => 'Planned with Fjelia from my own running on hills.';
}
