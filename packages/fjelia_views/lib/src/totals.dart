import 'package:drift/drift.dart';
import 'package:fjelia_core/services/activity_kind.dart';
import 'package:fjelia_core/utils/week.dart';
import 'package:fjelia_data/database.dart';

import 'activities.dart' show SportFilter;

/// How totals are grouped.
enum TotalsBy { week, month, year }

/// What was done in one period.
class PeriodTotals {
  const PeriodTotals({
    required this.start,
    this.activities = 0,
    this.seconds = 0,
    this.meters = 0,
    this.elevation = 0,
    this.load = 0,
  });
  final DateTime start;
  final int activities;
  final double seconds, meters, elevation, load;

  PeriodTotals operator +(ActivityRecord r) => PeriodTotals(
    start: start,
    activities: activities + 1,
    seconds: seconds + r.durationSeconds,
    meters: meters + (r.distanceMeters ?? 0),
    elevation: elevation + (r.totalElevation ?? 0),
    load: load + (r.trainingLoad ?? 0),
  );
}

DateTime _startOf(DateTime d, TotalsBy by, bool mondayFirst) => switch (by) {
  TotalsBy.week => weekStartOf(d, mondayFirst: mondayFirst),
  TotalsBy.month => DateTime(d.year, d.month),
  TotalsBy.year => DateTime(d.year),
};

DateTime _before(DateTime start, TotalsBy by) => switch (by) {
  TotalsBy.week => DateTime(start.year, start.month, start.day - 7),
  TotalsBy.month => DateTime(start.year, start.month - 1),
  TotalsBy.year => DateTime(start.year - 1),
};

/// The last [count] weeks, months or years of [sport] up to [now], or
/// every one from [from] on and the one before it, newest first, each with its totals; periods
/// without training are there with zeros, so a row compares with the one
/// below it.
Future<List<PeriodTotals>> loadTotals(
  AppDatabase db, {
  TotalsBy by = TotalsBy.week,
  SportFilter sport = SportFilter.all,
  int count = 12,
  bool mondayFirst = true,
  DateTime? now,
  DateTime? from,
}) async {
  final today = now ?? DateTime.now();
  var start = _startOf(today, by, mondayFirst);
  final starts = <DateTime>[start];
  // From [from] on, every period of it and the one before, to compare the
  // first with; else the last [count].
  final first = from == null ? null : _startOf(from, by, mondayFirst);
  for (var i = 1; first == null ? i < count : true; i++) {
    final before = _before(start, by);
    starts.add(start = before);
    if (first != null && before.isBefore(first)) break;
  }
  final totals = {for (final s in starts) s: PeriodTotals(start: s)};
  final rows = await (db.select(
    db.activityRecords,
  )..where((t) => t.startDate.isBiggerOrEqualValue(starts.last))).get();
  for (final r in rows) {
    if (!sport.matches(activityKind(r.type))) continue;
    final s = _startOf(r.startDate.toLocal(), by, mondayFirst);
    if (totals[s] case final t?) totals[s] = t + r;
  }
  return [for (final s in starts) totals[s]!];
}
