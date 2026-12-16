import 'package:fjelia_core/services/hilo/offline_bp.dart';
import 'package:fjelia_core/services/hilo/pulse_shape.dart';
import 'package:fjelia_core/services/ownoop_bp_fit.dart';
import 'package:test/test.dart';

/// Synthetic windows (no real data): a hidden pressure that moves the pulse
/// shape; the bracelet reads it, a cuff reads it 5 mmHg higher. A window
/// every 80 minutes: 60 of them span more than three days, as the checks
/// must ([ownoopMinCheckDays]).
void main() {
  final t0 = DateTime.utc(2026, 12, 10, 8);
  double pressure(int i) => 120 + 12 * ((i % 12) - 6) / 6;
  BpRecording window(int i, {bool flat = false}) {
    final p = flat ? 120.0 : pressure(i);
    return BpRecording(
      id: 'w$i',
      start: t0.add(Duration(minutes: 80 * i)),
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

  DateTime middle(int i) => t0.add(Duration(minutes: 80 * i, seconds: 15));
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
    // Nothing yet: measurements on three days (each later one checks the
    // level) and all eight bracelet pairs.
    var p = ownoopBpStatus(
      windowsBySlot: {'A': windows},
      teacher: const [],
      cuff: const [],
      bracelet: true,
    ).progress;
    expect([p.teacherNeeded, p.sessionsNeeded, p.done], [8, 3, false]);

    // Three bracelet pairs and one round of three cuff readings.
    p = ownoopBpStatus(
      windowsBySlot: {'A': windows},
      teacher: teacher.take(3).toList(),
      cuff: cuff.take(3).toList(),
      bracelet: true,
    ).progress;
    expect(p.teacherNeeded, 5);
    expect(p.cuffPairs, 3);
    expect(
      p.sessionsNeeded,
      3,
      reason: 'later rounds check the level, on three days',
    );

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

  group('without a bracelet (strap only), the cuff teaches', () {
    // Measure blood pressure sessions of three rounds, each on its own
    // window, the sessions twelve hours apart (nine windows).
    List<BpReading> sessions(int n, {int offset = 0}) => [
      for (var s = 0; s < n; s++)
        for (var r = 0; r < ownoopRoundsPerSession; r++)
          BpReading(
            middle(9 * s + r + offset),
            BpValue(pressure(9 * s + r + offset) + 5, 82),
          ),
    ];

    test('nothing yet: four measurements with cuff and strap', () {
      final p = ownoopBpStatus(
        windowsBySlot: {'A': windows},
        teacher: const [],
        cuff: const [],
      ).progress;
      expect([p.teacherNeeded, p.sessionsNeeded, p.done], [0, 4, false]);
    });

    test('each measurement brings it closer', () {
      final after2 = ownoopBpStatus(
        windowsBySlot: {'A': windows},
        teacher: const [],
        cuff: sessions(2),
      ).progress;
      expect(after2.cuffPairs, 6);
      expect(after2.sessionsNeeded, 2, reason: 'one to teach, one to check');
    });

    test('enough measurements: taught, checked against later ones, drawn '
        'only when better than the cuff mean', () {
      // Three to teach, four to check: their checks lie on three days.
      final s = ownoopBpStatus(
        windowsBySlot: {'A': windows},
        teacher: const [],
        cuff: sessions(7),
      );
      expect(s.fit, isNotNull);
      expect(s.fit!.cuffTaught, isTrue);
      expect(s.fit!.checks, isNotEmpty);
      expect(s.progress.teacherNeeded, 0);
      expect(s.progress.checkDays, greaterThanOrEqualTo(ownoopMinCheckDays));
      expect(s.progress.sessionsNeeded, 0);
      expect(s.progress.done, isTrue);
      final e = s.fit!.estimates.firstWhere((e) => e.recording.id == 'w40');
      expect(e.value.systolic, closeTo(pressure(40) + 5, 4));
    });

    test('a check never learns from its own measurement', () {
      // The teaching pairs all lie within half an hour before the checked
      // reading: with the gap a check may not use them.
      final teach = [
        for (var i = 10; i < 20; i++)
          (
            BpRecording(
              id: 't$i',
              start: windows[21].start.subtract(Duration(minutes: i - 8)),
              night: false,
              shape: windows[i].shape,
            ),
            BpValue(pressure(i), 80),
          ),
      ];
      final level = [(windows[0], BpValue(pressure(0) + 5, 82))];
      final held = (windows[21], BpValue(pressure(21) + 5, 82));
      List<OfflineBpCheck> check(Duration gap) => offlineBpChecks(
        teacher: teach,
        cuff: [...level, held],
        isTest: (r) => r.id == 'w21',
        version: OfflineBpVersion.v1,
        teacherGap: gap,
      );
      expect(check(Duration.zero), hasLength(1));
      expect(check(const Duration(minutes: 30)), isEmpty);
    });
  });

  test('the level is the latest cuff round, not the mean of all: a '
      'pressure that moved is followed', () {
    // Early rounds read 5 above the bracelet, the latest 15 above.
    final moved = [
      for (final i in [1, 3, 5, 25])
        BpReading(middle(i), BpValue(pressure(i) + 5, 82)),
      for (final i in [37, 38])
        BpReading(middle(i), BpValue(pressure(i) + 15, 82)),
    ];
    final fit = ownoopBpFit(
      windowsBySlot: {'A': windows},
      teacher: teacher,
      cuff: moved,
    )!;
    final e = fit.estimates.firstWhere((e) => e.recording.id == 'w50').value;
    expect(e.systolic, closeTo(pressure(50) + 15, 3));
  });

  test('checks of one day only are not enough to draw it', () {
    // Seven readings, all within one morning.
    final oneDay = [
      for (var m = 0; m < 7; m++)
        BpReading(
          t0.add(Duration(minutes: 80 * 30 + 40 * m, seconds: 15)),
          BpValue(125, 82),
        ),
    ];
    final s = ownoopBpStatus(
      windowsBySlot: {'A': windows},
      teacher: teacher,
      cuff: oneDay,
    );
    expect(s.fit?.showable, isNot(true));
    expect(s.progress.checkDays, lessThanOrEqualTo(1));
    expect(s.progress.sessionsNeeded, greaterThanOrEqualTo(2));
  });

  test('a bracelet reading teaches a strap window up to three minutes '
      'away', () {
    final w = windows.first;
    final reading = BpReading(
      w.start.add(const Duration(minutes: 2, seconds: 30)),
      const BpValue(120, 80),
    );
    expect(offlineBpTeacherPairs([w], [reading]), isEmpty);
    expect(
      offlineBpTeacherPairs([w], [reading], window: ownoopTeacherWindow),
      hasLength(1),
    );
  });

  test('the strap\'s estimates are each the median of their neighbours '
      'within twenty minutes', () {
    // A window every minute: 120 then 140 by turns, and one at 200.
    final start = DateTime.utc(2026, 12, 16, 8);
    OfflineBpEstimate e(int m, double sys) => OfflineBpEstimate(
      BpRecording(
        id: 'm$m',
        start: start.add(Duration(minutes: m)),
        night: false,
        shape: null,
      ),
      BpValue(sys, 80),
    );
    final raw = [
      for (var m = 0; m < 60; m++) e(m, m == 30 ? 200 : (m.isEven ? 120 : 140)),
    ];
    final smooth = ownoopSmoothed(raw);
    final at30 = smooth.firstWhere((x) => x.recording.id == 'm30');
    expect(at30.value.systolic, inInclusiveRange(120, 140), reason: 'no spike');
    // Far from anything else, a window stands alone.
    final lone = ownoopSmoothed([e(0, 125), e(90, 135)]);
    expect([for (final x in lone) x.value.systolic], [125, 135]);
  });

  test('checks may hold the cuff against the estimate as shown', () {
    var asked = 0;
    final checks = offlineBpChecks(
      teacher: [
        for (var i = 0; i < 60; i += 2) (windows[i], BpValue(pressure(i), 80)),
      ],
      cuff: [
        for (final i in [1, 25, 49]) (windows[i], BpValue(pressure(i) + 5, 82)),
      ],
      isTest: (_) => true,
      version: OfflineBpVersion.v1,
      estimateOf: (m, r) {
        asked++;
        return const BpValue(100, 60);
      },
    );
    expect(asked, checks.length);
    expect(checks.every((c) => c.estimate.systolic == 100), isTrue);
  });
}
