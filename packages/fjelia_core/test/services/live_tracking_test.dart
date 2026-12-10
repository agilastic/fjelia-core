import 'dart:convert';

import 'package:fjelia_core/models/plan_views.dart';
import 'package:fjelia_core/services/live/live_tracking.dart';
import 'package:test/test.dart';

class _Goal implements RaceGoalView {
  _Goal(this.id, this.name, this.raceDate, {this.participation = 'committed'});
  @override
  final String id, name, participation;
  @override
  final DateTime raceDate;
  @override
  String get primarySport => 'running';
  @override
  double get distanceM => 42195;
  @override
  double? get elevationM => 300;
  @override
  int? get targetFinishSeconds => null;
  @override
  String get priority => 'a';
  @override
  String? get ambition => null;
}

void main() {
  test(
    'races of the day come with their course first; others are left out',
    () {
      final today = DateTime(2026, 12, 10, 7);
      final course = jsonEncode({
        'name': 'Course',
        'points': [
          [52.0, 9.0, 50, 0],
          [52.1, 9.0, 60, 11120],
        ],
      });
      final options = liveRaceOptions(
        [
          _Goal('a', 'Without course', DateTime(2026, 12, 10)),
          _Goal('b', 'Maschsee Ultra', DateTime(2026, 12, 10)),
          _Goal('c', 'Tomorrow', DateTime(2026, 12, 11)),
          _Goal(
            'd',
            'Called off',
            DateTime(2026, 12, 10),
            participation: 'cancelled',
          ),
        ],
        {'b': (courseJson: course, libraryRaceId: 'r-42')},
        today,
      );
      expect(options.map((o) => o.name), ['Maschsee Ultra', 'Without course']);
      final race = options.first;
      expect(race.libraryRaceId, 'r-42');
      expect(race.distanceM, 11120);
      expect(race.start, (52.0, 9.0));
      expect(race.finish, (52.1, 9.0));
      expect(liveRoute(race.course!), [(52.0, 9.0), (52.1, 9.0)]);
      expect(options.last.distanceM, 42195);
      expect(options.last.course, isNull);
    },
  );
}
