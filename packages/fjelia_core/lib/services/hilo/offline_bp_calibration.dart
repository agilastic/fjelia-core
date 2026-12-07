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

/// A cuff reading taken while a calibration held, against its estimate.
class OfflineBpCalibrationCheck {
  const OfflineBpCalibrationCheck({
    required this.at,
    required this.calibration,
    required this.cuff,
    required this.estimate,
  });
  final DateTime at;
  final OfflineBpCalibration calibration;
  final BpValue cuff, estimate;

  BpValue get error => BpValue(
    estimate.systolic - cuff.systolic,
    estimate.diastolic - cuff.diastolic,
  );

  /// Days since the calibration.
  int get day => at.difference(calibration.at).inDays;

  bool get drifted =>
      error.systolic.abs() > offlineBpDriftLimit ||
      error.diastolic.abs() > offlineBpDriftLimit;
}

/// Every cuff round after a calibration and before it expired (or the next
/// one was made), the round's mean against the frozen model's.
List<OfflineBpCalibrationCheck> offlineBpCalibrationChecks(
  List<OfflineBpCalibration> calibrations,
  List<(BpRecording, BpValue)> cuff,
) {
  final checks = <OfflineBpCalibrationCheck>[];
  for (final round in offlineBpRounds(cuff)) {
    final t = round.first.$1.start;
    final c = offlineBpCalibrationAt(calibrations, t);
    if (c == null || !t.isAfter(c.at) || c.expiredAt(t)) continue;
    final estimates = [for (final p in round) ?c.model.estimate(p.$1)];
    if (estimates.isEmpty) continue;
    double mean(Iterable<double> v) => v.reduce((a, b) => a + b) / v.length;
    checks.add(
      OfflineBpCalibrationCheck(
        at: t,
        calibration: c,
        cuff: BpValue(
          mean(round.map((p) => p.$2.systolic)),
          mean(round.map((p) => p.$2.diastolic)),
        ),
        estimate: BpValue(
          mean(estimates.map((e) => e.systolic)),
          mean(estimates.map((e) => e.diastolic)),
        ),
      ),
    );
  }
  return checks;
}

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
    required this.roundsReady,
    required this.lastRound,
    required this.todo,
  });

  /// The latest calibration, expired or not.
  final OfflineBpCalibration? current;

  /// The checks of [current].
  final List<OfflineBpCalibrationCheck> checks;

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
      roundsReady: ready,
      lastRound: lastRound,
      todo: todo,
    );
  }
}
