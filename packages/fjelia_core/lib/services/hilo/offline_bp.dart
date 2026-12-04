import 'dart:math' as math;

import 'pulse_shape.dart';

/// Blood pressure from the wrist's pulse shape, on the phone, for research.
///
/// How the pulse shape moves blood pressure (the weights) is learned from
/// the bracelet's own readings of the same recordings, the teacher. Where
/// the level lies is set by cuff readings alone. So an estimate is the cuff's
/// level plus how this recording's shape differs from the usual:
///
///     BP = anchor + Σ w_j·c_j + Σ w_k·(f_k − μ_k)/σ_k
///
/// with the weights from ridge regression on the teacher pairs and the
/// anchor the mean of (cuff − shape part) over the cuff readings. The
/// context terms c_j are the [OfflineBpVersion]'s: night, and in version 2
/// also the time of day.
const offlineBpModelVersion = 'offline-bp-1';

/// The model's versions; each is fitted and shown on its own.
enum OfflineBpVersion {
  /// The bracelet's night mode only.
  v1('offline-bp-1'),

  /// Night and the time of day, as a daily curve (sine and cosine of the
  /// hour): blood pressure follows a daily rhythm beyond sleep.
  v2('offline-bp-2');

  const OfflineBpVersion(this.id);
  final String id;

  /// The names of the context terms, for [OfflineBpModel.weights].
  List<String> get terms =>
      this == v1 ? const ['night'] : const ['night', 'day_sin', 'day_cos'];

  /// [r]'s context terms.
  List<double> of(BpRecording r) {
    final night = r.night ? 1.0 : 0.0;
    if (this == v1) return [night];
    final angle = 2 * math.pi * r.hourOfDay / 24;
    return [night, math.sin(angle), math.cos(angle)];
  }
}

/// One 30 s recording: when it started, whether the bracelet measured in
/// its night mode, and its pulse shape (null without clean beats).
class BpRecording {
  const BpRecording({
    required this.id,
    required this.start,
    required this.night,
    required this.shape,
  });
  final String id;
  final DateTime start;
  final bool night;
  final PulseShape? shape;

  /// The local time of day of the start, in hours (0 to 24).
  double get hourOfDay {
    final t = start.toLocal();
    return t.hour + (t.minute * 60 + t.second) / 3600;
  }
}

/// A blood pressure reading.
class BpValue {
  const BpValue(this.systolic, this.diastolic);
  final double systolic, diastolic;
  double of(bool systolic) => systolic ? this.systolic : diastolic;
}

/// A recording's estimate.
class OfflineBpEstimate {
  const OfflineBpEstimate(this.recording, this.value);
  final BpRecording recording;
  final BpValue value;
}

/// The pulse features each pressure is read from; night is added to both.
const offlineBpFeatures = {
  true: ['up_slope', 'p1_t', 'w50_s', 'hr'],
  false: ['w75_s', 'up_slope', 'hr'],
};

/// How strongly the weights are pulled towards zero, in units of the
/// (standardised) features' sum of squares.
const offlineBpRidge = 2.0;

/// Fewer teacher pairs than this make no model.
const offlineBpMinTeacher = 8;

/// The fitted weights of one pressure.
class _Fit {
  _Fit(this.version, this.keys, this.weights, this.mean, this.sd);
  final OfflineBpVersion version;
  final List<String> keys;

  /// Intercept, the context terms, then one per key.
  final List<double> weights;
  final Map<String, double> mean, sd;

  /// The model without its intercept: how this recording differs.
  double shape(BpRecording r) {
    final terms = version.of(r);
    var v = 0.0;
    for (var j = 0; j < terms.length; j++) {
      v += weights[j + 1] * terms[j];
    }
    final s = r.shape!;
    for (var k = 0; k < keys.length; k++) {
      v +=
          weights[k + 1 + terms.length] *
          (s[keys[k]] - mean[keys[k]]!) /
          sd[keys[k]]!;
    }
    return v;
  }
}

/// A person's model: weights from the teacher, level from the cuff.
class OfflineBpModel {
  OfflineBpModel._(
    this.version,
    this._fits,
    this._anchor,
    this.teacherPairs,
    this.cuffPairs,
  );
  final OfflineBpVersion version;
  final Map<bool, _Fit> _fits;
  final Map<bool, double> _anchor;
  final int teacherPairs, cuffPairs;

  /// The model of [teacher] (recordings with the bracelet's own reading)
  /// and [cuff] (recordings with a cuff reading at the same time); null
  /// with fewer than [offlineBpMinTeacher] teacher pairs or no cuff pair.
  /// Only recordings with a pulse shape count.
  static OfflineBpModel? fit({
    required List<(BpRecording, BpValue)> teacher,
    required List<(BpRecording, BpValue)> cuff,
    OfflineBpVersion version = OfflineBpVersion.v1,
  }) {
    final t = [
      for (final p in teacher)
        if (p.$1.shape != null) p,
    ];
    final c = [
      for (final p in cuff)
        if (p.$1.shape != null) p,
    ];
    if (t.length < offlineBpMinTeacher || c.isEmpty) return null;
    final fits = <bool, _Fit>{};
    final anchor = <bool, double>{};
    for (final systolic in [true, false]) {
      final fit = _ridge(version, t, systolic, offlineBpFeatures[systolic]!);
      fits[systolic] = fit;
      anchor[systolic] =
          c
              .map((p) => p.$2.of(systolic) - fit.shape(p.$1))
              .reduce((a, b) => a + b) /
          c.length;
    }
    return OfflineBpModel._(version, fits, anchor, t.length, c.length);
  }

