import 'dart:math' as math;

import 'package:fjelia_core/services/hilo/offline_bp.dart';
import 'package:fjelia_core/services/hilo/pulse_shape.dart';
import 'package:test/test.dart';

/// A synthetic wrist recording (no real data): 30 s at 100 Hz of beats at
/// [bpm], each a fast rise to a peak [peak] s into the beat, an exponential
/// fall with a small notch, upside down as light is, on a slow drift.
List<int> _ppg({double bpm = 60, double peak = .15, int seconds = 30}) {
  const rate = 100;
  final period = 60 / bpm;
  return [
    for (var i = 0; i < seconds * rate; i++)
      () {
        final t = i / rate;
        final d = t % period - peak;
        final beat = d < 0
            ? math.exp(-math.pow(d / .06, 2))
            : math.exp(-d / .3) + .1 * math.exp(-math.pow((d - .3) / .05, 2));
        final drift = 300 * math.sin(2 * math.pi * t / 25);
        return -(10000 * beat + drift).round();
      }(),
  ];
}

PulseShape _shape({
  double hr = 60,
  double upSlope = 8,
  double peakTime = .15,
  double width50 = .3,
  double width75 = .2,
}) => PulseShape(
  heartRate: hr,
  upSlope: upSlope,
  peakTime: peakTime,
  width50: width50,
  width75: width75,
  beats: 25,
  clarity: .9,
);

BpRecording _rec(int i, PulseShape shape, {bool night = false}) => BpRecording(
  id: '$i',
  start: DateTime.utc(2026, 12, 1).add(Duration(minutes: 40 * i)),
  night: night,
  shape: shape,
);

