import 'dart:convert';

import 'package:fjelia_core/models/workout_profile.dart';
import 'package:test/test.dart';

void main() {
  test('a step\'s share of FTP is its intensity; else its zone\'s', () {
    Map<String, Object> step(int zone, Map<String, Object> target) => {
      'stepType': {'stepTypeKey': 'interval'},
      'endCondition': {'conditionTypeKey': 'time'},
      'endConditionValue': 300,
      'zoneNumber': zone,
      ...target,
    };
    final blocks = workoutProfile(
      jsonEncode([
        step(3, {'ftpFraction': 0.8}),
        step(3, {'ftpLow': 0.85, 'ftpHigh': 0.91}),
        step(2, {}),
      ]),
      primaryZone: 2,
    );
    // Both zone 3, yet one harder than the other.
    expect([for (final b in blocks) b.zone], [3, 3, 2]);
    expect(blocks[0].level, 0.8);
    expect(blocks[1].level, closeTo(0.88, 1e-9));
    expect(blocks[2].intensity, isNull);
    expect(blocks[2].level, WorkoutBlock.zoneLevel(2));
  });
}
