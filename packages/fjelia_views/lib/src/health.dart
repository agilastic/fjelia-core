import 'package:drift/drift.dart';
import 'package:fjelia_core/services/readiness.dart';
import 'package:fjelia_core/models/scores.dart' show SleepNeedSource;
import 'package:fjelia_data/database.dart';
import 'package:fjelia_core/models/garmin_data.dart'
    show BodyBatteryReport, SleepData;
import 'package:fjelia_core/services/score_calculator.dart';
import 'package:fjelia_core/utils/days.dart';

import 'blood_pressure_days.dart';
import '../coach/sleep_orientation_reader.dart';

import 'package:fjelia_core/models/sleep_orientation.dart';

/// A value per day, oldest first.
typedef DailySeries = List<(DateTime, double)>;

/// One measure's latest value and how it compares with the week before.
class HealthMetric {
  const HealthMetric(this.series);

  final DailySeries series;

  (DateTime, double)? get latest => series.isEmpty ? null : series.last;

  /// The average of the 7 days before the latest value; null without them.
  double? get weekBefore {
    final last = latest;
    if (last == null) return null;
    final from = last.$1.subtract(const Duration(days: 8));
    final values = [
      for (final (d, v) in series)
        if (d.isAfter(from) && d.isBefore(last.$1)) v,
    ];
    return values.isEmpty
        ? null
        : values.reduce((a, b) => a + b) / values.length;
  }

  /// Latest minus [weekBefore].
  double? get change {
    final last = latest, before = weekBefore;
    return last == null || before == null ? null : last.$2 - before;
  }

  bool get isEmpty => series.isEmpty;
}

/// One night.
class SleepNight {
  const SleepNight({
    required this.date,
    required this.total,
    this.deep,
    this.rem,
    this.light,
    this.awake,
    this.score,
  });
  final DateTime date;
  final Duration total;
  final Duration? deep, rem, light, awake;
  final double? score;
}

/// A day's blood pressure.
class BloodPressureDay {
  const BloodPressureDay(this.date, this.systolic, this.diastolic, this.count);
  final DateTime date;
  final double systolic, diastolic;
  final int count;
}

/// An ECG recording, without its waveform.
class EcgItem {
  const EcgItem({
    required this.id,
    required this.recordedAt,
    required this.kind,
    required this.duration,
    this.device,
    this.note,
  });
  final String id;
  final DateTime recordedAt;

  /// `spot`, `sleep`, `workout` or the like, as the phone recorded it.
  final String kind;
  final Duration duration;
  final String? device;
  final String? note;
}

/// Everything the Health screen shows.
/// The energy curve of the newest day that has one (Garmin Body Battery).
class EnergyDay {
  const EnergyDay({
    required this.date,
    required this.samples,
    this.charged,
    this.drained,
  });
  final DateTime date;

  /// Local time and level 0–100, oldest first.
  final List<(DateTime, int)> samples;
  final int? charged, drained;
  int get current => samples.last.$2;
}

/// The newest scale reading with everything the scale measured.
/// The values a smart scale measures.
enum BodyValue {
  bodyFat,
  bmi,
  bodyWater,
  muscleMass,
  boneMass,
  leanBodyMass,
  visceralFat,
  protein,
  bmr,
  bodyAge,
}

class BodyComposition {
  const BodyComposition({
    required this.at,
    this.bmi,
    this.bodyWater,
    this.muscleMass,
    this.boneMass,
    this.visceralFat,
    this.protein,
    this.bodyAge,
    this.bmr,
    this.leanBodyMass,
  });
  final DateTime at;

  /// kg for masses, % for water and protein, kcal for the BMR, years for
  /// body age, the scale's index for visceral fat.
  final double? bmi, bodyWater, muscleMass, boneMass, visceralFat;
  final double? protein, bodyAge, bmr, leanBodyMass;
}

/// Blood pressure through the day over the last weeks: the average by hour
/// of the day, and how far it falls at night.
class BloodPressureRhythm {
  const BloodPressureRhythm({required this.byHour, this.nightDip});

  /// Hour of the day (0–23), average systolic and diastolic.
  final List<(int, double, double)> byHour;

  /// The night's systolic below the day's, in percent, averaged over the
  /// days measured both by day and by night; more than 10 is healthy.
  final double? nightDip;
}

/// Last night against a device estimate or an automatic comparison duration.
class SleepNeed {
  const SleepNeed({
    required this.date,
    required this.slept,
    required this.need,
    required this.score,
    required this.deepPercent,
    this.needSource = SleepNeedSource.defaultReference,
    this.referenceNights = 0,
    this.orientation,
  });
  final DateTime date;
  final Duration slept, need;
  final double score, deepPercent;
  final SleepNeedSource needSource;
  final int referenceNights;
  final SleepOrientation? orientation;

