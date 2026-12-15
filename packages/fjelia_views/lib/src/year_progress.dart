import 'package:drift/drift.dart';
import 'package:fjelia_core/services/activity_kind.dart';
import 'package:fjelia_data/database.dart';

import 'activities.dart' show SportFilter;

/// What a year progression adds up.
enum ProgressMetric { distance, time, elevation, activities }

/// One year added up day by day, as Elevate's year progressions show it:
/// [totals] holds the running total on each day of the year (index 0 is
/// 1 January), up to today for the current year.
class YearProgress {
  const YearProgress(this.year, this.totals);
  final int year;
  final List<double> totals;

  double get total => totals.isEmpty ? 0 : totals.last;

  /// The total on the same day of the year as [day], for comparing a year
  /// so far with the years before.
  double onDayOf(DateTime day) {
    if (totals.isEmpty) return 0;
    final i = day.difference(DateTime(day.year)).inDays;
    return totals[i.clamp(0, totals.length - 1)];
  }
}

/// The last [years] years of [metric] in [sport] up to [now], or every year
/// from [from]'s on, the latest last. Distance in km, time in hours,
/// elevation in m.
Future<List<YearProgress>> loadYearProgress(
  AppDatabase db, {
  ProgressMetric metric = ProgressMetric.distance,
  SportFilter sport = SportFilter.all,
  int years = 5,
  DateTime? now,
  DateTime? from,
}) async {
  final today = now ?? DateTime.now();
  final first = from?.year ?? today.year - years + 1;
  final a = db.activityRecords;
  final rows =
      await (db.select(a)..where(
            (t) =>
                t.startDate.isBiggerOrEqualValue(DateTime(first)) &
                t.startDate.isSmallerThanValue(
                  DateTime(today.year, today.month, today.day + 1),
                ),
          ))
          .get();
  final daily = <int, Map<int, double>>{};
  for (final r in rows) {
    if (!sport.matches(activityKind(r.type))) continue;
    final start = r.startDate.toLocal();
    final v = switch (metric) {
      ProgressMetric.distance => (r.distanceMeters ?? 0) / 1000,
      ProgressMetric.time => r.durationSeconds / 3600,
      ProgressMetric.elevation => r.totalElevation ?? 0,
      ProgressMetric.activities => 1.0,
    };
    final day = start.difference(DateTime(start.year)).inDays;
    final y = daily[start.year] ??= {};
    y[day] = (y[day] ?? 0) + v;
  }
  return [
    for (var year = first; year <= today.year; year++)
      if (daily.containsKey(year) || year == today.year)
        () {
          final days = year == today.year
              ? today.difference(DateTime(year)).inDays + 1
              : DateTime(year + 1).difference(DateTime(year)).inDays;
          var sum = 0.0;
          return YearProgress(year, [
            for (var d = 0; d < days; d++) sum += daily[year]?[d] ?? 0,
          ]);
        }(),
  ];
}
