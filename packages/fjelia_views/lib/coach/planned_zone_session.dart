/// A planned session's zone time, for comparing the plan with the time in
/// zones (FjeliaPro). Moved from the phone app.
library;

import 'package:fjelia_core/services/workout_semantics.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_service_api/fjelia_service_api.dart';

import 'hr_zone_summary_service.dart';

/// One planned session: its zone time from the steps' heart-rate zones, or
/// why it cannot be compared with heart rate. Missed: past and not done, or
/// skipped; it is not zero intensity, it is not there.
PlannedZoneSession plannedZoneSession(
  TrainingSession s, {
  required DateTime today,
}) {
  final family = HrZoneSummaryService.sportFamily(s.sport);
  final day = DateTime(
    s.sessionDate.year,
    s.sessionDate.month,
    s.sessionDate.day,
  );
  final done = s.status == 'completed';
  final missed =
      s.status == 'skipped' ||
      (!done && day.isBefore(today) && s.status != 'cancelled');
  PlanZoneGap? gap;
  List<double>? zones;
  if (family == null) {
    gap = PlanZoneGap.notEndurance;
  } else if (family == 'swimming') {
    gap = PlanZoneGap.pace;
  } else if (s.targetMetric == 'power') {
    // No documented conversion from power targets to heart-rate zones.
    gap = PlanZoneGap.power;
  } else {
    final seconds = WorkoutSemantics.of(
      s.stepsJson,
      sport: s.sport,
    ).zoneSeconds;
    if (seconds.isEmpty) {
      gap = PlanZoneGap.noHrTargets;
    } else {
      zones = [
        for (var z = 1; z <= hrZoneCount; z++)
          (seconds[z] ?? 0) + (z == hrZoneCount ? seconds[6] ?? 0 : 0),
      ];
    }
  }
  return PlannedZoneSession(
    sessionId: s.id,
    sport: family ?? s.sport,
    date: day,
    plannedSeconds: s.plannedDurationMin * 60.0,
    zoneSeconds: zones,
    gap: gap,
    done: done,
    missed: missed,
    phase: s.phase,
  );
}
