import 'dart:math' as math;

import 'harmonic_phase.dart';
import 'pulse_shape.dart';

/// Blood pressure from the wrist's pulse, on the phone, for research.
///
/// How the pulse moves blood pressure (the weights) is learned from the
/// bracelet's own readings of the same recordings, the teacher. Where the
/// level lies is set by cuff readings alone. So an estimate is the cuff's
/// level plus how this recording differs from the usual:
///
///     BP = anchor + Σ w_j·(x_j − μ_j)/σ_j
///
/// with the weights from ridge regression on the teacher pairs and the
/// anchor the mean of (cuff − the rest) over the cuff readings, a round of
/// readings within minutes of each other counted once. The columns x_j are
/// the [OfflineBpVersion]'s.
///
/// Every column is a time, a rate or the time of day: no amplitude of the
/// pulse wave and no ratio of amplitudes is ever one
/// ([offlineBpTimingColumns]).
const offlineBpModelVersion = 'offline-bp-3';

/// The columns a model may use: times, rates and the time of day. A column
/// outside these is refused, so no amplitude-derived value reaches a model.
const offlineBpTimingColumns = {
  'night',
  'day_sin',
  'day_cos',
  'hr',
  'p1_t',
  'w50_s',
  'w75_s',
  'ln_prv',
  'h2_cos',
  'h2_sin',
  'h3_cos',
  'h3_sin',
};

/// The model's versions; each is fitted and shown on its own.
enum OfflineBpVersion {
  /// The bracelet's night mode and the pulse shape's times.
  v1('offline-bp-1'),

  /// Version 1 and the time of day, as a daily curve (sine and cosine of
  /// the hour): blood pressure follows a daily rhythm beyond sleep.
  v2('offline-bp-2'),

  /// The time of day, the heart rate, the pulse rate variability within the
  /// recording ([BpRecording.prv]) and the harmonics' phases
  /// ([HarmonicPhases]); none of the pulse shape's points.
  v3('offline-bp-3');

  const OfflineBpVersion(this.id);
  final String id;

  /// The names of the columns of systolic or diastolic pressure.
  List<String> columns(bool systolic) => switch (this) {
    v1 => ['night', ...offlineBpFeatures[systolic]!],
    v2 => ['night', 'day_sin', 'day_cos', ...offlineBpFeatures[systolic]!],
    v3 => const [
      'night',
      'day_sin',
      'day_cos',
      'hr',
      'ln_prv',
      'h2_cos',
      'h2_sin',
      'h3_cos',
      'h3_sin',
    ],
  };
}

/// One 30 s recording: when it started, whether the bracelet measured in
/// its night mode, its pulse shape (null without clean beats), and, for
/// version 3, its pulse rate variability and harmonic phases.
class BpRecording {
  const BpRecording({
    required this.id,
    required this.start,
    required this.night,
    required this.shape,
    this.prv,
    this.harmonics,
  });
  final String id;
  final DateTime start;
  final bool night;
  final PulseShape? shape;

  /// The RMSSD of the recording's pulse intervals in ms; null when too few
  /// were valid.
  final double? prv;
  final HarmonicPhases? harmonics;

  /// The local time of day of the start, in hours (0 to 24).
  double get hourOfDay {
    final t = start.toLocal();
    return t.hour + (t.minute * 60 + t.second) / 3600;
  }
}

/// A blood pressure reading, with the cuff's pulse where it gave one.
class BpValue {
  const BpValue(this.systolic, this.diastolic, {this.heartRate});
  final double systolic, diastolic;

  /// Beats per minute the cuff counted; null when unknown.
  final double? heartRate;
  double of(bool systolic) => systolic ? this.systolic : diastolic;
}

/// A recording's estimate.
class OfflineBpEstimate {
  const OfflineBpEstimate(this.recording, this.value);
  final BpRecording recording;
  final BpValue value;
}

/// The pulse shape's times each pressure is read from in versions 1 and 2.
const offlineBpFeatures = {
  true: ['p1_t', 'w50_s', 'hr'],
  false: ['w75_s', 'hr'],
};

/// How strongly the weights are pulled towards zero, in units of the
/// (standardised) columns' sum of squares.
const offlineBpRidge = 2.0;

/// Fewer teacher pairs than this make no model.
const offlineBpMinTeacher = 8;