  /// Slept as a share of the comparison duration, in percent.
  int get performance =>
      (slept.inMinutes / need.inMinutes * 100).round().clamp(0, 999);
}

class HealthView {
  const HealthView({
    required this.days,
    required this.hrv,
    required this.restingHr,
    required this.sleepHours,
    required this.sleepScore,
    required this.nights,
    required this.steps,
    required this.weight,
    required this.bodyFat,
    required this.bloodPressure,
    required this.readiness,
    required this.ecg,
    this.energy,
    this.body,
    this.rhythm,
    this.sleepNeed,
    this.composition = const {},
  });

  final EnergyDay? energy;
  final BodyComposition? body;

  /// Each body composition value over the period, by [BodyValue], for the
  /// chart that opens when a value is picked.
  final Map<BodyValue, DailySeries> composition;
  final BloodPressureRhythm? rhythm;
  final SleepNeed? sleepNeed;

  final int days;
  final HealthMetric hrv;
  final HealthMetric restingHr;
  final HealthMetric sleepHours;
  final HealthMetric sleepScore;

  /// The last 14 nights, newest last.
  final List<SleepNight> nights;
  final HealthMetric steps;
  final HealthMetric weight;
  final HealthMetric bodyFat;
  final List<BloodPressureDay> bloodPressure;

  /// The morning verdict per day.
  final Map<DateTime, ReadinessLevel> readiness;

  /// The newest recordings first.
  final List<EcgItem> ecg;

  bool get isEmpty =>
      energy == null &&
      body == null &&
      hrv.isEmpty &&
      restingHr.isEmpty &&
      sleepHours.isEmpty &&
      weight.isEmpty &&
      bloodPressure.isEmpty &&
      ecg.isEmpty;
}

