import 'dart:math' as math;

import 'offline_bp.dart';

/// Calibrating once, then measuring offline for two weeks.
///
/// A calibration freezes a v3 model ([OfflineBpModel]): its weights from the
/// teacher pairs up to then, its level from the cuff rounds of the two weeks
/// before. For [offlineBpCalibrationValid] every estimate comes from that
/// frozen model; nothing is fitted again, so it needs neither the Hilo
/// cloud nor new teacher pairs. Cuff readings taken meanwhile only check
/// it ([OfflineBpCalibrationCheck]); they set the level of the next one.

/// How long a calibration holds.
const offlineBpCalibrationValid = Duration(days: 14);

/// How far back a calibration takes its cuff rounds.
const offlineBpCalibrationWindow = Duration(days: 14);

/// The cuff rounds a calibration needs: a 24 h measurement brings many, a
/// round of "Measure now" one.
const offlineBpCalibrationRounds = 3;

/// At least one cuff measurement this often, to check the calibration.
const offlineBpCheckEvery = Duration(days: 7);

/// A check further off than this, systolic or diastolic, asks for a new
/// calibration before its time.
const offlineBpDriftLimit = 8.0;

/// [cuff]'s usable pairs (a pulse shape, pulses that agree) grouped into
/// rounds: readings within [offlineBpRound] of a round's first.
List<List<(BpRecording, BpValue)>> offlineBpRounds(
  Iterable<(BpRecording, BpValue)> cuff,
) {
  final usable = [
    for (final p in cuff)
      if (p.$1.shape != null && offlineBpPulseAgrees(p)) p,
  ]..sort((a, b) => a.$1.start.compareTo(b.$1.start));
  final rounds = <List<(BpRecording, BpValue)>>[];
  for (final p in usable) {
    if (rounds.isNotEmpty &&
        p.$1.start.difference(rounds.last.first.$1.start) < offlineBpRound) {
      rounds.last.add(p);
    } else {
      rounds.add([p]);
    }
  }
  return rounds;
}

/// A frozen model and when it was made.
class OfflineBpCalibration {
  const OfflineBpCalibration({
    required this.at,
    required this.model,
    required this.rounds,
  });

  /// The time of its last cuff round.
  final DateTime at;
  final OfflineBpModel model;

  /// The cuff rounds that set its level.
  final int rounds;

  DateTime get validUntil => at.add(offlineBpCalibrationValid);
  bool expiredAt(DateTime now) => !now.isBefore(validUntil);

  Map<String, Object> toJson() => {
    'v': 1,
    'at': at.toUtc().toIso8601String(),
    'rounds': rounds,
    'model': model.toJson(),
  };

  /// A kept calibration; throws a [FormatException] for anything else.
  static OfflineBpCalibration fromJson(Map<String, dynamic> j) {
    if (j['v'] != 1) throw FormatException('calibration version ${j['v']}');
    final at = DateTime.parse(j['at'] as String);
    final model = OfflineBpModel.fromJson(
      (j['model'] as Map).cast<String, dynamic>(),
    );
    if (model.version != OfflineBpVersion.v3) {
      throw const FormatException('a calibration freezes a v3 model');
    }
    return OfflineBpCalibration(
      at: at,
      model: model,
      rounds: j['rounds'] as int,
    );
  }
}

/// [cuff]'s rounds a calibration at [at] would take: those of the
/// [offlineBpCalibrationWindow] before it, and after [since] (the previous
/// calibration: its rounds are not taken twice).
List<List<(BpRecording, BpValue)>> offlineBpCalibrationRoundsAt(
  List<(BpRecording, BpValue)> cuff,
  DateTime at, {
  DateTime? since,
}) {
  final from = at.subtract(offlineBpCalibrationWindow);
  return [
    for (final r in offlineBpRounds(cuff))
      if (!r.first.$1.start.isBefore(from) &&
          !r.first.$1.start.isAfter(at) &&
          (since == null || r.first.$1.start.isAfter(since)))
        r,
  ];
}