/// How much a teacher pair counts in version 3's systolic fit: the clearer
/// its pulse ([PulseShape.clarity], squared) and the more beats it has (up
/// to 25), the more. Checked against the cuff each from before it alone
/// (16 Dec 2026, 66 research readings on 12 days): 5.7 → 5.4 mmHg
/// systolic, the diastolic as close as before (weighted there it was
/// further off, so it is not). Smoothing over 10–20 minutes, recent pairs
/// counting more, a robust fit and the times of the pulse wave's first
/// and second derivative did not come closer.
double offlineBpPairWeight(BpRecording r) {
  final s = r.shape;
  if (s == null) return 0;
  return s.clarity * s.clarity * math.min(s.beats, 25) / 25;
}

/// Where a model's level (its anchor) comes from.
enum OfflineBpLevel {
  /// The mean of every cuff round: steady, but behind a pressure that has
  /// moved since the first rounds.
  allRounds,

  /// The latest cuff round alone, as a calibration is: follows where the
  /// pressure is now (the strap's estimate, since 16 Dec 2026: a morning
  /// 9 mmHg above the earlier rounds left the all-round level behind).
  latestRound,
}

/// A cuff reading and a recording are one pair only when their pulses
/// differ by at most this many beats per minute; otherwise one of them
/// misread, and the pair neither sets the level nor checks it.
const offlineBpPulseMismatch = 10.0;

/// Whether [pair]'s recording and cuff counted about the same pulse; true
/// when the cuff gave none.
bool offlineBpPulseAgrees((BpRecording, BpValue) pair) {
  final shape = pair.$1.shape, hr = pair.$2.heartRate;
  if (shape == null || hr == null) return true;
  return (shape.heartRate - hr).abs() <= offlineBpPulseMismatch;
}

/// Cuff readings this close to the first of a round are one round.
const offlineBpRound = Duration(minutes: 10);

/// The logarithm of a pulse rate variability, at least 5 ms's.
double _lnPrv(double prv) => math.log(math.max(5, prv));

/// [r]'s value of [column]; a recording without a pulse rate variability
/// or without harmonic phases takes [fills]' value of the column (the
/// teacher's median or mean), so that it lands at the usual, not at an
/// arbitrary point.
double _value(BpRecording r, String column, Map<String, double> fills) {
  if (!offlineBpTimingColumns.contains(column)) {
    throw ArgumentError.value(column, 'column', 'not a timing column');
  }
  final angle = 2 * math.pi * r.hourOfDay / 24;
  final h = r.harmonics;
  return switch (column) {
    'night' => r.night ? 1 : 0,
    'day_sin' => math.sin(angle),
    'day_cos' => math.cos(angle),
    'ln_prv' => r.prv == null ? fills['ln_prv']! : _lnPrv(r.prv!),
    'h2_cos' => h == null ? fills['h2_cos']! : math.cos(h.second),
    'h2_sin' => h == null ? fills['h2_sin']! : math.sin(h.second),
    'h3_cos' => h == null ? fills['h3_cos']! : math.cos(h.third),
    'h3_sin' => h == null ? fills['h3_sin']! : math.sin(h.third),
    _ => r.shape![column],
  };
}

/// The fitted weights of one pressure.
class _Fit {
  _Fit(this.columns, this.weights, this.mean, this.sd, this.fills);
  final List<String> columns;

  /// Intercept, then one per column.
  final List<double> weights;
  final List<double> mean, sd;
  final Map<String, double> fills;

  /// The model without its intercept: how this recording differs.
  double shape(BpRecording r) {
    var v = 0.0;
    for (var j = 0; j < columns.length; j++) {
      v += weights[j + 1] * (_value(r, columns[j], fills) - mean[j]) / sd[j];
    }
    return v;
  }

  Map<String, Object> toJson() => {
    'columns': columns,
    'weights': weights,
    'mean': mean,
    'sd': sd,
    'fills': fills,
  };

