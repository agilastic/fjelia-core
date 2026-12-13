import 'package:fjelia_core/services/hilo/offline_bp.dart';
import 'package:fjelia_core/services/hilo/pulse_shape.dart';
import 'package:fjelia_core/services/ownoop_bp_fit.dart';
import 'package:test/test.dart';

/// Synthetic windows (no real data): a hidden pressure that moves the pulse
/// shape; the bracelet reads it, a cuff reads it 5 mmHg higher.
void main() {
  final t0 = DateTime.utc(2026, 12, 10, 8);
  double pressure(int i) => 120 + 12 * ((i % 12) - 6) / 6;
  BpRecording window(int i, {bool flat = false}) {
    final p = flat ? 120.0 : pressure(i);
    return BpRecording(
      id: 'w$i',
      start: t0.add(Duration(minutes: 20 * i)),
      night: false,
      shape: PulseShape(
        heartRate: 60 + (p - 120) / 2,
        upSlope: 8,
        peakTime: .15 - (p - 120) / 1000,
        width50: .3 - (p - 120) / 2000,
        width75: .2,
        beats: 25,
        clarity: .9,
      ),
    );
  }

  DateTime middle(int i) => t0.add(Duration(minutes: 20 * i, seconds: 15));
  final windows = [for (var i = 0; i < 60; i++) window(i)];
  final teacher = [
    for (var i = 0; i < 60; i += 2)
      BpReading(middle(i), BpValue(pressure(i), 80)),
  ];
  final cuff = [
    for (final i in [1, 3, 5, 25, 37, 49, 57])
      BpReading(middle(i), BpValue(pressure(i) + 5, 82)),
  ];

  test('the bracelet teaches, the cuff sets the level, checks come after', () {
    final fit = ownoopBpFit(
      windowsBySlot: {'A': windows, 'B': windows.take(10).toList()},
      teacher: teacher,
      cuff: cuff,
    )!;
    expect(fit.slot, 'A', reason: 'more teacher pairs');
    expect(fit.teacherPairs, greaterThanOrEqualTo(8));
    expect(fit.cuffPairs, cuff.length);
    expect(fit.checks, hasLength(greaterThanOrEqualTo(3)));
    expect(fit.showable, isTrue);
    // The level is the cuff's: about 5 above the bracelet.
    final e = fit.estimates.firstWhere((e) => e.recording.id == 'w30').value;
    expect(e.systolic, closeTo(pressure(30) + 5, 4));
  });

  test('a strap that sees no change is not drawn', () {
    final flat = [for (var i = 0; i < 60; i++) window(i, flat: true)];
    final fit = ownoopBpFit(
      windowsBySlot: {'A': flat},
      teacher: teacher,
      cuff: cuff,
    );
    expect(fit?.showable ?? false, isFalse);
  });

  test('without the bracelet or a cuff there is no fit', () {
    expect(
      ownoopBpFit(windowsBySlot: {'A': windows}, teacher: const [], cuff: cuff),
      isNull,
    );
    expect(
      ownoopBpFit(
        windowsBySlot: {'A': windows},
        teacher: teacher,
        cuff: const [],
      ),
      isNull,
    );
  });

  test('a cuff reading pairs with one window within three minutes', () {
    final pairs = ownoopCuffPairs(windows.take(3).toList(), [
      BpReading(middle(0).add(const Duration(minutes: 1)), BpValue(125, 80)),
      BpReading(middle(0).add(const Duration(minutes: 2)), BpValue(126, 80)),
      BpReading(middle(2).add(const Duration(minutes: 9)), BpValue(127, 80)),
    ]);
    expect(pairs.map((p) => p.$1.id), ['w0']);
  });

  test('progress says what is still needed, also before a fit', () {
    // Nothing yet: two measurements and all eight bracelet pairs.
    var p = ownoopBpStatus(
      windowsBySlot: {'A': windows},
      teacher: const [],
      cuff: const [],
    ).progress;
    expect([p.teacherNeeded, p.sessionsNeeded, p.done], [8, 2, false]);

    // Three bracelet pairs and one round of three cuff readings.
    p = ownoopBpStatus(
      windowsBySlot: {'A': windows},
      teacher: teacher.take(3).toList(),
      cuff: cuff.take(3).toList(),
    ).progress;
    expect(p.teacherNeeded, 5);
    expect(p.cuffPairs, 3);
    expect(p.sessionsNeeded, 1, reason: 'a later round checks the level');

    // Everything: calibrated, checked and drawn.
    final s = ownoopBpStatus(
      windowsBySlot: {'A': windows},
      teacher: teacher,
      cuff: cuff,
    );
    expect(s.fit, isNotNull);
    expect([s.progress.sessionsNeeded, s.progress.done], [0, true]);
  });

  test('a calibrated strap that sees no change is flat, not done', () {
    final flat = [for (var i = 0; i < 60; i++) window(i, flat: true)];
    final p = ownoopBpStatus(
      windowsBySlot: {'A': flat},
      teacher: teacher,
      cuff: cuff,
    ).progress;
    expect(p.done, isFalse);
    expect(p.flat || p.notBetter, isTrue);
  });

  test('an estimate no closer to the cuff than its mean is not drawn', () {
    // The cuff moves against what the bracelet teaches: the estimate goes
    // the wrong way, and the cuff's own mean is closer.
    final against = [
      for (final i in [1, 3, 5, 25, 37, 49, 57])
        BpReading(middle(i), BpValue(240 - pressure(i) + 5, 82)),
    ];
    final s = ownoopBpStatus(
      windowsBySlot: {'A': windows},
      teacher: teacher,
      cuff: against,
    );
    expect(s.progress.score, isNotNull);
    expect(s.progress.notBetter, isTrue);
    expect(s.progress.done, isFalse);
    expect(s.fit?.showable, isFalse);
  });

  test('a good fit says how far it was off, beside the cuff mean', () {
    final p = ownoopBpStatus(
      windowsBySlot: {'A': windows},
      teacher: teacher,
      cuff: cuff,
    ).progress;
    expect(p.score!.estimate.systolic, lessThan(p.score!.baseline.systolic));
  });
}