Future<HealthView> loadHealth(
  AppDatabase db, {
  int days = 90,
  DateTime? now,
}) async {
  final today = dayOf(now ?? DateTime.now());
  final from = DateTime(today.year, today.month, today.day - days + 1);
  final until = DateTime(today.year, today.month, today.day + 1);
  DailySeries series(Iterable<(DateTime, double?)> raw) {
    final byDay = <DateTime, double>{};
    for (final (d, v) in raw) {
      if (v == null || !v.isFinite || v <= 0) continue;
      byDay[dayOf(d.toLocal())] = v;
    }
    final keys = byDay.keys.toList()..sort();
    return [for (final k in keys) (k, byDay[k]!)];
  }

  final hrvRows =
      await (db.select(db.hrvRecords)..where(
            (t) =>
                t.date.isBiggerOrEqualValue(from) &
                t.date.isSmallerThanValue(until),
          ))
          .get();
  final sleepRows =
      await (db.select(db.sleepRecords)
            ..where(
              (t) =>
                  t.date.isBiggerOrEqualValue(from) &
                  t.date.isSmallerThanValue(until),
            )
            ..orderBy([(t) => OrderingTerm(expression: t.date)]))
          .get();
  final wellness =
      await (db.select(db.wellnessRecords)..where(
            (t) =>
                t.date.isBiggerOrEqualValue(from) &
                t.date.isSmallerThanValue(until),
          ))
          .get();
  final scale =
      await (db.select(db.renphoRecords)..where(
            (t) =>
                t.measuredAt.isBiggerOrEqualValue(from) &
                t.measuredAt.isSmallerThanValue(until),
          ))
          .get();
  final bp =
      await (db.select(db.dailyBpSummaries)
            ..where(
              (t) =>
                  t.date.isBiggerOrEqualValue(from) &
                  t.date.isSmallerThanValue(until),
            )
            ..orderBy([(t) => OrderingTerm(expression: t.date)]))
          .get();
  // A day the cloud summarised keeps its summary; any other day (the
  // bracelet offline, without the Hilo cloud) is the mean of its stored
  // readings, the offline estimates where it has them.
  final summarised = {for (final b in bp) dayOf(b.date.toLocal())};
  final readingsByDay = <DateTime, List<BpMeasurement>>{};
  for (final r
      in await (db.select(db.bpMeasurements)..where(
            (t) =>
                t.measuredAt.isBiggerOrEqualValue(from) &
                t.measuredAt.isSmallerThanValue(until),
          ))
          .get()) {
    final day = dayOf(r.measuredAt.toLocal());
    if (r.systolic > r.diastolic && !summarised.contains(day)) {
      (readingsByDay[day] ??= []).add(r);
    }
  }
  final recorded = <BloodPressureDay>[];
  for (final MapEntry(key: day, value: all) in readingsByDay.entries) {
    final offline = [
      for (final r in all)
        if (r.measurementType == 'OFFLINE') r,
    ];
    recorded.add(_bpDay(day, offline.isEmpty ? all : offline));
  }
  final readiness = <DateTime, ReadinessLevel>{};
  for (final r
      in await (db.select(db.dailyReadinessRecords)..where(
            (t) =>
                t.athleteId.equals('self') &
                t.date.isBiggerOrEqualValue(from) &
                t.date.isSmallerThanValue(until),
          ))
          .get()) {
    if (ReadinessLevel.values.asNameMap()[r.level] case final level?) {
      readiness[dayOf(r.date.toLocal())] = level;
    }
  }
  // Energy: the newest of the last three days with a curve.
  EnergyDay? energy;
  for (final w
      in await (db.select(db.wellnessRecords)
            ..where(
              (t) =>
                  t.date.isBiggerOrEqualValue(
                    DateTime(today.year, today.month, today.day - 2),
                  ) &
                  t.bodyBatteryJson.isNotNull(),
            )
            ..orderBy([(t) => OrderingTerm.desc(t.date)])
            ..limit(1))
          .get()) {
    final r = BodyBatteryReport.fromStored(
      dayOf(w.date.toLocal()),
      w.bodyBatteryJson!,
      charged: w.bodyBatteryCharged,
      drained: w.bodyBatteryDrained,
    );
    if (r != null) {
      energy = EnergyDay(
        date: r.date,
        samples: [for (final s in r.samples) (s.timestamp.toLocal(), s.value)],
        charged: r.charged,
        drained: r.drained,
      );
    }
  }
  final newestScale =
      await (db.select(db.renphoRecords)
            ..orderBy([(t) => OrderingTerm.desc(t.measuredAt)])
            ..limit(1))
          .getSingleOrNull();
  final rhythm = await _rhythm(db, today);
  final lastSleep =
      await (db.select(db.sleepRecords)
            ..where((t) => t.totalSleepSeconds.isBiggerThanValue(0))
            ..orderBy([(t) => OrderingTerm.desc(t.date)])
            ..limit(1))
          .getSingleOrNull();
  final scored = lastSleep == null
      ? null
      : const ScoreCalculator().calculateSleep(
          SleepData(
            date: lastSleep.date,
            totalSleep: Duration(seconds: lastSleep.totalSleepSeconds),
            deepSleep: Duration(seconds: lastSleep.deepSleepSeconds),
            remSleep: Duration(seconds: lastSleep.remSleepSeconds),
            lightSleep: Duration(seconds: lastSleep.lightSleepSeconds),
            awakeSleep: Duration(seconds: lastSleep.awakeSleepSeconds),
            sleepScore: lastSleep.sleepScore,
            sleepNeedSeconds: lastSleep.sleepNeedSeconds,
          ),
          history: await db.getSleepBefore(lastSleep.date),
          orientation: await loadSleepOrientation(db, lastSleep),
        );
  final ecg =
      await (db.select(db.ecgRecordings)
            ..orderBy([(t) => OrderingTerm.desc(t.recordedAt)])
            ..limit(30))
          .get();

  final nights = [
    for (final s in sleepRows)
      if (s.totalSleepSeconds > 0)
        SleepNight(
          date: dayOf(s.date.toLocal()),
          total: Duration(seconds: s.totalSleepSeconds),
          deep: _seconds(s.deepSleepSeconds),
          rem: _seconds(s.remSleepSeconds),
          light: _seconds(s.lightSleepSeconds),
          awake: _seconds(s.awakeSleepSeconds),
          score: s.sleepScore,
        ),
  ];
  return HealthView(
    days: days,
    hrv: HealthMetric(
      series([for (final r in hrvRows) (r.date, r.hrvLastNight)]),
    ),
    restingHr: HealthMetric(
      series([
        for (final r in hrvRows) (r.date, r.restingHeartRate?.toDouble()),
      ]),
    ),
    sleepHours: HealthMetric(
      series([for (final n in nights) (n.date, n.total.inMinutes / 60)]),
    ),
    sleepScore: HealthMetric(
      series([for (final n in nights) (n.date, n.score)]),
    ),
    nights: nights.length > 14 ? nights.sublist(nights.length - 14) : nights,
    steps: HealthMetric(
      series([for (final w in wellness) (w.date, w.steps?.toDouble())]),
    ),
    weight: HealthMetric(
      series([for (final s in scale) (s.measuredAt, s.weight)]),
    ),
    bodyFat: HealthMetric(
      series([for (final s in scale) (s.measuredAt, s.bodyFat)]),
    ),
    bloodPressure: [
      for (final b in bp)
        if (b.avgSystolic > 0)
          BloodPressureDay(
            dayOf(b.date.toLocal()),
            b.avgSystolic,
            b.avgDiastolic,
            b.count,
          ),
      ...recorded,
    ]..sort((a, b) => a.date.compareTo(b.date)),
    energy: energy,
    composition: {
      for (final v in BodyValue.values)
        v: series([
          for (final s in scale)
            (
              s.measuredAt,
              switch (v) {
                BodyValue.bodyFat => s.bodyFat,
                BodyValue.bmi => s.bmi,
                BodyValue.bodyWater => s.bodyWater,
                BodyValue.muscleMass => s.muscleMass,
                BodyValue.boneMass => s.boneMass,
                BodyValue.leanBodyMass => s.leanBodyMass,
                BodyValue.visceralFat => s.visceralFat,
                BodyValue.protein => s.protein,
                BodyValue.bmr => s.bmr,
                BodyValue.bodyAge => s.bodyAge,
              },
            ),
        ]),
    },
    body: newestScale == null
        ? null
        : BodyComposition(
            at: newestScale.measuredAt.toLocal(),
            bmi: newestScale.bmi,
            bodyWater: newestScale.bodyWater,
            muscleMass: newestScale.muscleMass,
            boneMass: newestScale.boneMass,
            visceralFat: newestScale.visceralFat,
            protein: newestScale.protein,
            bodyAge: newestScale.bodyAge,
            bmr: newestScale.bmr,
            leanBodyMass: newestScale.leanBodyMass,
          ),
    rhythm: rhythm,
    sleepNeed: scored == null
        ? null
        : SleepNeed(
            date: dayOf(lastSleep!.date.toLocal()),
            slept: scored.duration,
            need: scored.need,
            score: scored.score,
            deepPercent: scored.deepPercent,
            needSource: scored.needSource,
            referenceNights: scored.referenceNights,
            orientation: scored.orientation,
          ),
    readiness: readiness,
    ecg: [
      for (final e in ecg)
        EcgItem(
          id: e.recordingId,
          recordedAt: e.recordedAt.toLocal(),
          kind: e.kind,
          duration: Duration(milliseconds: e.durationMs),
          device: e.deviceName,
          note: e.note,
        ),
    ],
  );
}

