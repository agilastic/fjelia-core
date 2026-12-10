/// Which race of the day a live activity belongs to, and its course for the
/// server. Live tracking itself (when to send, what, the server's API) is
/// FjeliaPro and lives in the private package behind `LiveTracking` in
/// fjelia_service_api.
library;

import '../../models/plan_views.dart';
import '../course/course.dart';

/// A race of the day the athlete can publish the activity for, with what it
/// takes over: name, date, sport, distance, elevation, course, start and
/// finish.
class LiveRaceOption {
  const LiveRaceOption({
    required this.goalId,
    required this.name,
    required this.date,
    required this.sport,
    required this.distanceM,
    this.elevationM,
    this.course,
    this.libraryRaceId,
  });

  final String goalId, name, sport;
  final DateTime date;
  final double distanceM;
  final double? elevationM;
  final Course? course;

  /// The race at races.fjelia.com it came from: its race page groups
  /// everyone who names it.
  final String? libraryRaceId;

  (double, double)? get start => course == null
      ? null
      : (course!.points.first.lat, course!.points.first.lng);
  (double, double)? get finish => course == null
      ? null
      : (course!.points.last.lat, course!.points.last.lng);
}

/// The race goals on [today]'s local date that are still on, those with a
/// course first. [courses] maps a goal id to its course row.
List<LiveRaceOption> liveRaceOptions(
  Iterable<RaceGoalView> goals,
  Map<String, ({String courseJson, String? libraryRaceId})> courses,
  DateTime today,
) {
  final day = DateTime(today.year, today.month, today.day);
  final out = <LiveRaceOption>[];
  for (final g in goals) {
    final d = g.raceDate.toLocal();
    if (DateTime(d.year, d.month, d.day) != day) continue;
    if (g.participation == 'cancelled') continue;
    final row = courses[g.id];
    final course = Course.fromJson(row?.courseJson);
    out.add(
      LiveRaceOption(
        goalId: g.id,
        name: g.name,
        date: day,
        sport: g.primarySport,
        distanceM: course?.distanceM ?? g.distanceM,
        elevationM: g.elevationM,
        course: course != null && course.points.length >= 2 ? course : null,
        libraryRaceId: row?.libraryRaceId,
      ),
    );
  }
  out.sort((a, b) => (b.course != null ? 1 : 0) - (a.course != null ? 1 : 0));
  return out;
}

/// The planned route for the server: at most [max] points, [lat, lng].
List<(double, double)> liveRoute(Course course, {int max = 2000}) {
  final pts = course.points;
  if (pts.length <= max) return [for (final p in pts) (p.lat, p.lng)];
  final step = pts.length / max;
  return [
    for (var i = 0; i < max - 1; i++)
      (pts[(i * step).floor()].lat, pts[(i * step).floor()].lng),
    (pts.last.lat, pts.last.lng),
  ];
}
