/// The strap's research blood pressure fitted on the phone, the Hilo way:
/// the bracelet's own readings at the same time teach the slopes, any cuff
/// sets the level, and each cuff reading is checked against an estimate
/// from what came before it alone. Pure computation.
library;

import 'dart:math' as math;

import 'hilo/offline_bp.dart';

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
  final int teacherPairs, cuffPairs;

  /// Whether it may be drawn: the estimates vary like blood pressure and
  /// enough cuff readings checked them.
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
  int minChecks = 3,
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
      showable: checks.length >= minChecks && _spread(estimates) >= minSpread,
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