/// A calibration from the cuff rounds before [at] (see
/// [offlineBpCalibrationRoundsAt]); null with fewer than
/// [offlineBpCalibrationRounds] of them or too few teacher pairs. Its time is
/// that of its last round.
OfflineBpCalibration? offlineBpCalibrate({
  required List<(BpRecording, BpValue)> teacher,
  required List<(BpRecording, BpValue)> cuff,
  required DateTime at,
  DateTime? since,
}) {
  final rounds = offlineBpCalibrationRoundsAt(cuff, at, since: since);
  if (rounds.length < offlineBpCalibrationRounds) return null;
  final last = rounds.last.last.$1.start;
  final model = OfflineBpModel.fit(
    teacher: [
      for (final p in teacher)
        if (!p.$1.start.isAfter(last)) p,
    ],
    cuff: [for (final r in rounds) ...r],
    version: OfflineBpVersion.v3,
  );
  return model == null
      ? null
      : OfflineBpCalibration(at: last, model: model, rounds: rounds.length);
}

/// The calibration an estimate at [t] comes from: the latest made before
/// it; null before the first.
OfflineBpCalibration? offlineBpCalibrationAt(
  List<OfflineBpCalibration> calibrations,
  DateTime t,
) {
  OfflineBpCalibration? found;
  for (final c in calibrations) {
    if (!c.at.isAfter(t) && (found == null || c.at.isAfter(found.at))) {
      found = c;
    }
  }
  return found;
}

/// A cuff reading taken while a calibration held, against its estimate
/// and against the calibration's cuff value alone.
class OfflineBpCalibrationCheck {
  const OfflineBpCalibrationCheck({
    required this.at,
    required this.calibration,
    required this.cuff,
    required this.estimate,
    required this.baseline,
  });
  final DateTime at;
  final OfflineBpCalibration calibration;
  final BpValue cuff, estimate;

  /// The mean of the cuff readings the calibration was made from: what
  /// showing that value alone, without the pod, would have said.
  final BpValue baseline;

  BpValue get error => BpValue(
    estimate.systolic - cuff.systolic,
    estimate.diastolic - cuff.diastolic,
  );

  BpValue get baselineError => BpValue(
    baseline.systolic - cuff.systolic,
    baseline.diastolic - cuff.diastolic,
  );

  /// Days since the calibration.
  int get day => at.difference(calibration.at).inDays;

  bool get drifted =>
      error.systolic.abs() > offlineBpDriftLimit ||
      error.diastolic.abs() > offlineBpDriftLimit;
}

double _mean(Iterable<double> v) => v.reduce((a, b) => a + b) / v.length;

BpValue _meanOf(Iterable<BpValue> v) =>
    BpValue(_mean(v.map((x) => x.systolic)), _mean(v.map((x) => x.diastolic)));

/// The mean of the cuff readings [c] was made from: those of its rounds,
/// after the calibration before it.
BpValue? _baseline(
  List<OfflineBpCalibration> calibrations,
  List<(BpRecording, BpValue)> cuff,
  OfflineBpCalibration c,
) {
  final before = offlineBpCalibrationAt([
    for (final x in calibrations)
      if (x.at.isBefore(c.at)) x,
  ], c.at);
  final pairs = [
    for (final r in offlineBpCalibrationRoundsAt(cuff, c.at, since: before?.at))
      ...r,
  ];
  return pairs.isEmpty ? null : _meanOf(pairs.map((p) => p.$2));
}

/// Every cuff round after a calibration and before it expired (or the next
/// one was made), the round's mean against the frozen model's.
List<OfflineBpCalibrationCheck> offlineBpCalibrationChecks(
  List<OfflineBpCalibration> calibrations,
  List<(BpRecording, BpValue)> cuff,
) {
  final checks = <OfflineBpCalibrationCheck>[];
  final baselines = <OfflineBpCalibration, BpValue?>{};
  for (final round in offlineBpRounds(cuff)) {
    final t = round.first.$1.start;
    final c = offlineBpCalibrationAt(calibrations, t);
    if (c == null || !t.isAfter(c.at) || c.expiredAt(t)) continue;
    final estimates = [for (final p in round) ?c.model.estimate(p.$1)];
    final baseline = baselines.putIfAbsent(
      c,
      () => _baseline(calibrations, cuff, c),
    );
    if (estimates.isEmpty || baseline == null) continue;
    checks.add(
      OfflineBpCalibrationCheck(
        at: t,
        calibration: c,
        cuff: BpValue(
          _mean(round.map((p) => p.$2.systolic)),
          _mean(round.map((p) => p.$2.diastolic)),
        ),
        estimate: BpValue(
          _mean(estimates.map((e) => e.systolic)),
          _mean(estimates.map((e) => e.diastolic)),
        ),
        baseline: baseline,
      ),
    );
  }
  return checks;
}

