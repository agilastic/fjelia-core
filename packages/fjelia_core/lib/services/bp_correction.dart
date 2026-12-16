/// What else moves blood pressure beyond what a device estimates: each
/// cuff reading against the estimate of the same moment (its error), and
/// the day's circumstances beside it (night HRV, resting heart rate, night
/// stress, sleep, training …). A circumstance is used to correct estimates
/// only once it has shown, day by day, that it makes them closer to the
/// cuff: each day estimated from all the others alone ([bpCovariateSearch]).
///
/// Found by looking (16 Dec 2026, one person, about 25 cuff readings with a
/// bracelet reading beside them on 22 days): night stress came closest
/// (r +0.45, half a mmHg closer), the night HRV not (no closer than the
/// bracelet's mean error). Too few days to decide: this decides by itself
/// as readings come.
///
/// The same on the phone and the computer. Pure computation.
library;

import 'dart:math' as math;

import 'hilo/offline_bp.dart' show BpValue;

/// The circumstances looked at, by name: what [bpDayCovariates] fills in.
abstract final class BpCovariate {
  /// Night HRV, ms from the 28 days before.
  static const hrv = 'hrv';

  /// Resting heart rate, bpm from the 28 days before.
  static const restingHr = 'resting_hr';

  /// Stress during the night (0–100), from the 28 days before.
  static const nightStress = 'night_stress';

  /// The day before's mean stress (0–100), from the 28 days before.
  static const dayStressBefore = 'day_stress_before';

  /// Hours slept, from the 28 days before.
  static const sleepHours = 'sleep_hours';

  /// When sleep began, hours after midnight of the day before (23.5 =
  /// half past eleven, 25 = one in the night).
  static const bedtime = 'bedtime';

  /// Training load of the day before.
  static const loadBefore = 'load_before';

  /// Training load of the three days before.
  static const load3Days = 'load_3_days';

  static const all = [
    hrv,
    restingHr,
    nightStress,
    dayStressBefore,
    sleepHours,
    bedtime,
    loadBefore,
    load3Days,
  ];
}

/// One cuff reading against an estimate of the same moment.
class BpErrorSample {
  const BpErrorSample({
    required this.at,
    required this.error,
    this.covariates = const {},
  });
  final DateTime at;

  /// The cuff minus the estimate, mmHg.
  final BpValue error;

  /// The day's circumstances by [BpCovariate] name; missing ones absent.
  final Map<String, double> covariates;
}

/// What one circumstance does for the estimates.
class BpCovariateResult {
  const BpCovariateResult({
    required this.covariate,
    required this.samples,
    required this.days,
    required this.correlation,
    required this.before,
    required this.after,
    required this.slope,
    required this.centre,
  });
  final String covariate;
  final int samples, days;

  /// Of the circumstance with the systolic error.
  final double correlation;

  /// Mean absolute error with the estimates' mean error taken off, and with
  /// the circumstance's correction too, each day from the other days alone.
  final BpValue before, after;

  /// mmHg per unit of the circumstance, systolic and diastolic, fitted on
  /// every sample.
  final BpValue slope;

  /// The circumstance's mean over the samples: the correction is zero there.
  final double centre;

  /// How much closer the systolic estimates came, mmHg.
  double get gain => before.systolic - after.systolic;
}