void main() {
  test('the pulse shape of clean beats: rate, peak and widths', () {
    final s = pulseShapeOf(_ppg(bpm: 60, peak: .15), 100)!;
    expect(s.heartRate, closeTo(60, 1));
    // The foot is where the rise begins, a little before the beat's start.
    expect(s.peakTime, closeTo(.13, .03));
    expect(s.width50, greaterThan(s.width75));
    expect(s.upSlope, greaterThan(0));
    expect(s.beats, greaterThanOrEqualTo(25));

    final fast = pulseShapeOf(_ppg(bpm: 90, peak: .15), 100)!;
    expect(fast.heartRate, closeTo(90, 2));
  });

  test('a later peak is read as a later peak', () {
    final early = pulseShapeOf(_ppg(peak: .15), 100)!;
    final late = pulseShapeOf(_ppg(peak: .2), 100)!;
    expect(late.peakTime - early.peakTime, closeTo(.05, .02));
  });

  test('noise and short recordings give no shape', () {
    final random = math.Random(7);
    expect(
      pulseShapeOf([for (var i = 0; i < 3000; i++) random.nextInt(20000)], 100),
      isNull,
    );
    expect(pulseShapeOf(_ppg(seconds: 4), 100), isNull);
  });

  test('weights from the teacher, the level from the cuff', () {
    // The teacher: systolic falls 20 mmHg per 0.1 s of width and 8 at
    // night, around 130; diastolic 10 lower at night.
    final teacher = [
      for (var i = 0; i < 20; i++)
        () {
          final night = i.isOdd;
          final w = .25 + .01 * (i % 7);
          return (
            _rec(
              i,
              _shape(width50: w, hr: 55 + i % 5.0),
              night: night,
            ),
            BpValue(
              130 - 200 * (w - .28) - (night ? 8 : 0),
              80 - (night ? 10 : 0),
            ),
          );
        }(),
    ];
    // The cuff reads 6 higher than the teacher at the same shape.
    final cuff = [
      (_rec(30, _shape(width50: .28, hr: 57)), const BpValue(136, 86)),
    ];
    final model = OfflineBpModel.fit(teacher: teacher, cuff: cuff)!;
    expect(model.teacherPairs, 20);
    expect(model.cuffPairs, 1);
    expect(model.weights(true)['w50_s'], lessThan(-3));
    expect(model.weights(true)['night'], lessThan(-4));
    expect(model.weights(false)['night'], lessThan(-5));

    // The cuff's own recording comes out at the cuff's reading.
    final atCuff = model.estimate(cuff.single.$1)!;
    expect(atCuff.systolic, closeTo(136, .01));
    expect(atCuff.diastolic, closeTo(86, .01));
    // A wider beat at night: lower than the cuff.
    final later = model.estimate(
      _rec(40, _shape(width50: .32, hr: 57), night: true),
    )!;
    expect(later.systolic, lessThan(130));
    expect(later.diastolic, lessThan(86));
  });

  test('no model without enough teacher pairs or without a cuff', () {
    final pairs = [
      for (var i = 0; i < offlineBpMinTeacher; i++)
        (_rec(i, _shape(width50: .25 + i / 100)), BpValue(120.0 + i, 80)),
    ];
    final cuff = [(_rec(30, _shape()), const BpValue(130, 85))];
    expect(OfflineBpModel.fit(teacher: pairs, cuff: cuff), isNotNull);
    expect(OfflineBpModel.fit(teacher: pairs.sublist(1), cuff: cuff), isNull);
    expect(OfflineBpModel.fit(teacher: pairs, cuff: const []), isNull);
  });

  test('teacher readings pair with the recording they were measured in', () {
    final start = DateTime.utc(2026, 12, 1, 8);
    final recs = [
      for (var i = 0; i < 3; i++)
        BpRecording(
          id: '$i',
          start: start.add(Duration(hours: i)),
          night: false,
          shape: _shape(),
        ),
    ];
    final pairs = offlineBpTeacherPairs(
      recs,
      [
        // 20 s after the middle of the first recording.
        BpReading(
          start.add(const Duration(seconds: 35)),
          const BpValue(120, 80),
        ),
        // Half an hour from any recording.
        BpReading(
          start.add(const Duration(minutes: 30)),
          const BpValue(121, 81),
        ),
        // During a calibration: the bracelet echoes the cuff.
        BpReading(
          start.add(const Duration(hours: 2, seconds: 15)),
          const BpValue(122, 82),
        ),
      ],
      calibrations: [start.add(const Duration(hours: 2))],
    );
    expect(pairs, hasLength(1));
    expect(pairs.single.$1.id, '0');
    expect(pairs.single.$2.systolic, 120);
  });

  test('version 2 learns the daily rhythm the pulse shape does not show', () {
    // The teacher: 130 at 14:00, 114 at 02:00, the same pulse shape all
    // day (synthetic). Local times, so the test runs in any time zone.
    final day = DateTime(2026, 12, 1);
    BpRecording at(int i, double hour) => BpRecording(
      id: '\$i',
      start: day.add(Duration(minutes: (hour * 60).round())),
      night: false,
      shape: _shape(width50: .28 + (i % 3) / 100, hr: 56 + i % 4.0),
    );
    double rhythm(double hour) =>
        122 - 8 * math.cos(2 * math.pi * (hour - 2) / 24);
    final teacher = [
      for (var i = 0; i < 24; i++)
        (at(i, i.toDouble()), BpValue(rhythm(i.toDouble()), 70)),
    ];
    final cuff = [(at(99, 14), BpValue(rhythm(14), 70))];
    final v1 = OfflineBpModel.fit(teacher: teacher, cuff: cuff)!;
    final v2 = OfflineBpModel.fit(
      teacher: teacher,
      cuff: cuff,
      version: OfflineBpVersion.v2,
    )!;
    expect(v1.version, OfflineBpVersion.v1);
    expect(v2.weights(true).keys, containsAll(['day_sin', 'day_cos']));
    expect(v1.weights(true).keys, isNot(contains('day_cos')));
    final early = at(50, 3);
    expect(v2.estimate(early)!.systolic, lessThan(120));
    expect(v1.estimate(early)!.systolic, greaterThan(125));
  });
}