/// The limits of ISO 81060-2 a reference device must keep: the mean error
/// within this, systolic and diastolic …
const offlineBpIsoMean = 5.0;

/// … and the standard deviation of the errors below this.
const offlineBpIsoSd = 8.0;

/// How far the checks were off, counted as ISO 81060-2 counts: the mean
/// of the errors and their standard deviation, for the estimate and for
/// the calibration's cuff value alone. One check is one cuff round.
class OfflineBpAccuracy {
  const OfflineBpAccuracy({
    required this.count,
    required this.mean,
    required this.sd,
    required this.baselineMean,
    required this.baselineSd,
  });
  final int count;
  final BpValue mean, sd, baselineMean, baselineSd;

  /// Whether the estimate keeps both limits; an SD needs two checks.
  bool get withinIso =>
      count >= 2 &&
      mean.systolic.abs() <= offlineBpIsoMean &&
      mean.diastolic.abs() <= offlineBpIsoMean &&
      sd.systolic <= offlineBpIsoSd &&
      sd.diastolic <= offlineBpIsoSd;

  /// Null without checks; the SDs are 0 with one.
  static OfflineBpAccuracy? of(Iterable<OfflineBpCalibrationCheck> checks) {
    final list = checks.toList();
    if (list.isEmpty) return null;
    double sd(Iterable<double> v) {
      final x = v.toList();
      if (x.length < 2) return 0;
      final m = _mean(x);
      return math.sqrt(
        x.map((e) => (e - m) * (e - m)).reduce((a, b) => a + b) /
            (x.length - 1),
      );
    }

    BpValue sdOf(Iterable<BpValue> v) =>
        BpValue(sd(v.map((x) => x.systolic)), sd(v.map((x) => x.diastolic)));
    final errors = list.map((c) => c.error);
    final baseline = list.map((c) => c.baselineError);
    return OfflineBpAccuracy(
      count: list.length,
      mean: _meanOf(errors),
      sd: sdOf(errors),
      baselineMean: _meanOf(baseline),
      baselineSd: sdOf(baseline),
    );
  }
}

/// How far after a change test's mark its cuff reading may start: the pod
/// and the cuff may wait for each other.
const offlineBpChangeTestReach = Duration(minutes: 5);

/// When the two measurements of a change test started: at rest, and right
/// after two minutes of a wall sit.
typedef OfflineBpChangeMark = ({DateTime rest, DateTime raised});

/// The pair of [cuff] measured for a mark at [t]: the first that starts
/// from half a minute before it to [offlineBpChangeTestReach] after.
(BpRecording, BpValue)? _pairAt(List<(BpRecording, BpValue)> cuff, DateTime t) {
  (BpRecording, BpValue)? found;
  for (final p in cuff) {
    final s = p.$1.start;
    if (s.isBefore(t.subtract(const Duration(seconds: 30))) ||
        s.isAfter(t.add(offlineBpChangeTestReach))) {
      continue;
    }
    if (found == null || s.isBefore(found.$1.start)) found = p;
  }
  return found;
}

/// Whether [pair] was measured for one of [marks]. Such readings are no
/// calibration and no check: the raised one would lift the level.
bool offlineBpInChangeTest(
  (BpRecording, BpValue) pair,
  List<OfflineBpChangeMark> marks,
) {
  final s = pair.$1.start;
  return marks.any(
    (m) => [m.rest, m.raised].any(
      (t) =>
          !s.isBefore(t.subtract(const Duration(seconds: 30))) &&
          !s.isAfter(t.add(offlineBpChangeTestReach)),
    ),
  );
}

/// A change test: whether the estimate follows the blood pressure when it
/// rises, not only its level.
class OfflineBpChangeTest {
  const OfflineBpChangeTest({
    required this.at,
    required this.restCuff,
    required this.raisedCuff,
    required this.restEstimate,
    required this.raisedEstimate,
  });

