import 'package:fjelia_core/services/activity_kind.dart';
import 'package:flutter/material.dart';

/// The sport's icon, the same on the phone and the desktop.
IconData sportKindIcon(ActivityKind kind) => switch (kind) {
  ActivityKind.running => Icons.directions_run,
  ActivityKind.cycling => Icons.directions_bike,
  ActivityKind.swimming => Icons.pool,
  ActivityKind.strength => Icons.fitness_center,
  ActivityKind.rowing => Icons.rowing,
  ActivityKind.hiking => Icons.hiking,
  ActivityKind.walking => Icons.directions_walk,
  ActivityKind.yoga => Icons.self_improvement,
  ActivityKind.other => Icons.sports,
};

/// The icon of a sport key ('running', 'virtual_ride', 'Hike' …).
IconData activitySportIcon(String sport) => sportKindIcon(activityKind(sport));
