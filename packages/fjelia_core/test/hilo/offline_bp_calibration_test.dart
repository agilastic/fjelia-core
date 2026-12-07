import 'dart:convert';

import 'package:fjelia_core/services/hilo/offline_bp.dart';
import 'package:fjelia_core/services/hilo/offline_bp_calibration.dart';
import 'package:fjelia_core/services/hilo/pulse_shape.dart';
import 'package:test/test.dart';

/// Synthetic data only: blood pressure rises 0.5 mmHg per beat per minute.
final _start = DateTime.utc(2026, 12, 1);

BpRecording _rec(String id, DateTime at, double hr) => BpRecording(
  id: id,
  start: at,
  night: false,
  shape: PulseShape(
    heartRate: hr,
    upSlope: 8,
    peakTime: .15,
    width50: .3,
    width75: .2,
    beats: 25,
    clarity: .9,
  ),
);

double _hr(int i) => 55 + (i * 7) % 25;

/// The bracelet's own readings, 10 mmHg below the cuff.
final _teacher = [
  for (var i = 0; i < 60; i++)
    () {
      final hr = _hr(i);
      return (
        _rec('t$i', _start.add(Duration(minutes: 40 * i)), hr),
        BpValue(110 + .5 * (hr - 60), 70 + .3 * (hr - 60)),
      );
    }(),
];

/// A round of two cuff readings a minute apart at [at], [offset] above
/// the usual.
List<(BpRecording, BpValue)> _round(
  DateTime at,
  double hr, {
  double offset = 0,
}) => [
  for (final m in [0, 1])
    (
      _rec(
        'c${at.millisecondsSinceEpoch}-$m',
        at.add(Duration(minutes: m)),
        hr,
      ),
      BpValue(120 + .5 * (hr - 60) + offset, 80 + .3 * (hr - 60) + offset),
    ),
];

