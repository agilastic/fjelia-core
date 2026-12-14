/// The pulse shape of a slowly sampled optical recording (an Ownoop strap's
/// 25 Hz), worked out finer than its sampling: the whole recording is
/// resampled band-limited (windowed sinc) to [pulseTemplateRateHz], the beats
/// are aligned on their systolic rise by iterated cross-correlation (Woody),
/// and their first singular component is the typical beat. Its times are
/// measured from the foot to where the rise stops.
///
/// On 489–676 real 100 Hz recordings filtered down to 25 Hz, the typical
/// error of the features against the same method at 100 Hz was 8 % (rise),
/// 3 % (peak time), 4 % (width at half) and 3 % (width at three quarters) of
/// their spread between recordings; [pulseShapeOf] at 25 Hz: 20, 8, 12 and
/// 14 %. Pure computation.
library;

import 'dart:math' as math;

import 'pulse_shape.dart';

/// The rate the recording is resampled to before its beats are cut.
const pulseTemplateRateHz = 500;

/// At least this many beats, after leaving out those unlike the template.
const _minBeats = 6;

/// The pulse shape of [samples] taken at [rateHz] (raw optical values: more
/// blood, less light); null without six beats alike, or when the rise or the
/// widths cannot be measured.
PulseShape? pulseTemplateOf(List<int> samples, int rateHz) =>
    pulseTemplateWithPrvOf(samples, rateHz)?.shape;

/// Fewer successive beat differences than this give no RMSSD.
const pulseTemplateMinPairs = 10;

/// [pulseTemplateOf] with the pulse's variability: the RMSSD (ms) of the
/// intervals between successive beats alike the template, each beat placed
/// by its alignment (finer than the sampling); intervals more than a fifth
/// off their median are left out. Null RMSSD with fewer than
/// [pulseTemplateMinPairs] differences.
({PulseShape shape, double? rmssd})? pulseTemplateWithPrvOf(
  List<int> samples,
  int rateHz,
) {
  if (samples.length < rateHz * 6) return null;
  final factor = (pulseTemplateRateHz / rateHz).round();
  final fs = rateHz * factor;
  // Blood up, resampled.
  final x = resampleLanczos([for (final s in samples) -s.toDouble()], factor);
  final beats = pulseBeatsOf([for (final v in x) (-v).round()], fs);
  if (beats == null || beats.lag <= fs * 60 ~/ 180) return null;
  final slow = _movingAverage(x, (fs * 1.5).round());
  final z = [for (var i = 0; i < x.length; i++) x[i] - slow[i]];
  final aligned = _woody(z, beats.feet, beats.lag);
  if (aligned == null) return null;
  final shape = _measure(
    aligned.template,
    fs.toDouble(),
    heartRate: 60 * fs / beats.lag,
    beats: aligned.beats,
    clarity: beats.clarity,
  );
  if (shape == null) return null;
  // Successive beats both alike: their aligned starts one interval apart.
  final intervals = <double?>[
    for (var i = 0; i + 1 < aligned.starts.length; i++)
      aligned.alike[i] && aligned.alike[i + 1]
          ? (aligned.starts[i + 1] - aligned.starts[i]) * 1000 / fs
          : null,
  ];
  final known = [for (final v in intervals) ?v]..sort();
  double? rmssd;
  if (known.length > pulseTemplateMinPairs) {
    final median = known[known.length ~/ 2];
    bool usable(double? v) => v != null && (v - median).abs() <= median * .2;
    var sum = 0.0, pairs = 0;
    for (var i = 0; i + 1 < intervals.length; i++) {
      final a = intervals[i], b = intervals[i + 1];
      if (!usable(a) || !usable(b)) continue;
      sum += (b! - a!) * (b - a);
      pairs++;
    }
    if (pairs >= pulseTemplateMinPairs) rmssd = math.sqrt(sum / pairs);
  }
  return (shape: shape, rmssd: rmssd);
}

/// [x] resampled by [factor] with a Lanczos window of [lobes] (band-limited
/// interpolation, like a polyphase resampler).
List<double> resampleLanczos(List<double> x, int factor, {int lobes = 4}) {
  double sinc(double v) => v == 0 ? 1 : math.sin(math.pi * v) / (math.pi * v);
  final out = List<double>.filled(x.length * factor, 0);
  for (var i = 0; i < out.length; i++) {
    final t = i / factor, n0 = t.floor();
    var sum = 0.0, weight = 0.0;
    for (var n = n0 - lobes + 1; n <= n0 + lobes; n++) {
      if (n < 0 || n >= x.length) continue;
      final w = sinc(t - n) * sinc((t - n) / lobes);
      sum += x[n] * w;
      weight += w;
    }
    out[i] = sum / weight;
  }
  return out;
}