  static _Fit fromJson(Map<String, dynamic> j) {
    List<double> numbers(String key) => [
      for (final v in j[key] as List) (v as num).toDouble(),
    ];
    final columns = [for (final c in j['columns'] as List) c as String];
    for (final c in columns) {
      if (!offlineBpTimingColumns.contains(c)) {
        throw FormatException('not a timing column: $c');
      }
    }
    return _Fit(columns, numbers('weights'), numbers('mean'), numbers('sd'), {
      for (final e in (j['fills'] as Map).entries)
        e.key as String: (e.value as num).toDouble(),
    });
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
    OfflineBpLevel level = OfflineBpLevel.allRounds,
  }) {
    final t = [
      for (final p in teacher)
        if (p.$1.shape != null) p,
    ];
    final c = [
      for (final p in cuff)
        if (p.$1.shape != null && offlineBpPulseAgrees(p)) p,
    ]..sort((a, b) => a.$1.start.compareTo(b.$1.start));
    if (t.length < offlineBpMinTeacher || c.isEmpty) return null;
    final fits = <bool, _Fit>{};
    final anchor = <bool, double>{};
    for (final systolic in [true, false]) {
      final fit = _ridge(
        t,
        systolic,
        version.columns(systolic),
        weighted: systolic && version == OfflineBpVersion.v3,
      );
      fits[systolic] = fit;
      // One value per round of readings, the rounds averaged.
      final rounds = <List<double>>[];
      DateTime? first;
      for (final p in c) {
        final rest = p.$2.of(systolic) - fit.shape(p.$1);
        if (first != null && p.$1.start.difference(first) < offlineBpRound) {
          rounds.last.add(rest);
        } else {
          rounds.add([rest]);
          first = p.$1.start;
        }
      }
      double meanOf(List<double> r) => r.reduce((a, b) => a + b) / r.length;
      anchor[systolic] = switch (level) {
        OfflineBpLevel.allRounds =>
          rounds.map(meanOf).reduce((a, b) => a + b) / rounds.length,
        OfflineBpLevel.latestRound => meanOf(rounds.last),
      };
    }
    return OfflineBpModel._(version, fits, anchor, t.length, c.length);
  }

  /// The estimate of [r]; null without a pulse shape.
  BpValue? estimate(BpRecording r) {
    if (r.shape == null) return null;
    double of(bool sys) => _anchor[sys]! + _fits[sys]!.shape(r);
    return BpValue(of(true), of(false));
  }

  /// mmHg per standard deviation of each column.
  Map<String, double> weights(bool systolic) {
    final f = _fits[systolic]!;
    return {
      for (var j = 0; j < f.columns.length; j++) f.columns[j]: f.weights[j + 1],
    };
  }

  double anchor(bool systolic) => _anchor[systolic]!;

  /// The model as it stands, to be kept: it estimates the same from it
  /// without the pairs it was fitted on ([fromJson]).
  Map<String, Object> toJson() => {
    'version': version.id,
    'systolic': {..._fits[true]!.toJson(), 'anchor': _anchor[true]!},
    'diastolic': {..._fits[false]!.toJson(), 'anchor': _anchor[false]!},
    'teacherPairs': teacherPairs,
    'cuffPairs': cuffPairs,
  };

  /// A kept model; throws a [FormatException] for anything else.
  static OfflineBpModel fromJson(Map<String, dynamic> j) {
    final version = OfflineBpVersion.values.firstWhere(
      (v) => v.id == j['version'],
      orElse: () => throw FormatException('unknown version ${j['version']}'),
    );
    final sys = (j['systolic'] as Map).cast<String, dynamic>();
    final dia = (j['diastolic'] as Map).cast<String, dynamic>();
    return OfflineBpModel._(
      version,
      {true: _Fit.fromJson(sys), false: _Fit.fromJson(dia)},
      {
        true: (sys['anchor'] as num).toDouble(),
        false: (dia['anchor'] as num).toDouble(),
      },
      j['teacherPairs'] as int,
      j['cuffPairs'] as int,
    );
  }
}

