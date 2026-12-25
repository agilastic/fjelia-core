/// VO2max from ordinary training: what speed or power costs in oxygen
/// against the share of the heart-rate reserve it took, over many sessions.
///
/// Oxygen cost by the ACSM equations; share of the heart-rate reserve as the
/// share of the oxygen reserve (Swain & Leutholtz 1997). One session says
/// little (nearly 4 ml/kg/min apart from run to run), so sessions feed one
/// slowly moving value, the outlying ones with less weight. Exercise-based
/// estimates are right on average but can be 10 ml/kg/min off for one person
/// (Molina-Garcia et al. 2022): the value always comes with its range.
library;

import 'dart:convert';
import 'dart:math' as math;

import '../models/heart_rate.dart';

/// Bumped when a session has to be read from its samples again.
const sessionReadingAlgorithm = 2;

enum Vo2Sport { running, cycling }

/// A steady stretch of a session. [load] is metres per minute corrected for
/// the climb (running) or watts (cycling).
typedef Vo2Segment = ({double hr, double load});

/// What one session gives: its steady stretches, and the highest heart rate
/// held for 15 seconds (a spike of the sensor is not a maximum).
typedef Vo2Session = ({List<Vo2Segment> segments, int? peak});

const _window = 240, _lead = 90, _lag = 30, _step = 120;

/// One stored sample: seconds from the start, and what it carries.
typedef SessionSample = ({
  double t,
  double? hr,
  double? v,
  double? ele,
  double? w,
});

/// A session's stored samples (`t` ms, `hr`, `spd` m/s, `ele` m, `w`) by
/// time; empty for anything unreadable.
List<SessionSample> readSessionSamples(String? samplesJson) {
  if (samplesJson == null || samplesJson.isEmpty) return const [];
  final Object? decoded;
  try {
    decoded = jsonDecode(samplesJson);
  } on FormatException {
    return const [];
  }
  if (decoded is! List) return const [];
  final rows = <SessionSample>[];
  double? number(Object? v) => v is num && v.isFinite ? v.toDouble() : null;
  DateTime? first;
  for (final s in decoded.whereType<Map>()) {
    final at = heartRateTimestamp(s['t']);
    if (at == null) continue;
    first ??= at;
    final t = at.difference(first).inMilliseconds / 1000;
    if (t < 0) continue;
    final hr = number(s['hr']);
    rows.add((
      t: t,
      hr: hr != null && hr >= 40 && hr <= 230 ? hr : null,
      v: number(s['spd']),
      ele: number(s['ele']),
      w: number(s['w']),
    ));
  }
  return rows..sort((a, b) => a.t.compareTo(b.t));
}

/// What a session's samples give. [sport] null: only the peak. [level] is a
/// treadmill, whose speed counts without a height.
Vo2Session readVo2Session(
  List<SessionSample> rows, {
  Vo2Sport? sport,
  bool level = false,
}) {
  if (rows.length < 20) return (segments: const [], peak: null);
  final peak = _peak([
    for (final r in rows)
      if (r.hr != null) (r.t, r.hr!),
  ]);
  if (sport == null) return (segments: const [], peak: peak);

  final segments = <Vo2Segment>[];
  // After warming up, before the heart rate drifts away from the effort.
  final last = math.min(rows.last.t, 3600.0 + _window);
  var from = 0;
  for (var s0 = 480.0; s0 + _window <= last; s0 += _step) {
    while (from < rows.length && rows[from].t < s0) {
      from++;
    }
    var to = from;
    while (to < rows.length && rows[to].t < s0 + _window) {
      to++;
    }
    final window = rows.sublist(from, to);
    final segment = _segment(window, s0, sport, level);
    if (segment != null) segments.add(segment);
  }
  return (segments: segments, peak: peak);
}