/// Each circumstance of [BpCovariate.all] with at least [minDays] days of
/// samples, the most helpful first.
List<BpCovariateResult> bpCovariateSearch(
  List<BpErrorSample> samples, {
  int minDays = 8,
}) {
  final results = <BpCovariateResult>[];
  for (final name in BpCovariate.all) {
    final with_ = [
      for (final s in samples)
        if (s.covariates[name] case final v? when v.isFinite) (s, v),
    ];
    DateTime dayOf(DateTime t) {
      final l = t.toLocal();
      return DateTime(l.year, l.month, l.day);
    }

    final days = {for (final (s, _) in with_) dayOf(s.at)}.toList()..sort();
    if (days.length < minDays) continue;
    final xs = [for (final (_, v) in with_) v];
    // Each day from the other days alone.
    final before = [0.0, 0.0], after = [0.0, 0.0];
    for (final d in days) {
      final train = [
        for (final p in with_)
          if (dayOf(p.$1.at) != d) p,
      ];
      final test = [
        for (final p in with_)
          if (dayOf(p.$1.at) == d) p,
      ];
      for (final (i, sys) in [(0, true), (1, false)]) {
        final tx = [for (final (_, v) in train) v];
        final ty = [for (final (s, _) in train) s.error.of(sys)];
        final (a, b) = _line(tx, ty);
        final c = _mean(ty);
        for (final (s, v) in test) {
          before[i] += (s.error.of(sys) - c).abs();
          after[i] += (s.error.of(sys) - (a + b * v)).abs();
        }
      }
    }
    final n = with_.length;
    final (_, bs) = _line(xs, [for (final (s, _) in with_) s.error.systolic]);
    final (_, bd) = _line(xs, [for (final (s, _) in with_) s.error.diastolic]);
    results.add(
      BpCovariateResult(
        covariate: name,
        samples: n,
        days: days.length,
        correlation: _correlation(xs, [
          for (final (s, _) in with_) s.error.systolic,
        ]),
        before: BpValue(before[0] / n, before[1] / n),
        after: BpValue(after[0] / n, after[1] / n),
        slope: BpValue(bs, bd),
        centre: _mean(xs),
      ),
    );
  }
  return results..sort((a, b) => b.gain.compareTo(a.gain));
}

/// A correction of estimates by one circumstance, proven day by day.
class BpCorrection {
  const BpCorrection(this.result);
  final BpCovariateResult result;
  String get covariate => result.covariate;

  /// [estimate] corrected for the circumstance's [value] that day; as it
  /// was without one.
  BpValue apply(BpValue estimate, double? value) {
    if (value == null || !value.isFinite) return estimate;
    final dx = value - result.centre;
    return BpValue(
      estimate.systolic + result.slope.systolic * dx,
      estimate.diastolic + result.slope.diastolic * dx,
    );
  }
}

/// Days of samples a correction needs before it is used.
const bpCorrectionMinDays = 20;

/// How much closer (systolic, mmHg) the estimates must come, day by day.
const bpCorrectionMinGain = 0.5;

/// The most helpful circumstance of [samples] when it is proven: at least
/// [bpCorrectionMinDays] days, the systolic estimates at least
/// [bpCorrectionMinGain] mmHg closer and the diastolic not further off;
/// null otherwise, and then estimates stay as they are.
BpCorrection? bpCorrection(List<BpErrorSample> samples) {
  for (final r in bpCovariateSearch(samples, minDays: bpCorrectionMinDays)) {
    if (r.gain >= bpCorrectionMinGain &&
        r.after.diastolic <= r.before.diastolic) {
      return BpCorrection(r);
    }
  }
  return null;
}

/// The value of [series] (one per day) on [day] as a deviation from its
/// mean over the [days] days before; null without the day or with fewer
/// than [minDays] days before it.
double? bpDeviation(
  Map<DateTime, double> series,
  DateTime day, {
  int days = 28,
  int minDays = 7,
}) {
  final v = series[day];
  if (v == null) return null;
  final before = [
    for (var i = 1; i <= days; i++)
      ?series[DateTime(day.year, day.month, day.day - i)],
  ];
  if (before.length < minDays) return null;
  return v - _mean(before);
}

double _mean(List<double> v) => v.reduce((a, b) => a + b) / v.length;

/// Intercept and slope of y on x; flat without spread in x.
(double, double) _line(List<double> x, List<double> y) {
  final mx = _mean(x), my = _mean(y);
  var sxy = 0.0, sxx = 0.0;
  for (var i = 0; i < x.length; i++) {
    sxy += (x[i] - mx) * (y[i] - my);
    sxx += (x[i] - mx) * (x[i] - mx);
  }
  final b = sxx == 0 ? 0.0 : sxy / sxx;
  return (my - b * mx, b);
}

double _correlation(List<double> x, List<double> y) {
  final mx = _mean(x), my = _mean(y);
  var sxy = 0.0, sxx = 0.0, syy = 0.0;
  for (var i = 0; i < x.length; i++) {
    sxy += (x[i] - mx) * (y[i] - my);
    sxx += (x[i] - mx) * (x[i] - mx);
    syy += (y[i] - my) * (y[i] - my);
  }
  return sxx == 0 || syy == 0 ? 0 : sxy / math.sqrt(sxx * syy);
}