  /// The estimate of [r]; null without a pulse shape.
  BpValue? estimate(BpRecording r) {
    if (r.shape == null) return null;
    double of(bool sys) => _anchor[sys]! + _fits[sys]!.shape(r);
    return BpValue(of(true), of(false));
  }

  /// mmHg per standard deviation of each feature, and per context term.
  Map<String, double> weights(bool systolic) {
    final f = _fits[systolic]!;
    final terms = version.terms;
    return {
      for (var j = 0; j < terms.length; j++) terms[j]: f.weights[j + 1],
      for (var k = 0; k < f.keys.length; k++)
        f.keys[k]: f.weights[k + 1 + terms.length],
    };
  }

  double anchor(bool systolic) => _anchor[systolic]!;
}

/// Ridge regression of one pressure on the [version]'s context terms and
/// the standardised [keys]; the intercept is not pulled towards zero.
_Fit _ridge(
  OfflineBpVersion version,
  List<(BpRecording, BpValue)> pairs,
  bool systolic,
  List<String> keys,
) {
  final mean = <String, double>{}, sd = <String, double>{};
  for (final k in keys) {
    final v = [for (final p in pairs) p.$1.shape![k]];
    final m = v.reduce((a, b) => a + b) / v.length;
    mean[k] = m;
    sd[k] =
        math.sqrt(
          v.map((x) => (x - m) * (x - m)).reduce((a, b) => a + b) / v.length,
        ) +
        1e-9;
  }
  final rows = [
    for (final p in pairs)
      [
        1.0,
        ...version.of(p.$1),
        for (final k in keys) (p.$1.shape![k] - mean[k]!) / sd[k]!,
      ],
  ];
  final y = [for (final p in pairs) p.$2.of(systolic)];
  final m = keys.length + 1 + version.terms.length;
  final a = List.generate(m, (_) => List<double>.filled(m + 1, 0));
  for (var i = 0; i < rows.length; i++) {
    for (var j = 0; j < m; j++) {
      for (var k = 0; k < m; k++) {
        a[j][k] += rows[i][j] * rows[i][k];
      }
      a[j][m] += rows[i][j] * y[i];
    }
  }
  for (var j = 1; j < m; j++) {
    a[j][j] += offlineBpRidge;
  }
  return _Fit(version, keys, _solve(a), mean, sd);
}

/// Solves the augmented system [a] by Gaussian elimination with pivoting.
List<double> _solve(List<List<double>> a) {
  final n = a.length;
  for (var c = 0; c < n; c++) {
    var p = c;
    for (var r = c + 1; r < n; r++) {
      if (a[r][c].abs() > a[p][c].abs()) p = r;
    }
    final t = a[c];
    a[c] = a[p];
    a[p] = t;
    for (var r = c + 1; r < n; r++) {
      final f = a[r][c] / a[c][c];
      for (var k = c; k <= n; k++) {
        a[r][k] -= f * a[c][k];
      }
    }
  }
  final x = List<double>.filled(n, 0);
  for (var r = n - 1; r >= 0; r--) {
    var s = a[r][n];
    for (var k = r + 1; k < n; k++) {
      s -= a[r][k] * x[k];
    }
    x[r] = s / a[r][r];
  }
  return x;
}

/// A reading of the bracelet's own, or of the cuff, at [at].
class BpReading {
  const BpReading(this.at, this.value);
  final DateTime at;
  final BpValue value;
}

/// The bracelet's reading of a recording is the one within [within] of its
/// middle (15 s after its start).
const offlineBpPairWindow = Duration(seconds: 60);

/// Pairs [readings] of the bracelet with [recordings]: each with the
/// recording whose middle is nearest, within [offlineBpPairWindow]. A
/// reading within that window of a [calibrations] start is left out: during
/// a calibration the bracelet echoes the cuff.
List<(BpRecording, BpValue)> offlineBpTeacherPairs(
  List<BpRecording> recordings,
  List<BpReading> readings, {
  List<DateTime> calibrations = const [],
}) {
  if (recordings.isEmpty) return const [];
  const middle = Duration(seconds: 15);
  final pairs = <(BpRecording, BpValue)>[];
  for (final r in readings) {
    BpRecording? nearest;
    Duration? gap;
    for (final rec in recordings) {
      final d = rec.start.add(middle).difference(r.at).abs();
      if (gap == null || d < gap) {
        gap = d;
        nearest = rec;
      }
    }
    if (gap! > offlineBpPairWindow) continue;
    final echo = calibrations.any(
      (c) => nearest!.start.difference(c).abs() < offlineBpPairWindow,
    );
    if (!echo) pairs.add((nearest!, r.value));
  }
  return pairs;
}
