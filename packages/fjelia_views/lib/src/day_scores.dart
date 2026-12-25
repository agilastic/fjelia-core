// A day's scores as the phone's Status page shows them (sleep, energy,
// load), worked out the same on every device from the shared database.
import 'dart:convert';

import 'package:fjelia_core/models/garmin_data.dart';
import 'package:fjelia_core/models/scores.dart';
import 'package:fjelia_core/services/activity_decoder.dart';
import 'package:fjelia_core/services/score_calculator.dart';
import 'package:fjelia_core/services/sleep_stage_estimate.dart';
import 'package:fjelia_core/services/training_load.dart';
import 'package:fjelia_core/utils/days.dart';
import 'package:fjelia_data/database.dart' hide DailyBpSummary;
import 'package:fjelia_service_api/fjelia_service_api.dart' show DailyBpSummary;

import '../coach/sleep_orientation_reader.dart';
import 'blood_pressure_days.dart';

/// A night as the score calculator takes it: its stages from the stored
/// timeline, else estimated from the window, the stage totals and the
/// night's curves ([heartRates]: the night's heart rate from each source).
SleepData sleepFromRecord(
  SleepRecord r, {
  List<List<(DateTime, double)>> heartRates = const [],
  String? stageSource,
}) {
  final phases = <SleepPhase>[];
  final json = r.phasesJson;
  if (json != null) {
    try {
      for (final p in (jsonDecode(json) as List).cast<Map<String, dynamic>>()) {
        phases.add(
          SleepPhase(
            DateTime.parse(p['s'] as String).toLocal(),
            DateTime.parse(p['e'] as String).toLocal(),
            p['p'] as String,
          ),
        );
      }
    } catch (_) {}
  }
  final hrvCurve = _curve(r.nightCurvesJson, 'hrv');
  final stressCurve = _curve(r.nightCurvesJson, 'stress');
  var estimated = false;
  if (phases.isEmpty && r.sleepStart != null && r.sleepEnd != null) {
    phases.addAll(
      estimateSleepStages(
        start: r.sleepStart!,
        end: r.sleepEnd!,
        deep: Duration(seconds: r.deepSleepSeconds),
        light: Duration(seconds: r.lightSleepSeconds),
        rem: Duration(seconds: r.remSleepSeconds),
        awake: Duration(seconds: r.awakeSleepSeconds),
        hrv: hrvCurve,
        stress: stressCurve,
        heartRates: heartRates,
      ),
    );
    estimated = phases.isNotEmpty;
  }
  return SleepData(
    date: r.date,
    totalSleep: Duration(seconds: r.totalSleepSeconds),
    deepSleep: Duration(seconds: r.deepSleepSeconds),
    remSleep: Duration(seconds: r.remSleepSeconds),
    lightSleep: Duration(seconds: r.lightSleepSeconds),
    awakeSleep: Duration(seconds: r.awakeSleepSeconds),
    sleepScore: r.sleepScore,
    sleepStart: r.sleepStart,
    sleepEnd: r.sleepEnd,
    phases: phases,
    avgOvernightHrv: r.avgOvernightHrv,
    sleepNeedSeconds: r.sleepNeedSeconds,
    hrvCurve: hrvCurve,
    stressCurve: stressCurve,
    phasesEstimated: estimated,
    source: stageSource ?? r.source,
  );
}

List<(DateTime, double)> _curve(String? json, String key) {
  if (json == null) return const [];
  try {
    return [
      for (final p in ((jsonDecode(json) as Map)[key] as List? ?? const []))
        if (p is List && p.length == 2)
          (
            DateTime.fromMillisecondsSinceEpoch((p[0] as num).toInt()),
            (p[1] as num).toDouble(),
          ),
    ];
  } catch (_) {
    return const [];
  }
}

