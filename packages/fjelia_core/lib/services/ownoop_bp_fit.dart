/// The strap's research blood pressure fitted on the phone, the Hilo way:
/// the bracelet's own readings at the same time teach the slopes, the
/// latest cuff round sets the level (as a calibration does), and each cuff
/// reading is checked against an estimate from what came before it alone,
/// beside that latest round alone. Without a bracelet (most people have
/// only the strap) the cuff readings teach the slopes too. Pure
/// computation.
library;

import 'dart:math' as math;

import 'hilo/offline_bp.dart';

/// How many checked cuff readings the strap's estimate needs to be drawn.
const ownoopMinChecks = 3;

/// On how many days its checks must lie: the three rounds of one
/// measurement say little about another day (16 Dec 2026: three checks,
/// all of one morning).
const ownoopMinCheckDays = 3;

/// How far a bracelet reading may be from a strap window's middle to teach
/// it. The strap's windows and the bracelet's readings are not taken
/// together, and pressure at rest changes little in minutes: three
/// minutes gave about a sixth more pairs than the bracelet's own minute.
const ownoopTeacherWindow = Duration(minutes: 3);

/// Each strap estimate is the median of the strap's windows this far either
/// side of it. A 30 s window of the strap is noisier than a recording of
/// the bracelet: over ±20 minutes the checks came 5.1 → 3.9 mmHg systolic
/// (16 Dec 2026, nine checks on two days; ±5 and ±10 minutes did not
/// help). The checks are made of the smoothed estimates too, so they test
/// what is shown.
const ownoopSmoothing = Duration(minutes: 20);

/// The median of [values].
double _median(List<double> values) {
  final s = [...values]..sort();
  final m = s.length ~/ 2;
  return s.length.isOdd ? s[m] : (s[m - 1] + s[m]) / 2;
}

/// [estimates] (by time) each as the median of those within [span] of it.
List<OfflineBpEstimate> ownoopSmoothed(
  List<OfflineBpEstimate> estimates, {
  Duration span = ownoopSmoothing,
}) {
  final sorted = [...estimates]
    ..sort((a, b) => a.recording.start.compareTo(b.recording.start));
  final out = <OfflineBpEstimate>[];
  var lo = 0, hi = 0;
  for (final e in sorted) {
    final t = e.recording.start;
    while (sorted[lo].recording.start.isBefore(t.subtract(span))) {
      lo++;
    }
    while (hi < sorted.length &&
        !sorted[hi].recording.start.isAfter(t.add(span))) {
      hi++;
    }
    final near = sorted.sublist(lo, hi);
    out.add(
      OfflineBpEstimate(
        e.recording,
        BpValue(
          _median([for (final x in near) x.value.systolic]),
          _median([for (final x in near) x.value.diastolic]),
        ),
      ),
    );
  }
  return out;
}

/// The rounds of one measurement with the cuff (Measure blood pressure).
const ownoopRoundsPerSession = 3;

/// How far a cuff reading may be from a strap window's middle to pair.
const ownoopCuffPairWindow = Duration(minutes: 3);

/// What the strap's blood pressure comes to.
class OwnoopBpFit {
  const OwnoopBpFit({
    required this.slot,
    required this.estimates,
    required this.checks,
    required this.teacherPairs,
    required this.cuffPairs,
    required this.showable,
    this.cuffTaught = false,
  });

  /// Taught by the cuff readings, without enough of the bracelet's.
  final bool cuffTaught;

  /// The optical slot (A or B) the fit uses: the one with more teacher pairs.
  final String slot;
  final List<OfflineBpEstimate> estimates;

  /// Each cuff reading against the estimate from before it alone.
  final List<OfflineBpCheck> checks;

  /// How far the checks were off: the estimate's mean absolute error and
  /// that of the cuff's earlier mean alone; null without checks.
  OfflineBpScore? get score => OfflineBpScore.of(checks);
  final int teacherPairs, cuffPairs;

  /// Whether it may be drawn: the estimates vary like blood pressure, enough
  /// cuff readings checked them, and the checks were closer to the cuff
  /// than its earlier mean alone (systolic).
  final bool showable;
}

/// Each of [cuff]'s readings with the strap window whose middle is nearest,
/// within [ownoopCuffPairWindow]; each window once.
List<(BpRecording, BpValue)> ownoopCuffPairs(
  List<BpRecording> windows,
  List<BpReading> cuff,
) {
  const middle = Duration(seconds: 15);
  final used = <String>{};
  final pairs = <(BpRecording, BpValue)>[];
  for (final c in cuff) {
    BpRecording? best;
    final target = c.at.microsecondsSinceEpoch - middle.inMicroseconds;
    int? gap;
    for (final w in windows) {
      if (used.contains(w.id)) continue;
      final d = (w.start.microsecondsSinceEpoch - target).abs();
      if (d > ownoopCuffPairWindow.inMicroseconds) continue;
      if (gap == null || d < gap) {
        gap = d;
        best = w;
      }
    }
    if (best == null) continue;
    used.add(best.id);
    pairs.add((best, c.value));
  }
  return pairs;
}

