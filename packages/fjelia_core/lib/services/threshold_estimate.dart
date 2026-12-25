/// LT1 and LT2 from ordinary training, without a test and without choosing
/// an activity.
///
/// LT2: the heart rate held over 20 to 60 minutes in the hardest sessions,
/// as in the 30-minute time trial, found wherever it happened (a race, a
/// tempo run). Such an effort shows that the threshold is at least there, so
/// it never argues for a lower one.
///
/// LT1: up to it the heart rate stays with the pace, above it it drifts away
/// (more than 5 % between the halves). One run says little; all steady runs
/// together show where drifting becomes the rule. That alone is loose, so it
/// is weighed with where LT1 usually lies below LT2.
library;

import 'dart:math' as math;

import 'vo2max_estimate.dart' show SessionSample;

/// The heart rate a session held longest at its hardest: [bpm] over
/// [minutes], and the flat-equivalent speed (m/s) of its fastest stretch of
/// that length.
typedef HardEffort = ({int minutes, double bpm, double? speed});

/// A steady run: its mean heart rate and how far the heart rate drifted from
/// the pace, in percent.
typedef DriftRun = ({double bpm, double drift});

/// How much above LT2 a heart rate held this long may lie.
const _minutes = {20: 1.02, 30: 1.0, 45: 1.0, 60: 1.0};

const _bin = 10;

typedef _Bins = ({List<double?> hr, List<double?> speed});

_Bins _bins(List<SessionSample> samples) {
  final n = samples.isEmpty
      ? 0
      : math.min(samples.last.t ~/ _bin + 1, 6 * 3600 ~/ _bin);
  final hr = List<(double, int)>.filled(n, (0, 0));
  final v = List<(double, int)>.filled(n, (0, 0));
  final ele = List<(double, int)>.filled(n, (0, 0));
  void add(List<(double, int)> to, int i, double? x) {
    if (x != null) to[i] = (to[i].$1 + x, to[i].$2 + 1);
  }

  for (final s in samples) {
    final i = s.t ~/ _bin;
    if (i >= n) break;
    add(hr, i, s.hr);
    add(v, i, s.v);
    add(ele, i, s.ele);
  }
  double? mean((double, int) x) => x.$2 == 0 ? null : x.$1 / x.$2;
  final speeds = [for (final x in v) mean(x)];
  final heights = [for (final x in ele) mean(x)];
  return (
    hr: [for (final x in hr) mean(x)],
    speed: [
      for (var i = 0; i < n; i++)
        if (speeds[i] case final s?) s * _hill(speeds, heights, i) else null,
    ],
  );
}

/// What a metre costs on the slope around [i] against a flat one (Minetti
/// 2002), over a minute: single heights jump.
double _hill(List<double?> speed, List<double?> ele, int i) {
  final a = math.max(0, i - 3), b = math.min(ele.length - 1, i + 3);
  final from = ele[a], to = ele[b];
  if (from == null || to == null) return 1;
  var metres = 0.0;
  for (var k = a; k < b; k++) {
    metres += (speed[k] ?? 0) * _bin;
  }
  if (metres < 20) return 1;
  final g = ((to - from) / metres).clamp(-.15, .2);
  final cost =
      155.4 * math.pow(g, 5) -
      30.4 * math.pow(g, 4) -
      43.3 * math.pow(g, 3) +
      46.3 * g * g +
      19.5 * g +
      3.6;
  return cost / 3.6;
}

/// The best mean over [window] bins with hardly a gap.
double? _best(List<double?> values, int window) {
  double? best;
  var sum = 0.0, n = 0;
  for (var i = 0; i < values.length; i++) {
    if (values[i] case final v?) {
      sum += v;
      n++;
    }
    if (i >= window) {
      if (values[i - window] case final v?) {
        sum -= v;
        n--;
      }
    }
    if (i >= window - 1 && n > window * .9) {
      final mean = sum / n;
      if (best == null || mean > best) best = mean;
    }
  }
  return best;
}

/// The sustained efforts of a session, for LT2.
List<HardEffort> hardEfforts(List<SessionSample> samples) {
  final b = _bins(samples);
  return [
    for (final minutes in _minutes.keys)
      if (_best(b.hr, minutes * 60 ~/ _bin) case final bpm?)
        (
          minutes: minutes,
          bpm: bpm,
          speed: _best(b.speed, minutes * 60 ~/ _bin),
        ),
  ];
}

