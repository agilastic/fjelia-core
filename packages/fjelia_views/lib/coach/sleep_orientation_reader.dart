import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:fjelia_core/services/sleep_orientation.dart';
import 'package:fjelia_core/services/training_load.dart';
import 'package:fjelia_data/database.dart';

/// A read-only deterministic replay: no stored target can be updated repeatedly
/// by opening a view. Current-night outcomes never enter its prior prediction.
Future<SleepOrientation> loadSleepOrientation(
  AppDatabase db,
  SleepRecord night,
) async {
  final day = DateTime(night.date.year, night.date.month, night.date.day);
  final since = DateTime(day.year, day.month, day.day - 84);
  final cutoff = night.sleepStart ?? day;
  final rows = await db.getSleepBefore(day, days: 84);
  final hrv =
      await (db.select(db.hrvRecords)..where(
            (t) =>
                t.date.isBiggerOrEqualValue(since) &
                t.date.isSmallerThanValue(day),
          ))
          .get();
  final wellness =
      await (db.select(db.wellnessRecords)..where(
            (t) =>
                t.date.isBiggerOrEqualValue(since) &
                t.date.isSmallerThanValue(day),
          ))
          .get();
  // Type, start and length alone: no samples or routes unpacked.
  final activities = await db.activitiesWithoutSeries(
    from: since,
    before: cutoff,
  );
  DateTime key(DateTime d) => DateTime(d.year, d.month, d.day);
  final physiology = {for (final p in hrv) key(p.date): p};
  final daily = {for (final w in wellness) key(w.date): w};
  final completed = activities
      .where(
        (a) =>
            a.durationSeconds > 0 &&
            a.durationSeconds <= 12 * 3600 &&
            !a.startDate
                .add(Duration(seconds: a.durationSeconds))
                .isAfter(cutoff),
      )
      .toList();
  final awake = [
    for (final a in completed)
      if (!const {'sleep', 'nap'}.contains(a.type.toLowerCase()))
        SleepWakeSpan(
          a.startDate,
          a.startDate.add(Duration(seconds: a.durationSeconds)),
          SleepWakeState.awake,
        ),
  ];
  final origins =
      await (db.select(db.summaryMetricOrigins)..where(
            (t) =>
                t.summaryTable.isIn(['hrv_records', 'sleep_records']) &
                t.date.isBiggerOrEqualValue(since) &
                t.date.isSmallerThanValue(
                  DateTime(day.year, day.month, day.day + 1),
                ),
          ))
          .get();
  // Indexed once by table and day: looked up for every night, a scan of
  // all origins took half a second on the phone's UI isolate.
  final originsByDay = <(String, DateTime), Map<String, SummaryMetricOrigin>>{};
  for (final o in origins) {
    (originsByDay[(o.summaryTable, key(o.date))] ??= {})[o.metric] = o;
  }
  Map<String, SummaryMetricOrigin> originsFor(String table, DateTime date) => {
    ...?originsByDay[(table, key(date))],
  };
  final nights = <SleepModelNight>[];
  String? origin(
    Map<String, SummaryMetricOrigin> origins,
    String metric,
    String? fallback,
  ) => origins[metric]?.source ?? fallback;
  for (final r in rows) {
    final p = physiology[key(r.date)];
    final hrvOrigins = p == null
        ? <String, SummaryMetricOrigin>{}
        : originsFor('hrv_records', p.date);
    final sleepOrigins = originsFor('sleep_records', r.date);
    final start = r.sleepStart;
    final before = start?.subtract(const Duration(hours: 24));
    final loads = before == null
        ? null
        : completed.where(
            (a) =>
                !a.startDate.isBefore(before) &&
                !a.startDate
                    .add(Duration(seconds: a.durationSeconds))
                    .isAfter(start!),
          );
    // Missing activity rows do not establish a rest day or zero training load.
    final load = loads == null || loads.isEmpty
        ? null
        : loads.fold<double>(0, (v, a) => v + effectiveLoad(a));
    nights.add(
      SleepModelNight(
        date: r.date,
        totalSleepSeconds: r.totalSleepSeconds,
        sleepStart: r.sleepStart,
        sleepEnd: r.sleepEnd,
        source: origin(sleepOrigins, 'total_sleep_seconds', r.source),
        timelineSource: origin(sleepOrigins, 'phases_json', r.source),
        spans: [
          if (r.sleepStart != null && r.sleepEnd != null)
            for (final span in decodeSleepWakeSpans(r.phasesJson))
              if (span.end.isAfter(r.sleepStart!) &&
                  span.start.isBefore(r.sleepEnd!))
                SleepWakeSpan(
                  span.start.isBefore(r.sleepStart!)
                      ? r.sleepStart!
                      : span.start,
                  span.end.isAfter(r.sleepEnd!) ? r.sleepEnd! : span.end,
                  span.state,
                ),
        ],
        physiology: SleepPhysiology(
          hrv: p?.hrvLastNight ?? r.avgOvernightHrv,
          restingHr: p?.restingHeartRate?.toDouble(),
          respiration: p?.respirationRate,
          temperature: p?.skinTempDelta,
          // All-day stress for the cutoff calendar date can contain later observations.
          stress: key(r.date).isBefore(key(cutoff))
              ? p?.stressLevel ?? daily[key(r.date)]?.averageStress
              : null,
          trainingLoad: load,
          source: origin(hrvOrigins, 'resting_heart_rate', p?.source),
          hrvSource: p?.hrvLastNight != null
              ? origin(hrvOrigins, 'hrv_last_night', p?.source)
              : origin(sleepOrigins, 'avg_overnight_hrv', r.source),
          respirationSource: origin(hrvOrigins, 'respiration_rate', p?.source),
          temperatureSource: origin(hrvOrigins, 'skin_temp_delta', p?.source),
          stressSource: p?.stressLevel != null
              ? origin(hrvOrigins, 'stress_level', p?.source)
              : daily[key(r.date)]?.source,
        ),
      ),
    );
  }
  return SleepOrientationModel.evaluate(
    date: day,
    bedtime: night.sleepStart,
    nights: nights,
    awakeEvidence: awake,
    sleepSource: origin(
      originsFor('sleep_records', night.date),
      'total_sleep_seconds',
      night.source,
    ),
    timelineSource: origin(
      originsFor('sleep_records', night.date),
      'phases_json',
      night.source,
    ),
    deviceSource: origin(
      originsFor('sleep_records', night.date),
      'sleep_need_seconds',
      night.source,
    ),
  );
}

/// Only classified phases saved by the source are used. Synthetic stage layouts
/// reconstructed from duration totals by a presentation helper are not evidence.
List<SleepWakeSpan> decodeSleepWakeSpans(String? json) {
  if (json == null) return const [];
  final result = <SleepWakeSpan>[];
  try {
    final decoded = jsonDecode(json);
    if (decoded is! List) return const [];
    for (final entry in decoded) {
      if (entry is! Map || entry['s'] is! String || entry['e'] is! String) {
        continue;
      }
      final start = DateTime.tryParse(entry['s'] as String);
      final end = DateTime.tryParse(entry['e'] as String);
      if (start == null || end == null || !end.isAfter(start)) continue;
      final state = switch (entry['p']?.toString().toLowerCase()) {
        'awake' || 'wake' => SleepWakeState.awake,
        'deep' ||
        'light' ||
        'rem' ||
        'asleep' ||
        'n1' ||
        'n2' ||
        'n3' => SleepWakeState.asleep,
        _ => SleepWakeState.unknown,
      };
      result.add(SleepWakeSpan(start, end, state));
    }
  } on FormatException {
    return const [];
  }
  return result;
}
