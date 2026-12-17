import 'dart:math' as math;

// Thinning and merging of vital signs, which every device does to its own
// copy the same way: nothing it removes is sent as a deletion.
import 'package:drift/drift.dart';
import 'package:fjelia_core/services/bp_hourly.dart'
    show bpHourlyAfterDays, isBpReference;
import 'package:fjelia_core/models/heart_rate.dart' show TimedHeartRate;
import 'package:fjelia_core/services/data_providers.dart' show bpSourceOfType;
import 'package:fjelia_core/services/heart_rate_thinning.dart'
    show thinHeartRate;
import 'package:fjelia_core/utils/log.dart';

import 'database.dart';
import 'sync.dart';

/// How long heart-rate samples and blood pressure readings stay as recorded.
/// Two days, because Hilo uploads and platform syncs often arrive a day late.
const vitalsRawDays = 2;

/// Older data keeps one value per window of this length: 96 a day.
const vitalsBucket = Duration(minutes: 15);

/// Within one window, the reading to keep first: a cuff or manual reading, then
/// one from a Hilo report (the readings Hilo confirmed), then a stream reading.
int _rank(String type) => isBpReference(type)
    ? 0
    : type == 'REPORT'
    ? 1
    : 2;

int _bucketOf(DateTime t) =>
    t.toUtc().millisecondsSinceEpoch ~/ vitalsBucket.inMilliseconds;

/// Estimates worked out from a pulse wave: each its own series.
const _estimateTypes = {'OFFLINE', 'OWNOOP'};

/// The ids of the blood pressure readings to keep: every cuff and manual
/// reading, and per window the highest-ranked one, closest to the middle of
/// the window. A real reading is kept, never an average: in Apple Health and
/// in the charts it stays a value that was actually measured. Offline
/// estimates are thinned on their own, so that neither they nor the
/// bracelet's readings, their reference, push the other out; so are the
/// Ownoop strap's. Each device is thinned on its own: one device's reading
/// never pushes out another's.
Set<int> bpToKeep(Iterable<BpMeasurement> rows) {
  final keep = <int>{};
  final best = <(int, String), BpMeasurement>{};
  final half = vitalsBucket.inMilliseconds ~/ 2;
  int offset(BpMeasurement r) {
    final ms = r.measuredAt.toUtc().millisecondsSinceEpoch;
    return (ms % vitalsBucket.inMilliseconds - half).abs();
  }

  for (final r in rows) {
    if (isBpReference(r.measurementType)) {
      keep.add(r.id);
      continue;
    }
    final b = (
      _bucketOf(r.measuredAt),
      _estimateTypes.contains(r.measurementType)
          ? r.measurementType
          : bpSourceOfType(r.measurementType),
    );
    final cur = best[b];
    if (cur == null) {
      best[b] = r;
      continue;
    }
    final byRank = _rank(
      r.measurementType,
    ).compareTo(_rank(cur.measurementType));
    if (byRank < 0 ||
        (byRank == 0 &&
            (offset(r) < offset(cur) ||
                (offset(r) == offset(cur) && _before(r, cur))))) {
      best[b] = r;
    }
  }
  return keep..addAll(best.values.map((r) => r.id));
}

/// The readings for Apple Health: the same choice as the stored data, so the
/// Health app holds at most one reading per window, also for today. Offline
/// and Ownoop estimates stay in the app: they are no measurement.
List<BpMeasurement> bpForExport(List<BpMeasurement> rows) {
  final keep = bpToKeep(rows);
  return [
    for (final r in rows)
      if (keep.contains(r.id) && !_estimateTypes.contains(r.measurementType)) r,
  ];
}

/// Which of two readings equally good comes first: by time, then by value,
/// never by the local row id, so every device keeps the same one.
bool _before(BpMeasurement a, BpMeasurement b) {
  final t = a.measuredAt.compareTo(b.measuredAt);
  if (t != 0) return t < 0;
  if (a.systolic != b.systolic) return a.systolic < b.systolic;
  return a.diastolic < b.diastolic;
}

/// Heart rate per source and window, as the mean of its samples, stamped at
/// the start of the window. A heart rate trend loses nothing by averaging;
/// workouts keep their own samples.
List<HeartRateSamplesCompanion> hrAverages(Iterable<HeartRateSample> rows) {
  final sums = <(String, int), (double, int)>{};
  for (final r in rows) {
    final k = (r.source, _bucketOf(r.measuredAt));
    final (sum, n) = sums[k] ?? (0.0, 0);
    sums[k] = (sum + r.bpm, n + 1);
  }
  return [
    for (final e in sums.entries)
      HeartRateSamplesCompanion.insert(
        source: e.key.$1,
        measuredAt: DateTime.fromMillisecondsSinceEpoch(
          e.key.$2 * vitalsBucket.inMilliseconds,
          isUtc: true,
        ).toLocal(),
        bpm: e.value.$1 / e.value.$2,
      ),
  ];
}