void main() {
  final day2 = _start.add(const Duration(days: 2));
  final rounds = [
    for (final h in [8, 13, 19])
      ..._round(day2.add(Duration(hours: h)), _hr(h)),
  ];

  test('a calibration needs three cuff rounds and freezes the level from '
      'them', () {
    expect(
      offlineBpCalibrate(
        teacher: _teacher,
        cuff: rounds.take(4).toList(),
        at: day2.add(const Duration(days: 1)),
      ),
      isNull,
    );
    final c = offlineBpCalibrate(
      teacher: _teacher,
      cuff: rounds,
      at: day2.add(const Duration(days: 1)),
    )!;
    expect(c.rounds, 3);
    expect(c.at, rounds.last.$1.start);
    expect(c.validUntil, c.at.add(const Duration(days: 14)));
    final e = c.model.estimate(_rec('x', c.at, 70))!;
    expect(e.systolic, closeTo(125, 1));
    expect(e.diastolic, closeTo(83, 1));
  });

  test('a kept calibration estimates the same as the one made', () {
    final c = offlineBpCalibrate(
      teacher: _teacher,
      cuff: rounds,
      at: day2.add(const Duration(days: 1)),
    )!;
    final kept = OfflineBpCalibration.fromJson(
      jsonDecode(jsonEncode(c.toJson())) as Map<String, dynamic>,
    );
    expect(kept.at, c.at);
    expect(kept.rounds, 3);
    for (final hr in [50.0, 62.0, 80.0]) {
      final r = _rec('x', c.at.add(const Duration(days: 3)), hr);
      expect(kept.model.estimate(r)!.systolic, c.model.estimate(r)!.systolic);
      expect(kept.model.estimate(r)!.diastolic, c.model.estimate(r)!.diastolic);
    }
    expect(
      () => OfflineBpCalibration.fromJson({'v': 2}),
      throwsFormatException,
    );
  });

  test('cuff readings after it check it and never move it; a week without '
      'one asks for a check, two weeks or a drift for a new calibration', () {
    final c = offlineBpCalibrate(
      teacher: _teacher,
      cuff: rounds,
      at: day2.add(const Duration(days: 1)),
    )!;
    final check = _round(c.at.add(const Duration(days: 3)), 65, offset: 2);
    final cuff = [...rounds, ...check];
    var s = OfflineBpCalibrationStatus.of(
      calibrations: [c],
      cuff: cuff,
      now: c.at.add(const Duration(days: 4)),
    );
    expect(s.current, same(c));
    expect(s.checks, hasLength(1));
    expect(s.checks.single.day, 3);
    expect(s.checks.single.error.systolic, closeTo(-2, 1));
    expect(s.todo, OfflineBpTodo.none);
    // The check is not part of the frozen model.
    expect(c.model.cuffPairs, 6);
    expect(s.roundsReady, 1);

    s = OfflineBpCalibrationStatus.of(
      calibrations: [c],
      cuff: cuff,
      now: c.at.add(const Duration(days: 10, hours: 1)),
    );
    expect(s.todo, OfflineBpTodo.check);

    s = OfflineBpCalibrationStatus.of(
      calibrations: [c],
      cuff: cuff,
      now: c.at.add(const Duration(days: 14)),
    );
    expect(s.todo, OfflineBpTodo.calibrate);
    expect(s.canCalibrate, isFalse);

    final drift = _round(c.at.add(const Duration(days: 5)), 65, offset: 12);
    s = OfflineBpCalibrationStatus.of(
      calibrations: [c],
      cuff: [...cuff, ...drift],
      now: c.at.add(const Duration(days: 5, hours: 1)),
    );
    expect(s.drifted, isTrue);
    expect(s.todo, OfflineBpTodo.calibrate);
  });

  test('the next calibration takes only rounds after the last one', () {
    final c = offlineBpCalibrate(
      teacher: _teacher,
      cuff: rounds,
      at: day2.add(const Duration(days: 1)),
    )!;
    final later = [
      for (final d in [4, 9, 13])
        ..._round(c.at.add(Duration(days: d)), 60, offset: 4),
    ];
    final at = c.at.add(const Duration(days: 14));
    expect(
      offlineBpCalibrationRoundsAt([...rounds, ...later], at, since: c.at),
      hasLength(3),
    );
    final next = offlineBpCalibrate(
      teacher: _teacher,
      cuff: [...rounds, ...later],
      at: at,
      since: c.at,
    )!;
    expect(next.model.estimate(_rec('x', at, 60))!.systolic, closeTo(124, 1));
    expect(offlineBpCalibrationAt([c, next], at), same(next));
    expect(offlineBpCalibrationAt([c, next], c.at), same(c));
    expect(offlineBpCalibrationAt([c, next], _start), isNull);
  });

  test('each check also says what the calibration value alone would have '
      'said, and the checks sum up as ISO 81060-2 counts', () {
    final c = offlineBpCalibrate(
      teacher: _teacher,
      cuff: rounds,
      at: day2.add(const Duration(days: 1)),
    )!;
    final checks = [
      ..._round(c.at.add(const Duration(days: 2)), 60, offset: 2),
      ..._round(c.at.add(const Duration(days: 5)), 80, offset: -2),
    ];
    final s = OfflineBpCalibrationStatus.of(
      calibrations: [c],
      cuff: [...rounds, ...checks],
      now: c.at.add(const Duration(days: 6)),
    );
    expect(s.allChecks, hasLength(2));
    // The calibration's rounds: hours 8, 13 and 19 of day 2.
    final level =
        [
          for (final h in [8, 13, 19]) 120 + .5 * (_hr(h) - 60),
        ].reduce((a, b) => a + b) /
        3;
    expect(s.allChecks.first.baseline.systolic, closeTo(level, 1e-9));
    // At 80 bpm the cuff is 10 above the level; the model follows the
    // pulse, the calibration value alone does not.
    final fast = s.allChecks.last;
    expect(fast.error.systolic, closeTo(2, 1));
    expect(fast.baselineError.systolic, closeTo(level - 128, 1e-9));
    final a = OfflineBpAccuracy.of(s.allChecks)!;
    expect(a.count, 2);
    expect(a.mean.systolic, closeTo(0, 1));
    expect(a.sd.systolic, closeTo(2.8, 1));
    expect(a.baselineSd.systolic, greaterThan(a.sd.systolic));
    expect(a.withinIso, isTrue);
    expect(OfflineBpAccuracy.of(const []), isNull);
  });

  test('a change test compares how much the estimate rose with how much '
      'the cuff did, and its readings are no calibration and no check', () {
    final c = offlineBpCalibrate(
      teacher: _teacher,
      cuff: rounds,
      at: day2.add(const Duration(days: 1)),
    )!;
    final rest = c.at.add(const Duration(days: 1));
    final raised = rest.add(const Duration(minutes: 4));
    final restPair = (
      _rec('rest', rest.add(const Duration(seconds: 20)), 60),
      const BpValue(120, 80),
    );
    final raisedPair = (
      _rec('raised', raised.add(const Duration(seconds: 10)), 90),
      const BpValue(145, 95),
    );
    final marks = [(rest: rest, raised: raised)];
    final tests = offlineBpChangeTests(
      cuff: [...rounds, restPair, raisedPair],
      marks: marks,
      estimate: c.model.estimate,
    );
    expect(tests, hasLength(1));
    expect(tests.single.cuffChange.systolic, 25);
    // The model rises 0.5 mmHg per beat per minute: 30 bpm, 15 mmHg.
    expect(tests.single.estimateChange.systolic, closeTo(15, 1));
    expect(offlineBpInChangeTest(raisedPair, marks), isTrue);
    expect(offlineBpInChangeTest(rounds.first, marks), isFalse);
    // Without the raised reading there is no test.
    expect(
      offlineBpChangeTests(
        cuff: [restPair],
        marks: marks,
        estimate: c.model.estimate,
      ),
      isEmpty,
    );
  });
}