Vo2Segment? _segment(
  List<SessionSample> window,
  double s0,
  Vo2Sport sport,
  bool level,
) {
  if (window.length < 20) return null;
  for (var i = 1; i < window.length; i++) {
    if (window[i].t - window[i - 1].t > 20) return null; // paused
  }
  // The heart follows the effort by about half a minute.
  final beats = [
    for (final r in window)
      if (r.t >= s0 + _lead && r.hr != null) r.hr!,
  ];
  if (beats.length < 10) return null;
  final half = beats.length ~/ 2;
  if ((_mean(beats.skip(half)) - _mean(beats.take(half))).abs() > 4) {
    return null;
  }
  final effort = [
    for (final r in window)
      if (r.t >= s0 + _lead - _lag && r.t < s0 + _window - _lag) r,
  ];
  if (sport == Vo2Sport.cycling) {
    final watts = [for (final r in effort) ?r.w];
    if (watts.length < 10) return null;
    final mean = _mean(watts);
    if (mean < 80 || _spread(watts, mean) > .25) return null;
    return (hr: _mean(beats), load: mean);
  }
  final speeds = [for (final r in effort) ?r.v];
  if (speeds.length < 10) return null;
  final speed = _mean(speeds);
  // Below this it is walking, which costs differently.
  if (speed < 1.9 || speed > 7 || _spread(speeds, speed) > .12) return null;
  var grade = 0.0;
  if (!level) {
    final heights = [
      for (final r in effort)
        if (r.ele != null) r,
    ];
    if (heights.length < 6) return null;
    final k = math.max(2, heights.length ~/ 6);
    final start = heights.take(k), end = heights.skip(heights.length - k);
    final metres =
        speed * (_mean(end.map((r) => r.t)) - _mean(start.map((r) => r.t)));
    if (metres < 50) return null;
    grade =
        (_mean(end.map((r) => r.ele!)) - _mean(start.map((r) => r.ele!))) /
        metres;
    // Steep ground, and downhill, are outside what the equation holds for.
    if (grade > .05 || grade < -.02) return null;
  }
  final perMinute = speed * 60;
  // As flat metres per minute: 0.9 per metre climbed against 0.2 per metre.
  final climb = grade > 0 ? 4.5 * grade : 2.25 * grade;
  return (hr: _mean(beats), load: perMinute * (1 + climb));
}

int? _peak(List<(double, double)> beats) {
  double? best;
  var from = 0;
  for (var to = 0; to < beats.length; to++) {
    while (beats[to].$1 - beats[from].$1 > 15) {
      from++;
    }
    // Held: at least three values over ten seconds and more, no gap.
    if (to - from < 2 || beats[to].$1 - beats[from].$1 < 10) continue;
    final held = [for (var i = from; i <= to; i++) beats[i].$2]..sort();
    final middle = held[(held.length - 1) ~/ 2];
    if (best == null || middle > best) best = middle;
  }
  return best?.round();
}

/// The maximum heart rate the recorded sessions show: the highest one that
/// two sessions on other days come within 4 bpm of. A single high value (a
/// strap that slipped, a cadence taken for a pulse) is not enough. Null
/// without three sessions that agree.
int? maxHeartRateOf(Iterable<({DateTime day, int peak})> sessions) {
  final byDay = <DateTime, int>{};
  for (final s in sessions) {
    if (s.peak < 120 || s.peak > 225) continue;
    final day = DateTime(s.day.year, s.day.month, s.day.day);
    byDay[day] = math.max(byDay[day] ?? 0, s.peak);
  }
  final peaks = byDay.values.toList()..sort((a, b) => b.compareTo(a));
  for (var i = 0; i + 2 < peaks.length; i++) {
    if (peaks[i + 2] >= peaks[i] - 4) return peaks[i];
  }
  return null;
}

/// The maximum for each sport. On the bike the heart reaches a few beats
/// less than on foot, taken as 4 unless hard rides show more: too few hard
/// rides look the same as a low maximum. [ageEstimate] stands in, uncertain, when nothing hard was recorded:
/// easy training alone never shows the maximum.
({int running, int cycling, bool measured})? sportMaxHeartRates({
  required Iterable<({DateTime day, int peak})> running,
  required Iterable<({DateTime day, int peak})> cycling,
  Iterable<({DateTime day, int peak})> other = const [],
  int? ageEstimate,
}) {
  final run = maxHeartRateOf([...running, ...other]);
  final bike = maxHeartRateOf(cycling);
  final seen = [?run, ?bike];
  final best = seen.isEmpty ? null : seen.reduce(math.max);
  if (best == null || ageEstimate != null && best < ageEstimate - 10) {
    if (ageEstimate == null) return null;
    return (running: ageEstimate, cycling: ageEstimate - 4, measured: false);
  }
  if (run == null) return (running: best, cycling: best, measured: true);
  final onFoot = math.max(run, best);
  return (
    running: onFoot,
    cycling: math.max(bike ?? 0, onFoot - 4),
    measured: true,
  );
}