/// Thins heart-rate samples and blood pressure readings older than
/// [vitalsRawDays]. Runs again safely: a day already thinned is skipped, and
/// data that arrives late (a Hilo upload, a report import) is sorted in on the
/// next run.
class VitalsRetentionService {
  VitalsRetentionService(this.db, {DateTime Function()? now})
    : now = now ?? DateTime.now;
  final AppDatabase db;
  final DateTime Function() now;

  /// Everything before this stays thinned: the start of the day before
  /// yesterday, so today and yesterday stay as recorded.
  DateTime get cutoff {
    final n = now();
    return DateTime(n.year, n.month, n.day - (vitalsRawDays - 1));
  }

  /// Removes copies of one reading (same minute, same values), keeping the
  /// best-ranked one. Copies were left by syncs that ran at the same time.
  Future<int> removeBpDuplicates() async {
    final rows = await db
        .customSelect(
          'SELECT id FROM ('
          'SELECT id, ROW_NUMBER() OVER ('
          'PARTITION BY measured_at / 60, systolic, diastolic '
          "ORDER BY CASE WHEN measurement_type IN ('CUFF', 'MANUAL') THEN 0 "
          "WHEN measurement_type = 'REPORT' THEN 1 ELSE 2 END, id"
          ') AS n FROM bp_measurements'
          ') WHERE n > 1',
          readsFrom: {db.bpMeasurements},
        )
        .get();
    return _deleteBp([for (final r in rows) r.read<int>('id')]);
  }

  /// Removes readings here only: thinning is not sent as deletions, every
  /// device thins its own copy.
  Future<int> _deleteBp(List<int> ids) =>
      db.removeQuietly('bp_measurements', ids);

  Future<({int bpRemoved, int hrRemoved})> run() async {
    final until = cutoff;
    var bpRemoved = await removeBpDuplicates();
    var hrRemoved = await tidyRecentHr();
    for (final day in await _denseDays(until)) {
      final end = DateTime(day.year, day.month, day.day + 1);
      final stop = end.isAfter(until) ? until : end;
      bpRemoved += await _thinBp(day, stop);
      hrRemoved += await _thinHr(day, stop);
    }
    // Older still: one weighted mean per device and hour (fjelia-core);
    // the paired devices get it with the next sync.
    final n = now();
    bpRemoved += await db.mergeBpHours(
      before: DateTime(n.year, n.month, n.day - bpHourlyAfterDays),
    );
    // Cached weather older than a month that no workout needs.
    final weather = await db.forgetWeatherSnapshots(
      before: DateTime(n.year, n.month, n.day - 30),
    );
    if (weather > 0) log('[Retention] weather -$weather');
    // Deletions every paired device and the relay have: the log forgets
    // them (each merge above leaves one per reading).
    final deletions = await db.forgetDeliveredDeletions();
    if (deletions > 0) log('[Retention] sync log deletions -$deletions');
    // The space of what went back to the disk, when there is much of it.
    final freed = await db.compactIfWasteful();
    if (freed > 0) log('[Retention] compacted ${freed >> 20} MB');
    if (bpRemoved + hrRemoved > 0) {
      log(
        '[Retention] thinned before $until: '
        'bp -$bpRemoved, hr -$hrRemoved',
      );
    }
    return (bpRemoved: bpRemoved, hrRemoved: hrRemoved);
  }