  /// When the reading at rest started.
  final DateTime at;
  final BpValue restCuff, raisedCuff, restEstimate, raisedEstimate;

  BpValue get cuffChange => BpValue(
    raisedCuff.systolic - restCuff.systolic,
    raisedCuff.diastolic - restCuff.diastolic,
  );

  BpValue get estimateChange => BpValue(
    raisedEstimate.systolic - restEstimate.systolic,
    raisedEstimate.diastolic - restEstimate.diastolic,
  );
}

/// The change tests of [marks] with both readings in [cuff] and both
/// estimated by [estimate].
List<OfflineBpChangeTest> offlineBpChangeTests({
  required List<(BpRecording, BpValue)> cuff,
  required List<OfflineBpChangeMark> marks,
  required BpValue? Function(BpRecording) estimate,
}) => [
  for (final m in marks)
    if ((_pairAt(cuff, m.rest), _pairAt(cuff, m.raised))
        case ((final rest?, final raised?)) when !identical(rest, raised))
      if ((estimate(rest.$1), estimate(raised.$1))
          case ((final restEstimate?, final raisedEstimate?)))
        OfflineBpChangeTest(
          at: rest.$1.start,
          restCuff: rest.$2,
          raisedCuff: raised.$2,
          restEstimate: restEstimate,
          raisedEstimate: raisedEstimate,
        ),
];

/// What the person should do now.
enum OfflineBpTodo {
  /// Nothing: the calibration holds and was checked this week.
  none,

  /// No calibration yet, or it expired or drifted: calibrate, from the
  /// cuff rounds there are or by measuring.
  calibrate,

  /// The calibration holds, but no cuff measurement this week.
  check,
}

/// The state of calibrating at [now].
class OfflineBpCalibrationStatus {
  const OfflineBpCalibrationStatus({
    required this.current,
    required this.checks,
    this.allChecks = const [],
    required this.roundsReady,
    required this.lastRound,
    required this.todo,
  });

  /// The latest calibration, expired or not.
  final OfflineBpCalibration? current;

  /// The checks of [current].
  final List<OfflineBpCalibrationCheck> checks;

  /// The checks of every calibration so far.
  final List<OfflineBpCalibrationCheck> allChecks;

  /// The cuff rounds a calibration now would take; it can be made with
  /// [offlineBpCalibrationRounds] of them.
  final int roundsReady;

  /// The latest cuff round.
  final DateTime? lastRound;
  final OfflineBpTodo todo;

  bool get canCalibrate => roundsReady >= offlineBpCalibrationRounds;

  /// Whether the latest check was off by more than [offlineBpDriftLimit].
  bool get drifted => checks.isNotEmpty && checks.last.drifted;

  static OfflineBpCalibrationStatus of({
    required List<OfflineBpCalibration> calibrations,
    required List<(BpRecording, BpValue)> cuff,
    required DateTime now,
  }) {
    final current = offlineBpCalibrationAt(calibrations, now);
    final all = offlineBpCalibrationChecks(calibrations, cuff);
    final checks = [
      for (final c in all)
        if (identical(c.calibration, current)) c,
    ];
    final rounds = offlineBpRounds(cuff);
    final lastRound = rounds.isEmpty ? null : rounds.last.first.$1.start;
    final ready = offlineBpCalibrationRoundsAt(
      cuff,
      now,
      since: current?.at,
    ).length;
    final drifted = checks.isNotEmpty && checks.last.drifted;
    final OfflineBpTodo todo;
    if (current == null || current.expiredAt(now) || drifted) {
      todo = OfflineBpTodo.calibrate;
    } else {
      final last = [
        current.at,
        ?lastRound,
      ].reduce((a, b) => a.isAfter(b) ? a : b);
      todo = now.difference(last) >= offlineBpCheckEvery
          ? OfflineBpTodo.check
          : OfflineBpTodo.none;
    }
    return OfflineBpCalibrationStatus(
      current: current,
      checks: checks,
      allChecks: all,
      roundsReady: ready,
      lastRound: lastRound,
      todo: todo,
    );
  }
}