/// How the heart rate of a run drifted; null unless it was steady for half
/// an hour and more after the first ten minutes.
DriftRun? driftOf(List<SessionSample> samples) {
  final b = _bins(samples);
  const from = 600 ~/ _bin;
  final to = math.min(b.hr.length, 6000 ~/ _bin);
  if (to - from < 1800 ~/ _bin) return null;
  final steady = [
    for (var i = from; i < to; i++)
      if ((b.speed[i], b.hr[i]) case (final v?, final h?) when v > 1.6) (v, h),
  ];
  if (steady.length < .9 * (to - from)) return null;
  double mean(Iterable<double> x) => x.reduce((a, b) => a + b) / x.length;
  final speed = mean(steady.map((s) => s.$1));
  final spread = math.sqrt(
    mean(steady.map((s) => (s.$1 - speed) * (s.$1 - speed))),
  );
  if (spread > .13 * speed) return null; // intervals, a race's hills
  final half = steady.length ~/ 2;
  double perBeat(Iterable<(double, double)> part) =>
      mean(part.map((s) => s.$1)) / mean(part.map((s) => s.$2));
  return (
    bpm: mean(steady.map((s) => s.$2)),
    drift: (perBeat(steady.take(half)) / perBeat(steady.skip(half)) - 1) * 100,
  );
}

/// A threshold worked out from [sessions] sessions, the newest on [date].
typedef ThresholdEstimate = ({
  int bpm,
  int low,
  int high,
  int sessions,
  DateTime date,
  int? paceSecPerKm,
});

/// LT2 from the efforts of the last year. An effort counts from 88 % of the
/// maximum heart rate, and two sessions must agree within 5 bpm: one alone
/// may be a sensor's error. Null without: easy training does not show it.
ThresholdEstimate? lt2FromEfforts(
  Iterable<({DateTime at, List<HardEffort> efforts})> sessions, {
  required int maxHr,
  bool pace = true,
}) {
  final hard = <({DateTime at, double lt2, double? speed})>[];
  for (final s in sessions) {
    double? lt2, speed;
    for (final e in s.efforts) {
      if (e.bpm < .88 * maxHr) continue;
      final value = e.bpm / _minutes[e.minutes]!;
      if (lt2 == null || value > lt2) lt2 = value;
      if (e.speed case final v?) {
        // As what could be held for an hour (Riegel).
        final hour = v * math.pow(e.minutes / 60, .06);
        if (speed == null || hour > speed) speed = hour;
      }
    }
    if (lt2 != null) hard.add((at: s.at, lt2: lt2, speed: speed));
  }
  hard.sort((a, b) => b.lt2.compareTo(a.lt2));
  for (var i = 0; i + 1 < hard.length; i++) {
    final a = hard[i], b = hard[i + 1];
    if (a.lt2 - b.lt2 > 5) continue;
    // Above 95 % of the maximum it is no threshold any more.
    final bpm = math.min((a.lt2 + b.lt2) / 2, .95 * maxHr).round();
    final speeds = [?a.speed, ?b.speed];
    return (
      bpm: bpm,
      low: bpm - 4,
      high: math.min(bpm + 4, maxHr - 2),
      sessions: [
        for (final h in hard)
          if (h.lt2 >= b.lt2 - 5 && h.lt2 <= a.lt2) h,
      ].length,
      date: a.at.isAfter(b.at) ? a.at : b.at,
      paceSecPerKm: !pace || speeds.isEmpty
          ? null
          : (1000 / speeds.reduce(math.max)).round(),
    );
  }
  return null;
}

/// LT1 from the drift of the steady runs of the last half year, given [lt2].
/// Null without ten of them.
ThresholdEstimate? lt1FromDrift(
  Iterable<({DateTime at, DriftRun run})> sessions, {
  required int lt2,
}) {
  final runs = [
    for (final s in sessions)
      if (s.run.bpm < .96 * lt2) s,
  ];
  if (runs.length < 10) return null;
  // Usually about 17 % below LT2, give or take 5 bpm.
  final usual = .83 * lt2;
  const often = .62, seldom = .3; // how many drift above, and below
  final chance = <int, double>{};
  for (var bpm = (.7 * lt2).round(); bpm <= (.94 * lt2).round(); bpm++) {
    var log = -math.pow((bpm - usual) / 5, 2) / 2;
    for (final r in runs) {
      final p = r.run.bpm <= bpm ? seldom : often;
      log += math.log(r.run.drift >= 5 ? p : 1 - p);
    }
    chance[bpm] = log;
  }
  final top = chance.values.reduce(math.max);
  var sum = 0.0, mean = 0.0;
  chance.updateAll((_, log) => math.exp(log - top));
  chance.forEach((bpm, p) {
    sum += p;
    mean += bpm * p;
  });
  mean /= sum;
  var variance = 0.0;
  chance.forEach((bpm, p) => variance += (bpm - mean) * (bpm - mean) * p);
  // LT2 itself is only known to a few beats.
  final spread = math.sqrt(variance / sum + 12).round();
  return (
    bpm: mean.round(),
    low: mean.round() - spread,
    high: mean.round() + spread,
    sessions: runs.length,
    date: runs.map((r) => r.at).reduce((a, b) => a.isAfter(b) ? a : b),
    paceSecPerKm: null,
  );
}
