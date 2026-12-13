import 'package:fjelia_core/services/activity_kind.dart';
import 'package:fjelia_ui/sport_icon.dart';
import 'package:flutter/material.dart';
import 'package:test/test.dart';

/// One sport icon for the phone and the desktop.
void main() {
  test('each sport family has its own icon', () {
    final icons = {for (final k in ActivityKind.values) sportKindIcon(k)};
    expect(icons, hasLength(ActivityKind.values.length));
  });

  test('sport keys from every platform get their family\'s icon', () {
    expect(activitySportIcon('virtual_ride'), Icons.directions_bike);
    expect(activitySportIcon('Ride'), Icons.directions_bike);
    expect(activitySportIcon('trail_running'), Icons.directions_run);
    expect(activitySportIcon('walking'), Icons.directions_walk);
    expect(activitySportIcon('Hike'), Icons.hiking);
    expect(activitySportIcon('something new'), Icons.sports);
  });
}
