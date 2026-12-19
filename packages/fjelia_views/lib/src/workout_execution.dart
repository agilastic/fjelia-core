import 'dart:isolate';
import 'dart:math' as math;

import 'package:drift/drift.dart';
import 'package:fjelia_core/models/workout_profile.dart';
import 'package:fjelia_core/services/sample_series.dart';
import 'package:fjelia_data/database.dart';

import '../coach/hr_zone_history.dart';
import 'activities.dart';

/// Use the same explicit session link and score as the phone. A substituted
/// activity can be reviewed, but its steps cannot be aligned to the plan.
class WorkoutExecution {
  const WorkoutExecution(this.activity, this.session, this.actual);
  final ActivityItem activity;
  final TrainingSession session;
  final SessionActual actual;
}

Future<List<WorkoutExecution>> loadExecutions(
  AppDatabase db, {
  required DateTime from,
  required DateTime to,
}) async {
  final end = DateTime(to.year, to.month, to.day + 1);
  final items = await readActivityItems(db, since: from, before: end);
  if (items.isEmpty) return const [];
  final s = db.trainingSessions, x = db.sessionActuals, a = db.activityRecords;
  final matches =
      await (db.select(x).join([
            innerJoin(s, s.id.equalsExp(x.sessionId)),
            innerJoin(
              a,
              a.activityId.equalsExp(x.activityId),
              useColumns: false,
            ),
          ])..where(
            s.athleteId.equals('self') &
                a.startDate.isBiggerOrEqualValue(from) &
                a.startDate.isSmallerThanValue(end),
          ))
          .get();
  final byId = {for (final row in matches) row.readTable(x).activityId: row};
  return [
    for (final a in items)
      if (byId[a.id] case final match?)
        WorkoutExecution(a, match.readTable(s), match.readTable(x)),
  ];
}

class ExecutedStep {
  const ExecutedStep(
    this.block,
    this.start,
    this.measured,
    this.meanHr,
    this.inZone,
  );
  final WorkoutBlock block;
  final int start, measured;
  final double? meanHr;
  final int? inZone;
}

/// Align by elapsed seconds from the recording start. Stop at an open
/// or distance step because the boundaries after it are unknown.
List<ExecutedStep> executionSteps(
  List<WorkoutBlock> blocks,
  List<double> hr,
  List<int>? floors,
) {
  var elapsed = 0.0;
  final out = <ExecutedStep>[];
  for (final block in blocks) {
    if (block.estimated) break;
    final start = elapsed.round();
    elapsed += block.seconds;
    var total = 0.0, count = 0, inZone = 0;
    final z = block.zone - 1;
    final hasZones = floors != null && floors.length >= 5;
    for (var i = start; i < math.min(elapsed.round(), hr.length); i++) {
      final bpm = hr[i];
      if (!bpm.isFinite || bpm <= 0) continue;
      total += bpm;
      count++;
      if (hasZones && bpm >= floors[z] && (z == 4 || bpm < floors[z + 1])) {
        inZone++;
      }
    }
    out.add(
      ExecutedStep(
        block,
        start,
        count,
        count == 0 ? null : total / count,
        !hasZones || count == 0 ? null : inZone,
      ),
    );
  }
  return out;
}

Future<List<ExecutedStep>> loadExecutionSteps(
  AppDatabase db,
  WorkoutExecution workout, {
  bool showZones = true,
}) async {
  if (workout.actual.matchKind == 'substitute') return const [];
  final s = workout.session;
  final blocks = workoutProfile(
    s.stepsJson,
    primaryZone: s.primaryZone,
    sport: s.sport,
  );
  if (blocks.isEmpty) return const [];
  final row = await db.getActivityById(workout.activity.id);
  if (row == null) return const [];
  final floors = showZones
      ? (await HrZoneHistory(db).book()).forActivity(row.type, row.startDate)
      : null;
  final json = row.metricsJson;
  return Isolate.run(
    () => executionSteps(
      blocks,
      SampleSeries.fromMetrics(json).heartRate,
      floors,
    ),
  );
}
