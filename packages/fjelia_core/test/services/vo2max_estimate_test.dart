import 'dart:convert';
import 'dart:math' as math;

import 'package:fjelia_core/services/vo2max_estimate.dart';
import 'package:test/test.dart';

/// A run at [speed] m/s on [grade], the heart rate as a runner with [vo2max],
/// resting 50 and maximum 190 has it.
String run({
  double vo2max = 50,
  double speed = 3,
  double grade = 0,
  int minutes = 40,
  int? spike,
}) {
  final cost = .2 * speed * 60 + .9 * speed * 60 * grade;
  final hr = 50 + 140 * cost / (vo2max - 3.5);
  return jsonEncode([
    for (var t = 0; t < minutes * 60; t += 2)
      {
        't': 1700000000000 + t * 1000,
        'hr': t == spike ? 215 : hr.round(),
        'spd': speed,
        'ele': 100 + grade * speed * t,
      },
  ]);
}

void main() {
  test('a steady run gives back the VO2max it was run with', () {
    for (final (v, speed, grade) in [
      (50.0, 3.0, 0.0),
      (62.0, 3.6, 0.0),
      (45.0, 2.5, .03),
    ]) {
      final s = readVo2Session(
        readSessionSamples(run(vo2max: v, speed: speed, grade: grade)),
        sport: Vo2Sport.running,
      );
      final r = sessionVo2max(
        s.segments,
        sport: Vo2Sport.running,
        maxHr: 190,
        restingHr: 50,
      )!;
      expect(r.value, closeTo(v, .6));
      expect(r.segments, greaterThan(5));
    }
  });

  test('walking, steep ground, no height and too easy give nothing', () {
    List<Vo2Segment> of(String json) => readVo2Session(
      readSessionSamples(json),
      sport: Vo2Sport.running,
    ).segments;
    expect(of(run(speed: 1.5)), isEmpty);
    expect(of(run(speed: 2.5, grade: .09)), isEmpty);
    final flat = run().replaceAll('"ele"', '"x"');
    expect(of(flat), isEmpty);
    expect(
      readVo2Session(
        readSessionSamples(flat),
        sport: Vo2Sport.running,
        level: true,
      ).segments,
      isNotEmpty,
      reason: 'a treadmill is level',
    );
    expect(
      sessionVo2max(
        of(run(vo2max: 80, speed: 2.2)),
        sport: Vo2Sport.running,
        maxHr: 190,
        restingHr: 50,
      ),
      isNull,
    );
    expect(readVo2Session(readSessionSamples('nonsense')).peak, isNull);
  });

  test('cycling needs watts and a weight', () {
    // 200 W at 80 kg cost 30.5 above rest; VO2max 54 is 60 % of the reserve.
    final json = jsonEncode([
      for (var t = 0; t < 2400; t += 2)
        {
          't': 1700000000000 + t * 1000,
          'hr': 50 + (140 * .604).round(),
          'w': 200,
        },
    ]);
    final s = readVo2Session(readSessionSamples(json), sport: Vo2Sport.cycling);
    double? value(double? kg) => sessionVo2max(
      s.segments,
      sport: Vo2Sport.cycling,
      maxHr: 190,
      restingHr: 50,
      weightKg: kg,
    )?.value;
    expect(value(80), closeTo(54, .8));
    expect(value(null), isNull);
  });

  test('the maximum heart rate needs others to agree; a spike is none', () {
    expect(
      readVo2Session(readSessionSamples(run(spike: 1200))).peak,
      lessThan(180),
    );
    ({DateTime day, int peak}) at(int day, int peak) =>
        (day: DateTime(2026, 1, day), peak: peak);
    expect(
      maxHeartRateOf([
        at(1, 204),
        at(2, 200),
        at(3, 183),
        at(4, 181),
        at(5, 180),
        at(6, 160),
      ]),
      183,
    );
    expect(maxHeartRateOf([at(1, 190), at(1, 189), at(1, 188)]), isNull);
    final run_ = [at(1, 184), at(2, 183), at(3, 182)];
    final ride = [at(4, 179), at(5, 178), at(6, 177)];
    expect(sportMaxHeartRates(running: run_, cycling: ride), (
      running: 184,
      cycling: 180,
      measured: true,
    ));
    expect(
      sportMaxHeartRates(
        running: run_,
        cycling: [at(4, 183), at(5, 182), at(6, 182)],
      )?.cycling,
      183,
    );
    expect(sportMaxHeartRates(running: run_, cycling: const []), (
      running: 184,
      cycling: 180,
      measured: true,
    ));
    // Only easy training: the age says more.
    expect(
      sportMaxHeartRates(
        running: [at(1, 150), at(2, 149), at(3, 148)],
        cycling: const [],
        ageEstimate: 180,
      ),
      (running: 180, cycling: 176, measured: false),
    );
  });

  test('many scattered sessions make one calm value; an outlier hardly '
      'moves it, a real change does', () {
    final random = math.Random(3);
    final start = DateTime(2026);
    ({DateTime at, double value, int segments}) s(int day, double v) =>
        (at: start.add(Duration(days: day)), value: v, segments: 8);
    final track = vo2maxTrack([
      for (var d = 0; d < 120; d += 3) s(d, 50 + random.nextDouble() * 8 - 4),
    ]);
    expect(track.last.value, closeTo(50, 1.2));
    expect(track.last.sessions, 40);
    expect(track[3].established, isFalse);
    expect(track[4].established, isTrue);
    expect(track.last.spread, inInclusiveRange(2, 4));
    final before = track.last.value;
    final base = [
      for (var i = 0; i < 40; i++)
        (at: track[i].date, value: 50.0, segments: 8),
    ];
    expect(vo2maxTrack([...base, s(122, 75)]).last.value, lessThan(51.2));
    final fitter = vo2maxTrack([
      ...base,
      for (var d = 123; d < 210; d += 3) s(d, 55),
    ]);
    expect(fitter.last.value, greaterThan(54));
    expect(before, isNot(75));
  });
}
