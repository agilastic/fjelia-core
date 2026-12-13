/// The strap's research blood pressure fitted on the phone, the Hilo way:
/// the bracelet's own readings at the same time teach the slopes, any cuff
/// sets the level, and each cuff reading is checked against an estimate
/// from what came before it alone. Pure computation.
library;

import 'dart:math' as math;

import 'hilo/offline_bp.dart';

/// How many checked cuff readings the strap's estimate needs to be drawn.
const ownoopMinChecks = 3;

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
  });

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
    Duration? gap;
    for (final w in windows) {
      if (used.contains(w.id)) continue;
      final d = w.start.add(middle).difference(c.at).abs();
      if (d > ownoopCuffPairWindow) continue;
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
}) {
  OwnoopBpFit? best;
  for (final e in windowsBySlot.entries) {
    final windows = e.value;
    // During a cuff reading the bracelet echoes the cuff: no teacher then.
    final t = offlineBpTeacherPairs(
      windows,
      teacher,
      calibrations: [for (final c in cuff) c.at],
    );
    final c = ownoopCuffPairs(windows, cuff);
    final model = OfflineBpModel.fit(teacher: t, cuff: c);
    if (model == null) continue;
    final estimates = [
      for (final w in windows)
        if (model.estimate(w) case final v?
            when v.systolic.isFinite &&
                v.diastolic.isFinite &&
                v.systolic > v.diastolic)
          OfflineBpEstimate(w, v),
    ];
    final checks = offlineBpChecks(
      teacher: t,
      cuff: c,
      isTest: (_) => true,
      version: OfflineBpVersion.v1,
    );
    final fit = OwnoopBpFit(
      slot: e.key,
      estimates: estimates,
      checks: checks,
      teacherPairs: model.teacherPairs,
      cuffPairs: model.cuffPairs,
      showable:
          checks.length >= minChecks &&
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

/// Whether the checks were closer to the cuff than its earlier mean alone.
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
  });

  /// How far the checks were off, the estimate's and the cuff mean's.
  final OfflineBpScore? score;

  /// Checked, but not closer to the cuff than its earlier mean alone.
  bool get notBetter =>
      score != null && score!.estimate.systolic >= score!.baseline.systolic;

  /// The bracelet's readings and the cuff readings that met a strap window
  /// (best slot), and the cuff readings checked against an earlier fit.
  final int teacherPairs, cuffPairs, checks;
  final bool showable;

  /// Bracelet pairs still missing for a fit.
  int get teacherNeeded => teacherPairs >= offlineBpMinTeacher
      ? 0
      : offlineBpMinTeacher - teacherPairs;

  /// Measurements with a cuff and the strap still needed: one sets the
  /// level, the rounds of one at least half an hour later check it.
  int get sessionsNeeded => cuffPairs == 0
      ? 2
      : checks >= ownoopMinChecks
      ? 0
      : 1;

  /// Calibrated and checked, but the estimate does not vary like blood
  /// pressure yet: more measurements on other days help.
  bool get flat =>
      teacherNeeded == 0 && sessionsNeeded == 0 && !showable && !notBetter;

  bool get done => showable;
}

/// The fit ([ownoopBpFit]) and where the calibration stands.
({OwnoopBpFit? fit, OwnoopBpProgress progress}) ownoopBpStatus({
  required Map<String, List<BpRecording>> windowsBySlot,
  required List<BpReading> teacher,
  required List<BpReading> cuff,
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
      ),
    );
  }
  // No fit yet: the slot with the most pairs says what is missing.
  var bestTeacher = 0, bestCuff = 0;
  for (final windows in windowsBySlot.values) {
    final t = offlineBpTeacherPairs(
      windows,
      teacher,
      calibrations: [for (final c in cuff) c.at],
    ).where((p) => p.$1.shape != null).length;
    final c = ownoopCuffPairs(windows, cuff).length;
    if (t > bestTeacher || (t == bestTeacher && c > bestCuff)) {
      bestTeacher = t;
      bestCuff = c;
    }
  }
  return (
    fit: null,
    progress: OwnoopBpProgress(
      teacherPairs: bestTeacher,
      cuffPairs: bestCuff,
      checks: 0,
      showable: false,
    ),
  );
}