/// VO2max as one session shows it; null when too little of it was steady at
/// an effort that tells anything.
({double value, int segments})? sessionVo2max(
  Iterable<Vo2Segment> segments, {
  required Vo2Sport sport,
  required int maxHr,
  required double restingHr,
  double? weightKg,
}) {
  if (maxHr - restingHr < 60) return null;
  if (sport == Vo2Sport.cycling && (weightKg == null || weightKg < 30)) {
    return null;
  }
  final values = <double>[];
  for (final s in segments) {
    final share = (s.hr - restingHr) / (maxHr - restingHr);
    if (share < .55 || share > .92) continue;
    // Both without the 3.5 of rest.
    final cost = sport == Vo2Sport.running
        ? .2 * s.load
        : 10.8 * s.load / weightKg! + 3.5;
    values.add(cost / share + 3.5);
  }
  if (values.length < 3) return null;
  values.sort();
  final n = values.length;
  final value = n.isOdd
      ? values[n ~/ 2]
      : (values[n ~/ 2 - 1] + values[n ~/ 2]) / 2;
  if (value < 15 || value > 95) return null;
  return (value: value, segments: n);
}

/// The value after a session. [low]..[high] is the likely range (about two
/// times in three), with what no number of sessions takes away: how
/// economically one runs, and the maximum heart rate being a few beats off.
class Vo2maxPoint {
  const Vo2maxPoint({
    required this.date,
    required this.value,
    required this.spread,
    required this.sessions,
  });
  final DateTime date;
  final double value, spread;

  /// How many sessions of the last [vo2maxWindow] it rests on.
  final int sessions;
  double get low => value - spread;
  double get high => value + spread;

  /// Enough to stand for the athlete.
  bool get established => sessions >= vo2maxMinSessions;
}

const vo2maxWindow = Duration(days: 120);
const vo2maxMinSessions = 5;

/// A value not renewed for this long no longer counts.
const vo2maxValidFor = Duration(days: 60);

/// The slowly moving value through [sessions] (any order): a Kalman filter
/// with a random walk of fitness, and a session far off pulls only as much
/// as one 1.5 deviations off.
List<Vo2maxPoint> vo2maxTrack(
  Iterable<({DateTime at, double value, int segments})> sessions, {
  bool maxHrMeasured = true,
}) {
  final sorted = [...sessions]..sort((a, b) => a.at.compareTo(b.at));
  if (sorted.isEmpty) return const [];
  const drift = .03; // (ml/kg/min)² a day
  final opening = [for (final s in sorted.take(5)) s.value]..sort();
  var x = opening[opening.length ~/ 2];
  var p = 9.0;
  final out = <Vo2maxPoint>[];
  for (var i = 0; i < sorted.length; i++) {
    final s = sorted[i];
    if (i > 0) {
      p += drift * s.at.difference(sorted[i - 1].at).inHours.abs() / 24;
    }
    final noise = 12.0 + 25.0 / math.max(1, s.segments);
    final off = s.value - x;
    final limit = 1.5 * math.sqrt(p + noise);
    final weight = off.abs() <= limit ? 1.0 : limit / off.abs();
    final gain = p / (p + noise / weight);
    x += gain * off;
    p *= 1 - gain;
    final since = s.at.subtract(vo2maxWindow);
    var n = 0;
    for (var k = i; k >= 0 && !sorted[k].at.isBefore(since); k--) {
      n++;
    }
    final lasting = x * (maxHrMeasured ? .05 : .08);
    out.add(
      Vo2maxPoint(
        date: s.at,
        value: x,
        spread: math.sqrt(p + lasting * lasting),
        sessions: n,
      ),
    );
  }
  return out;
}

double _mean(Iterable<double> v) {
  var sum = 0.0, n = 0;
  for (final x in v) {
    sum += x;
    n++;
  }
  return n == 0 ? double.nan : sum / n;
}

/// Standard deviation as a share of the mean.
double _spread(List<double> v, double mean) => mean <= 0
    ? double.infinity
    : math.sqrt(_mean(v.map((x) => (x - mean) * (x - mean)))) / mean;
