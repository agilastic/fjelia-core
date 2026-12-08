import 'dart:math' as math;

/// The shape of the pulse wave in a 30 s optical (PPG) recording from the
/// wrist: one typical beat, the median of the clean ones, measured in time.
/// For research; [pulseShapeOf] finds it.
class PulseShape {
  const PulseShape({
    required this.heartRate,
    required this.upSlope,
    required this.peakTime,
    required this.width50,
    required this.width75,
    required this.beats,
    required this.clarity,
  });

  /// Beats per minute, from the median beat length.
  final double heartRate;

  /// The steepest rise of the beat, in beat heights per second.
  final double upSlope;

  /// Seconds from the beat's foot to its first peak.
  final double peakTime;

  /// Seconds the beat stays above half and above three quarters of its
  /// height.
  final double width50, width75;

  /// How many clean beats the shape is the median of.
  final int beats;

  /// How well the signal repeats one beat later (0 to 1).
  final double clarity;

  /// The values a model reads by name.
  double operator [](String feature) => switch (feature) {
    'hr' => heartRate,
    'up_slope' => upSlope,
    'p1_t' => peakTime,
    'w50_s' => width50,
    'w75_s' => width75,
    _ => throw ArgumentError.value(feature, 'feature'),
  };
}

/// Points a beat is resampled to.
const _points = 100;

/// At least this many clean beats make a shape.
const _minBeats = 6;

/// A beat is clean when it correlates this well with the median beat.
const _minCorrelation = .95;

/// The beats of a 30 s optical recording: [feet] are the sample indices
/// where beats start, one period ([lag] samples) apart; [smooth] is the
/// signal turned over (blood lowers the light) and lightly smoothed, in
/// which beats are measured.
class PulseBeats {
  const PulseBeats(this.feet, this.lag, this.clarity, this.smooth);
  final List<int> feet;
  final int lag;

  /// How well the signal repeats one period later (0 to 1).
  final double clarity;
  final List<double> smooth;
}

/// The beats of [samples] taken at [rateHz]: the period from the
/// autocorrelation of the detrended signal between 35 and 180 per minute,
/// then the feet as its minima one period apart. Null for a recording under
/// six seconds or without any variation.
PulseBeats? pulseBeatsOf(List<int> samples, int rateHz) {
  final per100 = rateHz / 100;
  int at100(int n) => math.max(1, (n * per100).round());
  final y = [for (final s in samples) -s.toDouble()];
  if (y.length < rateHz * 6) return null;

  final slow = _movingAverage(y, at100(150));
  final z = _movingAverage([
    for (var i = 0; i < y.length; i++) y[i] - slow[i],
  ], at100(5));
  final mean = z.reduce((a, b) => a + b) / z.length;
  final zz = [for (final v in z) v - mean];
  double lagged(int k) {
    var s = 0.0;
    for (var i = 0; i + k < zz.length; i++) {
      s += zz[i] * zz[i + k];
    }
    return s;
  }

  final energy = lagged(0);
  if (energy <= 0) return null;
  final lo = rateHz * 60 ~/ 180, hi = rateHz * 60 ~/ 35;
  var lag = lo;
  var best = double.negativeInfinity;
  for (var k = lo; k < hi && k < zz.length; k++) {
    final c = lagged(k) / energy;
    if (c > best) {
      best = c;
      lag = k;
    }
  }
  final feet = [_argMin(z, 0, math.min(lag, z.length))];
  while (true) {
    final i = feet.last;
    final a = i + (lag * .7).floor();
    final b = math.min(z.length, i + (lag * 1.3).floor());
    if (a >= b || b - a < 5) break;
    feet.add(_argMin(z, a, b));
  }
  return PulseBeats(feet, lag, best, _movingAverage(y, at100(3)));
}

