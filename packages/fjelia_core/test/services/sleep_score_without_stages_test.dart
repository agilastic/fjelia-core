import 'package:fjelia_core/models/garmin_data.dart';
import 'package:fjelia_core/services/score_calculator.dart';
import 'package:test/test.dart';

SleepData _night({
  Duration deep = Duration.zero,
  Duration rem = Duration.zero,
}) {
  const total = Duration(hours: 6, minutes: 40);
  return SleepData(
    date: DateTime(2026, 12, 7),
    totalSleep: total,
    deepSleep: deep,
    remSleep: rem,
    lightSleep: total - deep - rem,
    awakeSleep: Duration.zero,
    sleepNeedSeconds: 8 * 3600,
    sleepStart: DateTime(2026, 12, 7, 0, 24),
    sleepEnd: DateTime(2026, 12, 7, 7, 4),
  );
}

void main() {
  const calc = ScoreCalculator();

  test('a night without measured stages is scored on duration and '
      'efficiency, not as one without deep and REM sleep', () {
    final night = _night();
    expect(night.hasStages, isFalse);
    // 6:40 of 8:00 and no time awake: (33.3 + 10) × 2.
    expect(calc.calculateSleep(night)!.score, closeTo(86.7, 0.1));
  });

  test('a night with stages keeps its stage share', () {
    final night = _night(
      deep: const Duration(hours: 1),
      rem: const Duration(minutes: 30),
    );
    expect(night.hasStages, isTrue);
    // 33.3 duration + 25 × (15 %/20 %) deep + 25 × (7.5 %/25 %) REM + 10.
    expect(calc.calculateSleep(night)!.score, closeTo(69.5, 0.1));
  });
}
