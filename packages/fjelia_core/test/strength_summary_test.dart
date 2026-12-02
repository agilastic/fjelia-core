import 'package:fjelia_core/models/strength_muscles.dart';
import 'package:fjelia_core/services/strength/strength_templates.dart';
import 'package:test/test.dart';

void main() {
  test('a library strength workout as a gym app lists it', () {
    final s = strengthSummaryFor('str-run-base-a')!;
    expect(s.exercises.first, 'Back squat');
    expect(s.exercises, contains('Romanian deadlift'));
    expect(s.sets, greaterThan(s.exercises.length));
    expect(s.focus, StrengthFocus.run);
    expect(s.phase, 'base');
    // Legs first for a runner; the core too.
    final muscles = [for (final (m, _) in s.muscles) m];
    expect(muscles.take(3), contains(StrengthMuscle.quads));
    expect(muscles, contains(StrengthMuscle.core));
    expect(s.equipment, contains('Barbell'));
    expect(strengthSummaryFor('key'), isNull);
  });

  test('every built-in exercise names what it trains', () {
    for (final t in strengthProgrammeTemplates) {
      for (final b in t.build().blocks) {
        for (final e in b.exercises) {
          expect(
            strengthMusclesOf(e.variantId)?.primary,
            isNotEmpty,
            reason: e.name,
          );
        }
      }
    }
  });
}