  /// Local days before [until] that hold more than one reading per window
  /// somewhere: only those need work.
  Future<List<DateTime>> _denseDays(DateTime until) async {
    final limit = until.toUtc().millisecondsSinceEpoch ~/ 1000;
    final bucket = vitalsBucket.inSeconds;
    Future<Set<int>> busy(String table, String key) async {
      final rows = await db
          .customSelect(
            'SELECT DISTINCT measured_at / 86400 AS d FROM ('
            'SELECT measured_at, $key, COUNT(*) AS n FROM $table '
            'WHERE measured_at < ? GROUP BY $key, measured_at / $bucket'
            ') WHERE n > 1',
            variables: [Variable.withInt(limit)],
            readsFrom: {db.bpMeasurements, db.heartRateSamples},
          )
          .get();
      return {for (final r in rows) r.read<int>('d')};
    }

    final utcDays = {
      ...await busy('bp_measurements', "'bp'"),
      ...await busy('heart_rate_samples', 'source'),
    };
    // A UTC day touches at most two local days; thinning a local day twice
    // costs nothing.
    final local = <DateTime>{};
    for (final d in utcDays) {
      for (final ms in [d * 86400000, d * 86400000 + 86399999]) {
        final t = DateTime.fromMillisecondsSinceEpoch(ms);
        final day = DateTime(t.year, t.month, t.day);
        if (day.isBefore(until)) local.add(day);
      }
    }
    return local.toList()..sort();
  }

  /// An hour of a source with more values than this was stored before
  /// heart rate was thinned on saving (16 Dec 2026), or by an older app.
  static const denseHour = 600;

  /// Today's and yesterday's heart rate as it is stored from now on
  /// ([thinHeartRate]): a value when it changed by 3 bpm or 5 minutes
  /// passed, every value within an activity. Only sources that have a
  /// dense hour are read; a second run finds none and does nothing.
  Future<int> tidyRecentHr() async {
    final from = cutoff, to = now();
    final dense = await db
        .customSelect(
          'SELECT DISTINCT source FROM ('
          'SELECT source, COUNT(*) AS n FROM heart_rate_samples '
          'WHERE measured_at >= ? AND measured_at < ? '
          'GROUP BY source, measured_at / 3600'
          ') WHERE n > ?',
          variables: [
            Variable.withInt(from.toUtc().millisecondsSinceEpoch ~/ 1000),
            Variable.withInt(to.toUtc().millisecondsSinceEpoch ~/ 1000),
            Variable.withInt(denseHour),
          ],
          readsFrom: {db.heartRateSamples},
        )
        .get();
    if (dense.isEmpty) return 0;
    final activities = await db.activityWindows(from, to);
    var removed = 0;
    for (final source in [for (final r in dense) r.read<String>('source')]) {
      final rows =
          await (db.select(db.heartRateSamples)..where(
                (t) =>
                    t.source.equals(source) &
                    t.measuredAt.isBiggerOrEqualValue(from) &
                    t.measuredAt.isSmallerThanValue(to),
              ))
              .get();
      final before =
          await (db.select(db.heartRateSamples)
                ..where(
                  (t) =>
                      t.source.equals(source) &
                      t.measuredAt.isSmallerThanValue(from),
                )
                ..orderBy([(t) => OrderingTerm.desc(t.measuredAt)])
                ..limit(1))
              .getSingleOrNull();
      final kept = {
        for (final s in thinHeartRate(
          [for (final r in rows) TimedHeartRate(r.measuredAt, r.bpm, source)],
          last: before == null
              ? null
              : TimedHeartRate(before.measuredAt, before.bpm, source),
          keepAll: activities,
        ))
          s.timestamp,
      };
      final drop = [
        for (final r in rows)
          if (!kept.contains(r.measuredAt)) r.measuredAt,
      ];
      // Heart rate stays on this device (never synced): plain deletes.
      for (var i = 0; i < drop.length; i += 500) {
        final part = drop.sublist(i, math.min(i + 500, drop.length));
        await (db.delete(db.heartRateSamples)
              ..where((t) => t.source.equals(source) & t.measuredAt.isIn(part)))
            .go();
      }
      removed += drop.length;
    }
    if (removed > 0) log('[Retention] recent heart rate thinned: -$removed');
    return removed;
  }

  Future<int> _thinBp(DateTime from, DateTime to) async {
    final rows = await db.getBpInRange(from, to);
    final keep = bpToKeep(rows);
    final drop = [
      for (final r in rows)
        if (!keep.contains(r.id)) r.id,
    ];
    return _deleteBp(drop);
  }

  Future<int> _thinHr(DateTime from, DateTime to) async {
    final rows = await db.getHeartRateSamples(from, to);
    final averaged = hrAverages(rows);
    if (averaged.length >= rows.length) return 0;
    await db.transaction(() async {
      await (db.delete(db.heartRateSamples)..where(
            (t) =>
                t.measuredAt.isBiggerOrEqualValue(from) &
                t.measuredAt.isSmallerThanValue(to),
          ))
          .go();
      await db.batch((b) => b.insertAll(db.heartRateSamples, averaged));
    });
    return rows.length - averaged.length;
  }
}