/// Each beat cut from 15 % of a period before its foot over one period,
/// scaled to 0–1, aligned on the template's rise (shifts up to a tenth of a
/// period), three times; beats unlike the template (correlation ≤ 0.9) are
/// left out of it. The template is the beats' first singular component.
({List<double> template, int beats, List<int> starts, List<bool> alike})?
_woody(List<double> z, List<int> feet, int lag) {
  final pre = (lag * .15).round(), length = lag;
  final starts = [for (final f in feet) f - pre];
  List<List<double>> cut() => [
    for (final a in starts)
      if (a >= 0 && a + length < z.length) _scaled(z.sublist(a, a + length)),
  ];
  var cuts = cut();
  if (cuts.length < _minBeats) return null;
  var template = _firstComponent(cuts);
  final rise = pre + (lag * .3).round(), reach = (lag * .1).round();
  var kept = cuts.length;
  for (var round = 0; round < 3; round++) {
    final head = template.sublist(0, rise);
    for (var i = 0; i < starts.length; i++) {
      var shift = 0, best = -2.0;
      for (var s = -reach; s <= reach; s++) {
        final a = starts[i] + s;
        if (a < 0 || a + length >= z.length) continue;
        final c = _correlation(z.sublist(a, a + rise), head);
        if (c > best) {
          best = c;
          shift = s;
        }
      }
      starts[i] += shift;
    }
    cuts = cut();
    final alike = [
      for (final c in cuts)
        if (_correlation(c, template) > .9) c,
    ];
    if (alike.length < _minBeats) return null;
    kept = alike.length;
    template = _firstComponent(alike);
  }
  // Which beats are like the final template, in the order of their starts
  // (a start that cannot be cut counts as not alike).
  final flags = [
    for (final a in starts)
      a >= 0 &&
          a + length < z.length &&
          _correlation(_scaled(z.sublist(a, a + length)), template) > .9,
  ];
  return (template: template, beats: kept, starts: starts, alike: flags);
}

/// The template's times: foot (the lowest point in its first 35 %), the
/// steepest rise within half a period after it, the peak where the rise
/// stops (on a 20 ms smoothing), and the widths at half and three quarters
/// of the peak; null when the pulse does not fall back below a level within
/// its period.
PulseShape? _measure(
  List<double> raw,
  double fs, {
  required double heartRate,
  required int beats,
  required double clarity,
}) {
  final t = _movingAverage(raw, math.max(1, (fs * .02).round()));
  final n = t.length;
  var foot = 0;
  for (var i = 1; i < (n * .35).floor(); i++) {
    if (t[i] < t[foot]) foot = i;
  }
  var steep = foot + 1;
  for (var i = foot + 1; i < math.min(n - 1, foot + n ~/ 2); i++) {
    if (t[i + 1] - t[i - 1] > t[steep + 1] - t[steep - 1]) steep = i;
  }
  var peak = steep;
  while (peak < n - 1 && t[peak + 1] >= t[peak]) {
    peak++;
  }
  final height = t[peak] - t[foot];
  if (height <= 0) return null;
  final y = [for (final v in t) (v - t[foot]) / height];
  double? width(double level) {
    var a = foot;
    while (a < peak && y[a] < level) {
      a++;
    }
    var b = peak;
    while (b < n - 1 && y[b] >= level) {
      b++;
    }
    if (b >= n - 1 || a == 0) return null;
    final up = (a - 1) + (level - y[a - 1]) / (y[a] - y[a - 1]);
    final down = (b - 1) + (y[b - 1] - level) / (y[b - 1] - y[b]);
    return (down - up) / fs;
  }

  final w50 = width(.5), w75 = width(.75);
  if (w50 == null || w75 == null) return null;
  return PulseShape(
    heartRate: heartRate,
    upSlope: (y[steep + 1] - y[steep - 1]) / 2 * fs,
    peakTime: (peak - foot) / fs,
    width50: w50,
    width75: w75,
    beats: beats,
    clarity: clarity,
  );
}

List<double> _scaled(List<double> s) {
  final lo = s.reduce(math.min), hi = s.reduce(math.max);
  return [for (final v in s) (v - lo) / (hi - lo + 1e-12)];
}

/// The first singular component of [rows] (power iteration), the sign of the
/// rows.
List<double> _firstComponent(List<List<double>> rows) {
  final n = rows.first.length;
  var v = List<double>.filled(n, 1 / math.sqrt(n));
  for (var round = 0; round < 30; round++) {
    final w = List<double>.filled(n, 0);
    for (final r in rows) {
      var d = 0.0;
      for (var k = 0; k < n; k++) {
        d += r[k] * v[k];
      }
      for (var k = 0; k < n; k++) {
        w[k] += d * r[k];
      }
    }
    final norm = math.sqrt(w.fold(0.0, (s, x) => s + x * x));
    if (norm == 0) break;
    v = [for (final x in w) x / norm];
  }
  return v;
}

List<double> _movingAverage(List<double> x, int n) {
  final out = List<double>.filled(x.length, 0), left = n ~/ 2;
  double at(int i) => x[i.clamp(0, x.length - 1)];
  var sum = 0.0;
  for (var j = -left; j < n - left; j++) {
    sum += at(j);
  }
  for (var i = 0; i < x.length; i++) {
    out[i] = sum / n;
    sum += at(i + n - left) - at(i - left);
  }
  return out;
}

double _correlation(List<double> a, List<double> b) {
  final n = a.length;
  var ma = 0.0, mb = 0.0;
  for (var i = 0; i < n; i++) {
    ma += a[i];
    mb += b[i];
  }
  ma /= n;
  mb /= n;
  var ab = 0.0, aa = 0.0, bb = 0.0;
  for (var i = 0; i < n; i++) {
    ab += (a[i] - ma) * (b[i] - mb);
    aa += (a[i] - ma) * (a[i] - ma);
    bb += (b[i] - mb) * (b[i] - mb);
  }
  return aa == 0 || bb == 0 ? 0 : ab / math.sqrt(aa * bb);
}