BloodPressureDay _bpDay(DateTime day, List<BpMeasurement> readings) =>
    BloodPressureDay(
      day,
      readings.fold<double>(0, (s, r) => s + r.systolic) / readings.length,
      readings.fold<double>(0, (s, r) => s + r.diastolic) / readings.length,
      readings.length,
    );

Duration? _seconds(int? s) => s == null || s <= 0 ? null : Duration(seconds: s);

/// The last 30 days of readings by hour of the day, and the night dip of
/// each day measured by day and by night ([buildBpSummaryFromRecords]).
Future<BloodPressureRhythm?> _rhythm(AppDatabase db, DateTime today) async {
  final rows =
      await (db.select(db.bpMeasurements)..where(
            (t) => t.measuredAt.isBiggerOrEqualValue(
              DateTime(today.year, today.month, today.day - 29),
            ),
          ))
          .get();
  final valid = [
    for (final r in rows)
      if (r.systolic > r.diastolic) r,
  ];
  if (valid.isEmpty) return null;
  final byHour = <int, List<BpMeasurement>>{};
  final byDay = <DateTime, List<BpMeasurement>>{};
  for (final r in valid) {
    final at = r.measuredAt.toLocal();
    (byHour[at.hour] ??= []).add(r);
    (byDay[dayOf(at)] ??= []).add(r);
  }
  final dips = [
    for (final MapEntry(key: day, value: readings) in byDay.entries)
      ?buildBpSummaryFromRecords(day, readings)?.nightDippingPercent,
  ];
  double mean(Iterable<num> v) =>
      v.fold<double>(0, (sum, x) => sum + x) / v.length;
  return BloodPressureRhythm(
    byHour: [
      for (final h in byHour.keys.toList()..sort())
        (
          h,
          mean(byHour[h]!.map((r) => r.systolic)),
          mean(byHour[h]!.map((r) => r.diastolic)),
        ),
    ],
    nightDip: dips.isEmpty ? null : mean(dips),
  );
}