/// The pulse shape of [samples] taken at [rateHz]; null without six clean
/// beats, or when the period found is the shortest searched (180 a minute:
/// no pulse stood out, the signal is drift and motion). Beats are cut foot
/// to foot ([pulseBeatsOf]), and each beat's baseline is the straight line
/// between its feet; a beat that lies wholly below it (a wrist movement) is
/// left out, as is one unlike the median beat.
PulseShape? pulseShapeOf(List<int> samples, int rateHz) {
  final beats = pulseBeatsOf(samples, rateHz);
  if (beats == null || beats.lag <= rateHz * 60 ~/ 180) return null;
  final feet = beats.feet, best = beats.clarity;

  // Beats: each with its baseline taken off, resampled, scaled to height 1.
  final smooth = beats.smooth;
  final shapes = <List<double>>[];
  final lengths = <int>[];
  for (var f = 0; f + 1 < feet.length; f++) {
    final a = feet[f], b = feet[f + 1];
    final n = b - a + 1;
    final seg = [
      for (var i = 0; i < n; i++)
        smooth[a + i] - (smooth[a] + (smooth[b] - smooth[a]) * i / (n - 1)),
    ];
    final range = seg.reduce(math.max) - seg.reduce(math.min);
    if (range <= 0) continue;
    final beat = [
      for (var k = 0; k < _points; k++)
        _interpolate(seg, k * (n - 1) / (_points - 1)),
    ];
    final top = beat.reduce(math.max);
    // A beat that never rises above the line between its feet: moved, left
    // out. (Rounding leaves a few millionths of the beat's range above it.)
    if (top <= range * 1e-6) continue;
    shapes.add([for (final v in beat) v / top]);
    lengths.add(b - a);
  }
  if (shapes.length < _minBeats) return null;
  final median = _medianShape(shapes);
  final clean = [
    for (var i = 0; i < shapes.length; i++)
      if (_correlation(shapes[i], median) > _minCorrelation) i,
  ];
  if (clean.length < _minBeats) return null;
  final beat = _medianShape([for (final i in clean) shapes[i]]);
  final period =
      _median([for (final i in clean) lengths[i].toDouble()]) / rateHz;

  // Measured on the typical beat; n points span one period.
  const n = _points;
  final slope = [
    for (var i = 0; i < n; i++)
      i == 0
          ? beat[1] - beat[0]
          : i == n - 1
          ? beat[n - 1] - beat[n - 2]
          : (beat[i + 1] - beat[i - 1]) / 2,
  ];
  final peaks = [
    for (var i = 1; i < n - 1; i++)
      if (beat[i] >= beat[i - 1] && beat[i] > beat[i + 1] && beat[i] > .6) i,
  ];
  final first = peaks.isNotEmpty ? peaks.first : _argMax(beat);
  double width(double level) {
    final above = [
      for (var i = 0; i < n; i++)
        if (beat[i] >= level) i,
    ];
    return (above.last - above.first) / n * period;
  }

  return PulseShape(
    heartRate: 60 / period,
    upSlope: slope.reduce(math.max) * n / period,
    peakTime: first / n * period,
    width50: width(.5),
    width75: width(.75),
    beats: clean.length,
    clarity: best,
  );
}

/// The mean of [n] values around each value; the ends repeat the edge.
List<double> _movingAverage(List<double> x, int n) {
  final left = n ~/ 2;
  double at(int i) => x[i.clamp(0, x.length - 1)];
  final out = List<double>.filled(x.length, 0);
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

int _argMin(List<double> x, int from, int to) {
  var best = from;
  for (var i = from + 1; i < to; i++) {
    if (x[i] < x[best]) best = i;
  }
  return best;
}

int _argMax(List<double> x) {
  var best = 0;
  for (var i = 1; i < x.length; i++) {
    if (x[i] > x[best]) best = i;
  }
  return best;
}

double _interpolate(List<double> x, double at) {
  final i = at.floor();
  if (i >= x.length - 1) return x.last;
  return x[i] + (x[i + 1] - x[i]) * (at - i);
}

double _median(List<double> values) {
  final s = [...values]..sort();
  final m = s.length ~/ 2;
  return s.length.isOdd ? s[m] : (s[m - 1] + s[m]) / 2;
}

List<double> _medianShape(List<List<double>> shapes) => [
  for (var k = 0; k < shapes.first.length; k++)
    _median([for (final s in shapes) s[k]]),
];

double _correlation(List<double> a, List<double> b) {
  final n = a.length;
  final ma = a.reduce((x, y) => x + y) / n, mb = b.reduce((x, y) => x + y) / n;
  var ab = 0.0, aa = 0.0, bb = 0.0;
  for (var i = 0; i < n; i++) {
    ab += (a[i] - ma) * (b[i] - mb);
    aa += (a[i] - ma) * (a[i] - ma);
    bb += (b[i] - mb) * (b[i] - mb);
  }
  return aa == 0 || bb == 0 ? 0 : ab / math.sqrt(aa * bb);
}
