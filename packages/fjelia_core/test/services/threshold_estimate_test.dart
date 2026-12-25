import 'package:fjelia_core/services/threshold_estimate.dart';
import 'package:fjelia_core/services/vo2max_estimate.dart' show SessionSample;
import 'package:test/test.dart';

/// [minutes] at 3 m/s on the flat, the heart rate from [bpm] rising by
/// [rise] to the end.
List<SessionSample> run(int minutes, double bpm, {double rise = 0}) => [
  for (var t = 0; t < minutes * 60; t += 2)
    (
      t: t.toDouble(),
      hr: bpm + rise * t / (minutes * 60),
      v: 3.0,
      ele: 100.0,
      w: null,
    ),
];

void main() {
  final day = DateTime(2026, 6, 1);
  ({DateTime at, List<HardEffort> efforts}) hard(
    int n,
    int minutes,
    double b,
  ) => (at: day.add(Duration(days: n)), efforts: hardEfforts(run(minutes, b)));

  test('efforts: the heart rate held, and the pace it was held at', () {
    final e = hardEfforts(run(50, 165));
    expect([for (final x in e) x.minutes], [20, 30, 45]);
    expect(e.last.bpm, closeTo(165, .1));
    expect(e.last.speed, closeTo(3, .01));
    expect(hardEfforts(const []), isEmpty);
  });

  test('LT2: two hard sessions that agree; easy ones and one alone do not '
      'show it', () {
    final lt2 = lt2FromEfforts([
      hard(1, 100, 168),
      hard(30, 60, 166),
      hard(40, 60, 140),
      hard(50, 25, 186), // alone: a sensor's error
    ], maxHr: 180)!;
    expect(lt2.bpm, 167);
    expect(lt2.date, day.add(const Duration(days: 30)));
    expect(lt2.sessions, 2);
    // Three metres a second is 5:33 a kilometre; for an hour about that.
    expect(lt2.paceSecPerKm, closeTo(333, 3));
    expect(lt2FromEfforts([hard(1, 60, 170)], maxHr: 180), isNull);
    expect(
      lt2FromEfforts([
        for (var i = 0; i < 9; i++) hard(i, 60, 140),
      ], maxHr: 180),
      isNull,
    );
    expect(
      lt2FromEfforts([hard(1, 60, 178), hard(2, 60, 177)], maxHr: 180)!.bpm,
      171,
      reason: 'never at the maximum',
    );
  });

  test('drift: steady runs of forty minutes and more only', () {
    expect(driftOf(run(60, 140))!.drift, closeTo(0, .1));
    expect(driftOf(run(60, 140))!.bpm, closeTo(140, .1));
    expect(driftOf(run(60, 140, rise: 30))!.drift, greaterThan(5));
    expect(driftOf(run(30, 140)), isNull);
    final intervals = [
      for (final s in run(60, 150))
        (
          t: s.t,
          hr: s.hr,
          v: (s.t ~/ 180).isEven ? 2.2 : 4.0,
          ele: s.ele,
          w: s.w,
        ),
    ];
    expect(driftOf(intervals), isNull);
  });

  test('LT1: where drifting becomes the rule over many runs', () {
    ({DateTime at, DriftRun run}) at(int n, double bpm, double drift) =>
        (at: day.add(Duration(days: n)), run: (bpm: bpm, drift: drift));
    List<({DateTime at, DriftRun run})> turning(double bpm) => [
      for (var i = 0; i < 40; i++)
        // One run in five does the other thing.
        at(i, 125.0 + i, (125 + i > bpm) != (i % 5 == 0) ? 8 : 2),
    ];
    final low = lt1FromDrift(turning(136), lt2: 170)!;
    final high = lt1FromDrift(turning(149), lt2: 170)!;
    expect(low.bpm, inInclusiveRange(133, 140));
    expect(high.bpm, inInclusiveRange(144, 151));
    expect(high.low, lessThan(high.bpm));
    expect(high.sessions, 39);
    expect(lt1FromDrift(turning(140).take(9), lt2: 170), isNull);
  });
}
