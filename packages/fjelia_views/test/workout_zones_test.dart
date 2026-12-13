import 'dart:convert';

import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

/// The zone summary of a planned workout, as the desktop shows it.
void main() {
  test('repeats unrolled, shares per zone in order, rounded', () {
    final steps = jsonEncode({
      'workoutSteps': [
        {'endConditionValue': 600, 'zoneNumber': 1},
        {
          'numberOfIterations': 3,
          'workoutSteps': [
            {'endConditionValue': 300, 'zoneNumber': 4},
            {'endConditionValue': 300, 'zoneNumber': 2},
          ],
        },
      ],
    });
    // 600 s Z1, 900 s Z4, 900 s Z2.
    expect(workoutZoneSummary(steps, 'running', 2), 'Z1 25% · Z2 38% · Z4 38%');
  });

  test('a distance step counts at the sport\'s pace, not left out', () {
    final steps = jsonEncode([
      {'endConditionValue': 600, 'zoneNumber': 1},
      {
        'endCondition': {'conditionTypeKey': 'distance'},
        'endConditionValue': 5000,
        'zoneNumber': 3,
      },
    ]);
    final summary = workoutZoneSummary(steps, 'running', 2);
    expect(summary, contains('Z3'));
    expect(summary, contains('Z1'));
  });

  test('no steps, nothing', () {
    expect(workoutZoneSummary('[]', 'running', 2), '');
    expect(workoutZoneSummary('not json', 'running', 2), '');
  });
}
