// What the blood pressure estimates miss, and the day's circumstances
// beside it, for fjelia_core's bpCovariateSearch and bpCorrection: the same
// on the phone and the computer.
import 'package:drift/drift.dart';
import 'package:fjelia_core/services/bp_correction.dart';
import 'package:fjelia_core/services/bp_hourly.dart' show bpReferenceTypes;
import 'package:fjelia_core/services/hilo/offline_bp.dart' show BpValue;
import 'package:fjelia_data/database.dart';

/// The bracelet's estimates a cuff reading is held against: its own
/// readings and the phone's offline estimate.
const bpEstimateTypes = {'POD', 'OFFLINE'};

/// How near an estimate must be to a cuff reading to be its pair; one
/// nearer than [bpEchoWithin] is the bracelet repeating the cuff during a
/// calibration, not an estimate. Ten minutes, not thirty: over half an
/// hour the pressure really changes, and the "error" followed the change
/// of heart rate between the two (r 0.63 over 106 pairs; 0.1–0.3 within
/// ten minutes, 16 Dec 2026), which would let the search mistake a change
/// of the moment for a miss of the estimate.
const bpPairWithin = Duration(minutes: 10);
const bpEchoWithin = Duration(minutes: 1);

DateTime _day(DateTime t) {
  final l = t.toLocal();
  return DateTime(l.year, l.month, l.day);
}

/// The circumstances ([BpCovariate]) of each day from [from] to [to]: the
/// deviations from the 28 days before where a level is personal, the plain
/// value where it is not (bedtime, training load).
Future<Map<DateTime, Map<String, double>>> loadBpDayCovariates(
  AppDatabase db, {
  required DateTime from,
  required DateTime to,
}) async {
  final since = DateTime(from.year, from.month, from.day - 29);
  final hrv = <DateTime, double>{},
      rhr = <DateTime, double>{},
      nightStress = <DateTime, double>{},
      dayStress = <DateTime, double>{},
      sleep = <DateTime, double>{},
      bedtime = <DateTime, double>{},
      load = <DateTime, double>{};
  for (final r in await (db.select(
    db.hrvRecords,
  )..where((t) => t.date.isBiggerOrEqualValue(since))).get()) {
    final d = _day(r.date);
    if (r.hrvLastNight case final v? when v > 0) hrv[d] = v;
    if (r.restingHeartRate case final v? when v > 0) rhr[d] = v.toDouble();
    if (r.stressLevel case final v? when v > 0) nightStress[d] = v;
  }
  for (final r in await (db.select(
    db.sleepRecords,
  )..where((t) => t.date.isBiggerOrEqualValue(since))).get()) {
    final d = _day(r.date);
    if (r.totalSleepSeconds > 0) sleep[d] = r.totalSleepSeconds / 3600;
    if (r.sleepStart case final s?) {
      final l = s.toLocal();
      final h = l.hour + l.minute / 60;
      // After midnight counts on from 24: one in the night is 25.
      bedtime[d] = h > 12 ? h : h + 24;
    }
  }
  for (final r in await (db.select(
    db.wellnessRecords,
  )..where((t) => t.date.isBiggerOrEqualValue(since))).get()) {
    if (r.averageStress case final v? when v > 0) {
      // The day before's stress, for the morning after.
      final d = _day(r.date);
      dayStress[DateTime(d.year, d.month, d.day + 1)] = v;
    }
  }
  // The load alone: no samples or routes unpacked on the UI's isolate.
  for (final a in await db.activitiesWithoutSeries(from: since)) {
    final d = _day(a.startDate);
    load[d] = (load[d] ?? 0) + (a.trainingLoad ?? 0);
  }
  final out = <DateTime, Map<String, double>>{};
  for (
    var d = _day(from);
    !d.isAfter(_day(to));
    d = DateTime(d.year, d.month, d.day + 1)
  ) {
    DateTime back(int n) => DateTime(d.year, d.month, d.day - n);
    out[d] = {
      BpCovariate.hrv: ?bpDeviation(hrv, d),
      BpCovariate.restingHr: ?bpDeviation(rhr, d),
      BpCovariate.nightStress: ?bpDeviation(nightStress, d),
      BpCovariate.dayStressBefore: ?bpDeviation(dayStress, d),
      BpCovariate.sleepHours: ?bpDeviation(sleep, d),
      BpCovariate.bedtime: ?bedtime[d],
      BpCovariate.loadBefore: load[back(1)] ?? 0,
      BpCovariate.load3Days: [for (var i = 1; i <= 3; i++) load[back(i)] ?? 0]
          .reduce((a, b) => a + b),
    };
  }
  return out;
}

/// Each cuff reading of the last [days] days (the stored ones, and
/// [extraCuffs]: those only the bracelet's research archive keeps) against
/// the bracelet's nearest estimate within [bpPairWithin], with its day's
/// circumstances. [estimates], when given, are the estimates held against
/// the cuff instead of the stored ones: the phone passes its estimates as
/// worked out, before any correction, so a correction never learns from
/// itself.
Future<List<BpErrorSample>> loadBpErrorSamples(
  AppDatabase db, {
  List<({DateTime at, int systolic, int diastolic})> extraCuffs = const [],
  List<({DateTime at, BpValue value})>? estimates,
  DateTime? now,
  int days = 400,
}) async {
  final until = now ?? DateTime.now();
  final since = until.subtract(Duration(days: days));
  final rows = await db.getBpInRange(since, until);
  final cuffs = <({DateTime at, BpValue value})>[
    for (final r in rows)
      if (bpReferenceTypes.contains(r.measurementType.toUpperCase()))
        (
          at: r.measuredAt,
          value: BpValue(r.systolic.toDouble(), r.diastolic.toDouble()),
        ),
  ];
  for (final c in extraCuffs) {
    if (c.at.isBefore(since)) continue;
    // A round in both is counted once.
    if (cuffs.any(
      (x) =>
          x.at.difference(c.at).abs() < const Duration(minutes: 3) &&
          x.value.systolic == c.systolic,
    )) {
      continue;
    }
    cuffs.add((
      at: c.at,
      value: BpValue(c.systolic.toDouble(), c.diastolic.toDouble()),
    ));
  }
  final held =
      estimates ??
      [
        for (final r in rows)
          if (bpEstimateTypes.contains(r.measurementType))
            (
              at: r.measuredAt,
              value: BpValue(r.systolic.toDouble(), r.diastolic.toDouble()),
            ),
      ];
  if (cuffs.isEmpty || held.isEmpty) return const [];
  final covariates = await loadBpDayCovariates(db, from: since, to: until);
  final samples = <BpErrorSample>[];
  for (final c in cuffs) {
    ({DateTime at, BpValue value})? best;
    Duration? gap;
    for (final e in held) {
      final d = e.at.difference(c.at).abs();
      if (d <= bpEchoWithin || d > bpPairWithin) continue;
      if (gap == null || d < gap) {
        gap = d;
        best = e;
      }
    }
    if (best == null) continue;
    samples.add(
      BpErrorSample(
        at: c.at,
        error: BpValue(
          c.value.systolic - best.value.systolic,
          c.value.diastolic - best.value.diastolic,
        ),
        covariates: covariates[_day(c.at)] ?? const {},
      ),
    );
  }
  return samples..sort((a, b) => a.at.compareTo(b.at));
}
