import 'dart:math' as math;

import 'package:fjelia_core/services/hilo/harmonic_phase.dart';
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

  test('a wrist movement leaves its beats out, not the recording', () {
    // For 1.2 s the light jumps, as when the band shifts on the wrist.
    final moved = _ppg();
    for (var i = 1014; i < 1130; i++) {
      moved[i] += 29054;
    }
    final s = pulseShapeOf(moved, 100)!;
    expect(s.heartRate, closeTo(60, 1));
    expect(s.beats, lessThan(pulseShapeOf(_ppg(), 100)!.beats));
  });

  test('a period at the fastest searched, 180 a minute, is no pulse found', () {
    final fast = _ppg(bpm: 185);
    expect(pulseBeatsOf(fast, 100)!.lag, 100 * 60 ~/ 180);
    expect(pulseShapeOf(fast, 100), isNull);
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
    // Per standard deviation: half the pairs at night, so 0.5 of the 8.
    expect(model.weights(true)['night'], lessThan(-3));
    expect(model.weights(false)['night'], lessThan(-4));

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
      id: '$i',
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

  test('every version reads times, rates and the time of day only', () {
    for (final version in OfflineBpVersion.values) {
      for (final systolic in [true, false]) {
        final columns = version.columns(systolic);
        expect(
          offlineBpTimingColumns,
          containsAll(columns),
          reason: '${version.name} ${systolic ? 'sys' : 'dia'}',
        );
        expect(columns, isNot(contains('up_slope')));
      }
    }
  });

  BpRecording v3Rec(
    int i, {
    double? prv,
    double hr = 60,
    HarmonicPhases? harmonics,
    DateTime? start,
  }) => BpRecording(
    id: 'v3-$i',
    start: start ?? DateTime(2026, 12, 1, 9).add(Duration(minutes: 37 * i)),
    night: false,
    shape: _shape(hr: hr),
    prv: prv,
    harmonics: harmonics,
  );

  test('version 3 reads the pulse rate variability; one without takes the '
      'usual', () {
    // The teacher (synthetic): 12 mmHg lower for each doubling of the PRV.
    final teacher = [
      for (var i = 0; i < 30; i++)
        () {
          final prv = 15.0 * math.pow(2, (i % 5) / 2);
          return (
            v3Rec(
              i,
              prv: prv,
              harmonics: HarmonicPhases(.3 * (i % 3), -.2 * (i % 4), 25),
            ),
            BpValue(135 - 12 * math.log(prv / 15) / math.ln2, 80),
          );
        }(),
    ];
    final cuff = [(v3Rec(40, prv: 30), const BpValue(129, 82))];
    final model = OfflineBpModel.fit(
      teacher: teacher,
      cuff: cuff,
      version: OfflineBpVersion.v3,
    )!;
    expect(model.weights(true)['ln_prv'], lessThan(-5));
    expect(model.estimate(cuff.single.$1)!.systolic, closeTo(129, .01));
    final calm = model.estimate(v3Rec(41, prv: 60))!.systolic;
    final tense = model.estimate(v3Rec(42, prv: 15))!.systolic;
    expect(tense - calm, greaterThan(10));
    // No PRV: the teacher's median, between the two.
    final none = model.estimate(v3Rec(43))!.systolic;
    expect(none, inExclusiveRange(calm, tense));
  });

  test('a round of cuff readings minutes apart counts once', () {
    final teacher = [
      for (var i = 0; i < 10; i++) (v3Rec(i, prv: 30), const BpValue(130, 80)),
    ];
    final round = DateTime(2026, 12, 3, 17);
    final cuff = [
      for (var k = 0; k < 3; k++)
        (
          v3Rec(50 + k, prv: 30, start: round.add(Duration(minutes: k))),
          const BpValue(130, 80),
        ),
      (
        v3Rec(60, prv: 30, start: round.add(const Duration(hours: 3))),
        const BpValue(120, 70),
      ),
    ];
    final model = OfflineBpModel.fit(
      teacher: teacher,
      cuff: cuff,
      version: OfflineBpVersion.v3,
    )!;
    // (130 + 120) / 2, not (3 * 130 + 120) / 4.
    expect(model.estimate(v3Rec(70, prv: 30))!.systolic, closeTo(125, .01));
  });

  test(
    'a check estimates each cuff reading from what came before it alone',
    () {
      final day = DateTime(2026, 12, 2, 8);
      final teacher = [
        for (var i = 0; i < 20; i++)
          (
            v3Rec(i, prv: 30, start: day.add(Duration(minutes: 20 * i))),
            const BpValue(130, 80),
          ),
      ];
      BpRecording at(int i, int hours) =>
          v3Rec(100 + i, prv: 30, start: day.add(Duration(hours: hours)));
      final cuff = [
        (at(0, 1), const BpValue(120, 80)),
        (at(1, 9), const BpValue(140, 90)),
        (at(2, 30), const BpValue(130, 85)),
      ];
      final checks = offlineBpChecks(
        teacher: teacher,
        cuff: cuff,
        isTest: (_) => true,
      );
      // The first has nothing before it.
      expect(checks, hasLength(2));
      // The second knows only the first: its level and baseline are 120.
      expect(checks.first.baseline.systolic, 120);
      expect(checks.first.estimate.systolic, closeTo(120, .01));
      expect(checks.last.baseline.systolic, 130);
      final score = OfflineBpScore.of(checks)!;
      expect(score.count, 2);
      // |120 − 140| and |130 − 130|.
      expect(score.estimate.systolic, closeTo(10, .01));
      expect(score.baseline.systolic, closeTo(10, .01));
      expect(OfflineBpScore.of(const []), isNull);
      // Calibration readings are no test.
      expect(
        offlineBpChecks(teacher: teacher, cuff: cuff, isTest: (_) => false),
        isEmpty,
      );
    },
  );

  test('a recording without harmonic phases is placed at the usual phases, '
      'not at zero', () {
    // The teacher's phases lie far from zero, half at one setting, half at
    // the other, and pressure follows them.
    const low = HarmonicPhases(.8, 1.8, 25),
        high = HarmonicPhases(1.2, 2.2, 25);
    final teacher = [
      for (var i = 0; i < 20; i++)
        (
          v3Rec(i, prv: 30, harmonics: i.isEven ? low : high),
          BpValue(i.isEven ? 125 : 135, 80),
        ),
    ];
    final cuff = [(v3Rec(40, prv: 30, harmonics: low), const BpValue(125, 80))];
    final model = OfflineBpModel.fit(
      teacher: teacher,
      cuff: cuff,
      version: OfflineBpVersion.v3,
    )!;
    final a = model.estimate(v3Rec(41, prv: 30, harmonics: low))!.systolic;
    final b = model.estimate(v3Rec(41, prv: 30, harmonics: high))!.systolic;
    final without = model.estimate(v3Rec(41, prv: 30))!.systolic;
    // Between the two settings (their mean), not beyond them.
    expect(without, inInclusiveRange(math.min(a, b), math.max(a, b)));
    expect(without, closeTo((a + b) / 2, .5));
  });

  test('a cuff pair whose pulses disagree neither sets the level nor checks '
      'it', () {
    final teacher = [
      for (var i = 0; i < 20; i++)
        (v3Rec(i, prv: 30, hr: 55.0 + i % 7), BpValue(120.0 + i % 5, 75)),
    ];
    final good = (
      v3Rec(40, prv: 30, hr: 60),
      const BpValue(130, 80, heartRate: 62),
    );
    // The pod counted 47, the cuff 76: one of them misread.
    final bad = (
      v3Rec(41, prv: 30, hr: 47),
      const BpValue(170, 110, heartRate: 76),
    );
    expect(offlineBpPulseAgrees(good), isTrue);
    expect(offlineBpPulseAgrees(bad), isFalse);
    // Without the cuff's pulse a pair counts.
    expect(
      offlineBpPulseAgrees((v3Rec(42, hr: 47), const BpValue(130, 80))),
      isTrue,
    );
    final model = OfflineBpModel.fit(
      teacher: teacher,
      cuff: [good, bad],
      version: OfflineBpVersion.v3,
    )!;
    final only = OfflineBpModel.fit(
      teacher: teacher,
      cuff: [good],
      version: OfflineBpVersion.v3,
    )!;
    expect(model.cuffPairs, 1);
    expect(model.anchor(true), only.anchor(true));
    expect(model.anchor(false), only.anchor(false));

    final later = DateTime(2026, 12, 3, 12);
    final testGood = (
      v3Rec(50, prv: 30, hr: 60, start: later),
      const BpValue(131, 81, heartRate: 59),
    );
    final testBad = (
      v3Rec(51, prv: 30, hr: 47, start: later.add(const Duration(hours: 1))),
      const BpValue(150, 95, heartRate: 76),
    );
    final checks = offlineBpChecks(
      teacher: teacher,
      cuff: [good, bad, testGood, testBad],
      isTest: (r) => r.start.isAfter(DateTime(2026, 12, 3)),
    );
    expect([for (final c in checks) c.at], [testGood.$1.start]);
    // The baseline, too, leaves the bad pair out.
    expect(checks.single.baseline.systolic, 130);
  });

  test('in version 3 a clear pulse teaches the systolic more than a blurred '
      'one', () {
    // Heart rate moves the pressure, 1 mmHg a beat. Clear windows say so;
    // blurred ones (clarity .3, 8 beats) read 150 whatever the rate.
    BpRecording rec(int i, double hr, {required bool clear}) => BpRecording(
      id: '$i',
      start: DateTime.utc(2026, 12, 1).add(Duration(minutes: 40 * i)),
      night: false,
      shape: PulseShape(
        heartRate: hr,
        upSlope: 8,
        peakTime: .15,
        width50: .3,
        width75: .2,
        beats: clear ? 25 : 8,
        clarity: clear ? .95 : .3,
      ),
    );
    final teacher = [
      for (var i = 0; i < 20; i++)
        (rec(i, 50.0 + i, clear: true), BpValue(110.0 + i, 70)),
      for (var i = 20; i < 30; i++)
        (rec(i, 50.0 + (i - 20) * 2, clear: false), const BpValue(150, 70)),
    ];
    final cuff = [(rec(40, 60, clear: true), const BpValue(120, 70))];
    final v3 = OfflineBpModel.fit(
      teacher: teacher,
      cuff: cuff,
      version: OfflineBpVersion.v3,
    )!;
    // At 69 a minute the clear windows say 129. The ridge holds the slope
    // short of it; the blurred windows, counted as much, flatten it further
    // (118 unweighted).
    expect(v3.estimate(rec(41, 69, clear: true))!.systolic, greaterThan(120.5));
    expect(offlineBpPairWeight(rec(1, 60, clear: true)), greaterThan(.8));
    expect(offlineBpPairWeight(rec(2, 60, clear: false)), lessThan(.05));
  });
}