/// The fit of the strap's windows per slot ([windowsBySlot]) with the
/// bracelet's readings ([teacher]) and [cuff] readings; null while no slot
/// has enough teacher pairs and a cuff pair. Drawn ([OwnoopBpFit.showable])
/// only when the systolic estimates vary at least [minSpread] mmHg and at
/// least [minChecks] cuff readings were checked.
OwnoopBpFit? ownoopBpFit({
  required Map<String, List<BpRecording>> windowsBySlot,
  required List<BpReading> teacher,
  required List<BpReading> cuff,
  double minSpread = 3,
  int minChecks = ownoopMinChecks,
  int minCheckDays = ownoopMinCheckDays,
}) {
  OwnoopBpFit? best;
  for (final e in windowsBySlot.entries) {
    final windows = e.value;
    // During a cuff reading the bracelet echoes the cuff: no teacher then.
    final t = offlineBpTeacherPairs(
      windows,
      teacher,
      calibrations: [for (final c in cuff) c.at],
      window: ownoopTeacherWindow,
    );
    final c = ownoopCuffPairs(windows, cuff);
    // Without enough of the bracelet's readings (no Hilo), the cuff's teach
    // the slopes as well; a check then learns only from cuff readings at
    // least half an hour before it, not from its own measurement.
    final cuffTaught =
        t.where((p) => p.$1.shape != null).length < offlineBpMinTeacher;
    final teach = cuffTaught ? [...t, ...c] : t;
    final model = OfflineBpModel.fit(
      teacher: teach,
      cuff: c,
      level: OfflineBpLevel.latestRound,
    );
    if (model == null) continue;
    // Each window's estimate, then smoothed over its neighbours.
    final estimates = ownoopSmoothed([
      for (final w in windows)
        if (model.estimate(w) case final v?
            when v.systolic.isFinite &&
                v.diastolic.isFinite &&
                v.systolic > v.diastolic)
          OfflineBpEstimate(w, v),
    ]);
    final checks = offlineBpChecks(
      teacher: teach,
      cuff: c,
      isTest: (_) => true,
      version: OfflineBpVersion.v1,
      teacherGap: cuffTaught ? const Duration(minutes: 30) : Duration.zero,
      level: OfflineBpLevel.latestRound,
      // Checked as shown: the median of the windows around the reading.
      estimateOf: (m, r) {
        final near = [
          for (final w in windows)
            if (w.start.difference(r.start).abs() <= ownoopSmoothing)
              ?m.estimate(w),
        ];
        return near.isEmpty
            ? null
            : BpValue(
                _median([for (final v in near) v.systolic]),
                _median([for (final v in near) v.diastolic]),
              );
      },
    );
    final fit = OwnoopBpFit(
      slot: e.key,
      estimates: estimates,
      checks: checks,
      teacherPairs: model.teacherPairs,
      cuffPairs: model.cuffPairs,
      cuffTaught: cuffTaught,
      showable:
          checks.length >= minChecks &&
          ownoopCheckDays(checks) >= minCheckDays &&
          _spread(estimates) >= minSpread &&
          _beatsBaseline(checks),
    );
    if (best == null ||
        fit.teacherPairs > best.teacherPairs ||
        (fit.teacherPairs == best.teacherPairs &&
            fit.checks.length > best.checks.length)) {
      best = fit;
    }
  }
  return best;
}

/// On how many days (local) [checks] lie.
int ownoopCheckDays(Iterable<OfflineBpCheck> checks) => {
  for (final c in checks)
    DateTime(c.at.toLocal().year, c.at.toLocal().month, c.at.toLocal().day),
}.length;

/// Whether the checks were closer to the cuff than its latest round alone.
bool _beatsBaseline(List<OfflineBpCheck> checks) {
  final s = OfflineBpScore.of(checks);
  return s != null && s.estimate.systolic < s.baseline.systolic;
}

/// The standard deviation of the systolic estimates.
double _spread(List<OfflineBpEstimate> estimates) {
  if (estimates.length < 2) return 0;
  final sys = [for (final e in estimates) e.value.systolic];
  final mean = sys.reduce((a, b) => a + b) / sys.length;
  var v = 0.0;
  for (final s in sys) {
    v += (s - mean) * (s - mean);
  }
  return math.sqrt(v / sys.length);
}