HrvData hrvFromRecord(HrvRecord r) => HrvData(
  date: r.date,
  lastNightAvg: r.hrvLastNight,
  weeklyAvg: r.hrvWeeklyAvg,
  restingHeartRate: r.restingHeartRate,
  spo2: r.spo2,
  respirationRate: r.respirationRate,
  skinTempDelta: r.skinTempDelta,
);

WellnessData wellnessFromRecord(WellnessRecord r) => WellnessData(
  date: r.date,
  steps: r.steps,
  activeCalories: r.activeCalories,
  totalCalories: r.totalCalories,
  averageStress: r.averageStress,
  bodyBatteryHighest: r.bodyBatteryHighest,
  bodyBatteryLowest: r.bodyBatteryLowest,
  floorsAscended: r.floorsAscended,
  intensityMinutes: r.intensityMinutes,
  fitnessAge: r.fitnessAge,
);

/// [date]'s scores: sleep (last night's, the night before while last night
/// has not come yet today), recovery, the day's load and blood pressure,
/// as the phone's Status page has them. [bp] in place of the day's stored
/// readings (the phone's, fresher); [hrv] in place of the stored night.
Future<DayScores> loadDayScores(
  AppDatabase db,
  DateTime date, {
  required int age,
  DailyBpSummary? bp,
  HrvRecord? hrv,
  DateTime? today,
}) async {
  final day = dayOf(date);
  final night = hrv ?? await db.getHrvForDate(day);
  var sleep = await db.getSleepForDate(day);
  final wellness = await db.getWellnessForDate(day);
  final activities = await db.activitiesWithoutSeries(
    from: day,
    before: DateTime(day.year, day.month, day.day + 1),
  );
  // Before last night's sleep has synced, the previous night.
  if (sleep == null && day == dayOf(today ?? DateTime.now())) {
    sleep = await db.getSleepForDate(day.subtract(const Duration(days: 1)));
  }
  final yesterday = await db.getScoreForDate(
    day.subtract(const Duration(days: 1)),
  );
  final sleepHistory = sleep == null
      ? const <SleepRecord>[]
      : await db.getSleepBefore(sleep.date);

  var scores = const ScoreCalculator().calculateAll(
    date: day,
    hrv: night == null ? null : hrvFromRecord(night),
    sleep: sleep == null ? null : sleepFromRecord(sleep),
    bp: bp ?? buildBpSummaryFromRecords(day, await db.getBpForDate(day)),
    wellness: wellness == null ? null : wellnessFromRecord(wellness),
    activities: activities.map(decodeActivityRecord).toList(),
    previousLoad: yesterday?.strainScore ?? 0.0,
    sleepHistory: sleepHistory,
    sleepOrientation: sleep == null
        ? null
        : await loadSleepOrientation(db, sleep),
    userAge: age,
  );

  final load = activities.fold<double>(0, (sum, a) => sum + effectiveLoad(a));
  // Stored values for days synced from other sources.
  final stored = await db.getScoreForDate(day);
  if (stored != null) {
    final storedStrain = (stored.strainScore ?? 0).clamp(0.0, 2000.0);
    return DayScores(
      date: day,
      recovery:
          scores.recovery ??
          (stored.recoveryScore == null
              ? null
              : RecoveryScore(
                  score: stored.recoveryScore,
                  recommendation: stored.recommendation ?? 'rest',
                )),
      sleep:
          scores.sleep ??
          (stored.sleepScore == null
              ? null
              : SleepScore(
                  score: stored.sleepScore!,
                  duration: Duration.zero,
                  need: const Duration(hours: 8),
                  deepPercent: 0,
                  remPercent: 0,
                  efficiency: 0,
                )),
      strain: StrainScore(
        score: activities.isNotEmpty ? load : storedStrain,
        zones: scores.strain.zones,
      ),
      bloodPressure: scores.bloodPressure,
    );
  }
  scores = DayScores(
    date: scores.date,
    recovery: scores.recovery,
    sleep: scores.sleep,
    strain: StrainScore(score: load, zones: scores.strain.zones),
    bloodPressure: scores.bloodPressure,
  );
  return scores;
}
