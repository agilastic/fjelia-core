/// Reading the plan's stored records as the AI context and the screens use
/// them. Moved from the phone app.
library;

import 'dart:convert';

import 'package:fjelia_core/models/garmin_data.dart';
import 'package:fjelia_core/services/training_form.dart';
import 'package:fjelia_data/database.dart';

import '../src/training_load.dart' show readTrainingLoadHistory;

/// The daily CTL/ATL/TSB history through today, for code outside the
/// providers (the coach context).
Future<List<FormPoint>> readTrainingFormSeries(AppDatabase db) async =>
    (await readTrainingLoadHistory(db)).points;

ScheduledWorkout scheduledWorkoutFromRecord(ScheduledWorkoutRecord r) {
  var steps = <WorkoutStep>[];
  final json = r.stepsJson;
  if (json != null) {
    try {
      steps = (jsonDecode(json) as List)
          .cast<Map<String, dynamic>>()
          .map(WorkoutStep.fromJson)
          .toList();
    } catch (_) {}
  }
  return ScheduledWorkout(
    workoutId: r.workoutId,
    scheduleId: r.scheduleId,
    trainingPlanId: r.trainingPlanId,
    name: r.name,
    sportType: r.sportType,
    scheduledDate: r.scheduledDate,
    estimatedDuration: r.estimatedDurationSeconds == null
        ? null
        : Duration(seconds: r.estimatedDurationSeconds!),
    estimatedDistanceMeters: r.estimatedDistanceMeters,
    description: r.description,
    itemType: r.itemType,
    seriesName: r.seriesName,
    steps: steps,
    userNote: r.userNote,
  );
}