/// Ridge regression of one pressure on the standardised [columns]; the
/// intercept is not pulled towards zero.
_Fit _ridge(
  List<(BpRecording, BpValue)> pairs,
  bool systolic,
  List<String> columns, {
  bool weighted = false,
}) {
  final prvs = [
    for (final p in pairs)
      if (p.$1.prv case final v?) _lnPrv(v),
  ]..sort();
  final phases = [for (final p in pairs) ?p.$1.harmonics];
  double meanOf(double Function(HarmonicPhases) f) => phases.isEmpty
      ? 0
      : phases.map(f).reduce((a, b) => a + b) / phases.length;
  final fills = {
    'ln_prv': prvs.isEmpty ? math.log(30) : prvs[prvs.length ~/ 2],
    'h2_cos': meanOf((h) => math.cos(h.second)),
    'h2_sin': meanOf((h) => math.sin(h.second)),
    'h3_cos': meanOf((h) => math.cos(h.third)),
    'h3_sin': meanOf((h) => math.sin(h.third)),
  };
  final x = [
    for (final p in pairs) [for (final c in columns) _value(p.$1, c, fills)],
  ];
  final m = columns.length;
  final mean = List<double>.filled(m, 0), sd = List<double>.filled(m, 0);
  for (var j = 0; j < m; j++) {
    final v = [for (final row in x) row[j]];
    mean[j] = v.reduce((a, b) => a + b) / v.length;
    sd[j] =
        math.sqrt(
          v.map((e) => (e - mean[j]) * (e - mean[j])).reduce((a, b) => a + b) /
              v.length,
        ) +
        1e-9;
  }
  final rows = [
    for (final row in x)
      [1.0, for (var j = 0; j < m; j++) (row[j] - mean[j]) / sd[j]],
  ];
  final y = [for (final p in pairs) p.$2.of(systolic)];
  final n = m + 1;
  // Weights scaled to a mean of one, so the ridge pulls as hard as
  // unweighted ([offlineBpPairWeight]).
  final raw = [
    for (final p in pairs) weighted ? offlineBpPairWeight(p.$1) : 1.0,
  ];
  final total = raw.reduce((p, q) => p + q);
  final w = [for (final v in raw) total > 0 ? v * raw.length / total : 1.0];
  final a = List.generate(n, (_) => List<double>.filled(n + 1, 0));
  for (var i = 0; i < rows.length; i++) {
    for (var j = 0; j < n; j++) {
      for (var k = 0; k < n; k++) {
        a[j][k] += w[i] * rows[i][j] * rows[i][k];
      }
      a[j][n] += w[i] * rows[i][j] * y[i];
    }
  }
  for (var j = 1; j < n; j++) {
    a[j][j] += offlineBpRidge;
  }
  return _Fit(columns, _solve(a), mean, sd, fills);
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

/// From this moment on, version 3 is fixed: a cuff reading after it was
/// never seen while the version was chosen, so it tests the version
/// prospectively. (Moved from 09:00 to 10:00 UTC the same day when missing
/// phases began to take the teacher's mean, and to 18:00 UTC when pairs
/// whose pulses disagree were left out: readings before then were seen.)
final offlineBpV3FixedAt = DateTime.utc(2026, 12, 6, 18);

/// One cuff reading against the estimate made without it.
class OfflineBpCheck {
  const OfflineBpCheck({
    required this.at,
    required this.cuff,
    required this.estimate,
    required this.baseline,
  });
  final DateTime at;
  final BpValue cuff, estimate;

  /// The mean of the earlier cuff readings: what knowing only the cuff
  /// gives.
  final BpValue baseline;
}

/// Each of [cuff]'s test readings ([isTest]) estimated as it would have
/// been when it was taken: from the teacher pairs and the cuff readings
/// before it alone (the cuff's more than [gap] before, the teacher's more
/// than [teacherGap]). A reading with no cuff reading before it, or too few
/// teacher pairs, is left out.
List<OfflineBpCheck> offlineBpChecks({
  required List<(BpRecording, BpValue)> teacher,
  required List<(BpRecording, BpValue)> cuff,
  required bool Function(BpRecording) isTest,
  OfflineBpVersion version = OfflineBpVersion.v3,
  Duration gap = const Duration(minutes: 30),
  Duration teacherGap = Duration.zero,
  OfflineBpLevel level = OfflineBpLevel.allRounds,
  BpValue? Function(OfflineBpModel model, BpRecording r)? estimateOf,
}) {
  final checks = <OfflineBpCheck>[];
  for (final held in cuff) {
    final r = held.$1;
    if (r.shape == null || !isTest(r) || !offlineBpPulseAgrees(held)) {
      continue;
    }
    final before = [
      for (final p in cuff)
        if (p.$1.start.isBefore(r.start.subtract(gap)) &&
            offlineBpPulseAgrees(p))
          p,
    ];
    if (before.isEmpty) continue;
    final model = OfflineBpModel.fit(
      teacher: [
        for (final p in teacher)
          if (p.$1.start.isBefore(r.start.subtract(teacherGap))) p,
      ],
      cuff: before,
      version: version,
      level: level,
    );
    // As the estimate is shown: one recording's, or as [estimateOf] makes
    // it (the strap's smoothed over its neighbours).
    final estimate = model == null
        ? null
        : estimateOf?.call(model, r) ?? model.estimate(r);
    if (estimate == null) continue;
    // The baseline is the cuff alone, from the same readings the level is:
    // every earlier one, or the latest round of them.
    final known = switch (level) {
      OfflineBpLevel.allRounds => before,
      OfflineBpLevel.latestRound => offlineBpLatestRound(before),
    };
    double mean(bool sys) =>
        known.map((p) => p.$2.of(sys)).reduce((a, b) => a + b) / known.length;
    checks.add(
      OfflineBpCheck(
        at: r.start,
        cuff: held.$2,
        estimate: estimate,
        baseline: BpValue(mean(true), mean(false)),
      ),
    );
  }
  return checks..sort((a, b) => a.at.compareTo(b.at));
}

/// The mean absolute errors of [OfflineBpCheck]s: the estimate's and the
/// baseline's, systolic and diastolic.
class OfflineBpScore {
  const OfflineBpScore({
    required this.count,
    required this.estimate,
    required this.baseline,
  });
  final int count;
  final BpValue estimate, baseline;

  /// The score of [checks]; null without any.
  static OfflineBpScore? of(Iterable<OfflineBpCheck> checks) {
    final l = checks.toList();
    if (l.isEmpty) return null;
    double mae(double Function(OfflineBpCheck) error) =>
        l.map((c) => error(c).abs()).reduce((a, b) => a + b) / l.length;
    return OfflineBpScore(
      count: l.length,
      estimate: BpValue(
        mae((c) => c.estimate.systolic - c.cuff.systolic),
        mae((c) => c.estimate.diastolic - c.cuff.diastolic),
      ),
      baseline: BpValue(
        mae((c) => c.baseline.systolic - c.cuff.systolic),
        mae((c) => c.baseline.diastolic - c.cuff.diastolic),
      ),
    );
  }
}

/// A reading of the bracelet's own, or of the cuff, at [at].
class BpReading {
  const BpReading(this.at, this.value);
  final DateTime at;
  final BpValue value;
}

/// The bracelet's reading of a recording is the one within this of its
/// middle (15 s after its start); a caller may allow more ([window]).
const offlineBpPairWindow = Duration(seconds: 60);

/// Pairs [readings] of the bracelet with [recordings]: each with the
/// recording whose middle is nearest, within [offlineBpPairWindow]. A
/// reading within that window of a [calibrations] start is left out: during
/// a calibration the bracelet echoes the cuff.
List<(BpRecording, BpValue)> offlineBpTeacherPairs(
  List<BpRecording> recordings,
  List<BpReading> readings, {
  List<DateTime> calibrations = const [],
  Duration window = offlineBpPairWindow,
}) {
  if (recordings.isEmpty) return const [];
  const middle = Duration(seconds: 15);
  final pairs = <(BpRecording, BpValue)>[];
  for (final r in readings) {
    BpRecording? nearest;
    final target = r.at.microsecondsSinceEpoch - middle.inMicroseconds;
    int? gap;
    for (final rec in recordings) {
      final d = (rec.start.microsecondsSinceEpoch - target).abs();
      if (gap == null || d < gap) {
        gap = d;
        nearest = rec;
      }
    }
    if (gap! > window.inMicroseconds) continue;
    final echo = calibrations.any(
      (c) => nearest!.start.difference(c).abs() < offlineBpPairWindow,
    );
    if (!echo) pairs.add((nearest!, r.value));
  }
  return pairs;
}

/// The readings of [cuff]'s latest round: those within [offlineBpRound] of
/// the first of it, the last reading's round.
List<(BpRecording, BpValue)> offlineBpLatestRound(
  List<(BpRecording, BpValue)> cuff,
) {
  if (cuff.isEmpty) return const [];
  final sorted = [...cuff]..sort((a, b) => a.$1.start.compareTo(b.$1.start));
  // Rounds as the model groups them: from each round's first reading.
  var first = sorted.first.$1.start;
  var round = <(BpRecording, BpValue)>[];
  for (final p in sorted) {
    if (p.$1.start.difference(first) < offlineBpRound) {
      round.add(p);
    } else {
      round = [p];
      first = p.$1.start;
    }
  }
  return round;
}