/// Where the strap's calibration stands, also before it can be fitted: what
/// it has, and what is still needed.
class OwnoopBpProgress {
  const OwnoopBpProgress({
    required this.teacherPairs,
    required this.cuffPairs,
    required this.checks,
    required this.showable,
    this.score,
    this.cuffTaught = true,
    this.checkDays = 0,
  });

  /// On how many days the checks lie ([ownoopMinCheckDays] needed).
  final int checkDays;

  /// Calibrated with the cuff alone, the bracelet's readings too few (or
  /// none): then [teacherPairs] counts the cuff's as well.
  final bool cuffTaught;

  /// How far the checks were off, the estimate's and the cuff mean's.
  final OfflineBpScore? score;

  /// Checked, but not closer to the cuff than its earlier mean alone.
  bool get notBetter =>
      score != null && score!.estimate.systolic >= score!.baseline.systolic;

  /// The bracelet's readings and the cuff readings that met a strap window
  /// (best slot), and the cuff readings checked against an earlier fit.
  final int teacherPairs, cuffPairs, checks;
  final bool showable;

  /// Bracelet pairs still missing for a fit; none needed when the cuff
  /// teaches.
  int get teacherNeeded => cuffTaught || teacherPairs >= offlineBpMinTeacher
      ? 0
      : offlineBpMinTeacher - teacherPairs;

  /// Measurements with a cuff and the strap still needed. With the
  /// bracelet: one sets the level, the rounds of one at least half an hour
  /// later check it. With the cuff alone: enough sessions to teach
  /// ([offlineBpMinTeacher] pairs, [ownoopRoundsPerSession] each), and one
  /// more to check.
  int get sessionsNeeded {
    // Checked enough, but on too few days: one measurement on each day
    // still missing.
    if (checks >= ownoopMinChecks) {
      return math.max(0, ownoopMinCheckDays - checkDays);
    }
    if (!cuffTaught) {
      final first = cuffPairs == 0 ? 2 : 1;
      return math.max(first, ownoopMinCheckDays - checkDays);
    }
    final missing = math.max(0, offlineBpMinTeacher - cuffPairs);
    return (missing + ownoopRoundsPerSession - 1) ~/ ownoopRoundsPerSession + 1;
  }

  /// Calibrated and checked, but the estimate does not vary like blood
  /// pressure yet: more measurements on other days help.
  bool get flat =>
      teacherNeeded == 0 && sessionsNeeded == 0 && !showable && !notBetter;

  bool get done => showable;
}

/// The fit ([ownoopBpFit]) and where the calibration stands. [bracelet]:
/// a Hilo bracelet is paired, so its readings will teach; without one the
/// cuff does.
({OwnoopBpFit? fit, OwnoopBpProgress progress}) ownoopBpStatus({
  required Map<String, List<BpRecording>> windowsBySlot,
  required List<BpReading> teacher,
  required List<BpReading> cuff,
  bool bracelet = false,
}) {
  final fit = ownoopBpFit(
    windowsBySlot: windowsBySlot,
    teacher: teacher,
    cuff: cuff,
  );
  if (fit != null) {
    return (
      fit: fit,
      progress: OwnoopBpProgress(
        teacherPairs: fit.teacherPairs,
        cuffPairs: fit.cuffPairs,
        checks: fit.checks.length,
        showable: fit.showable,
        score: fit.score,
        cuffTaught: fit.cuffTaught,
        checkDays: ownoopCheckDays(fit.checks),
      ),
    );
  }
  // No fit yet: the slot with the most pairs says what is missing.
  var bestTeacher = 0, bestCuff = 0;
  var cuffShaped = 0;
  for (final windows in windowsBySlot.values) {
    final t = offlineBpTeacherPairs(
      windows,
      teacher,
      calibrations: [for (final c in cuff) c.at],
      window: ownoopTeacherWindow,
    ).where((p) => p.$1.shape != null).length;
    final pairs = ownoopCuffPairs(windows, cuff);
    final c = pairs.length;
    cuffShaped = math.max(
      cuffShaped,
      pairs.where((p) => p.$1.shape != null).length,
    );
    if (t > bestTeacher || (t == bestTeacher && c > bestCuff)) {
      bestTeacher = t;
      bestCuff = c;
    }
  }
  return (
    fit: null,
    progress: bracelet || bestTeacher >= offlineBpMinTeacher
        ? OwnoopBpProgress(
            teacherPairs: bestTeacher,
            cuffPairs: bestCuff,
            checks: 0,
            showable: false,
            cuffTaught: false,
          )
        // No bracelet: the cuff teaches; what counts is its pairs with a
        // pulse shape.
        : OwnoopBpProgress(
            teacherPairs: bestTeacher,
            cuffPairs: math.max(bestCuff, cuffShaped),
            checks: 0,
            showable: false,
          ),
  );
}
