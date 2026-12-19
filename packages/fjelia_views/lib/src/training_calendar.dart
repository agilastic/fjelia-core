// A year of training days at a glance, a square a day as on GitHub.
import 'package:fjelia_core/utils/days.dart';
import 'package:fjelia_data/database.dart';

import 'activities.dart';

/// One day of [TrainingCalendar]: its training time, load and activities,
/// and its [level] from 0 (none) to 4 (among the quarter of most time).
typedef TrainingDay = ({
  DateTime day,
  Duration time,
  double load,
  int count,
  int level,
});

/// [weeks] whole weeks of days, Monday first, ending with the week of the
/// last day; the days with training, the time in all, and the longest run
/// of days in a row with training.
class TrainingCalendar {
  const TrainingCalendar({
    required this.days,
    required this.activeDays,
    required this.total,
    required this.longestStreak,
  });
  final List<TrainingDay> days;
  final int activeDays;
  final Duration total;
  final int longestStreak;
}

/// The days of [items] from [from] to [to] (whole days), each placed by its
/// training time among the days with any: levels 1 to 4 by quarters.
TrainingCalendar trainingCalendarOf(
  List<ActivityItem> items, {
  required DateTime from,
  required DateTime to,
}) {
  final first = dayOf(from), last = dayOf(to);
  final time = <DateTime, Duration>{};
  final load = <DateTime, double>{};
  final count = <DateTime, int>{};
  for (final a in items) {
    final d = dayOf(a.start);
    if (d.isBefore(first) || d.isAfter(last)) continue;
    time[d] = (time[d] ?? Duration.zero) + a.duration;
    load[d] = (load[d] ?? 0) + a.load;
    count[d] = (count[d] ?? 0) + 1;
  }
  final sorted = time.values.toList()..sort();
  int level(Duration? t) {
    if (t == null || t == Duration.zero || sorted.isEmpty) return 0;
    var below = 0;
    while (below < sorted.length && sorted[below] < t) {
      below++;
    }
    return 1 + (below * 4 ~/ sorted.length).clamp(0, 3);
  }

  final days = <TrainingDay>[];
  var streak = 0, longest = 0;
  for (
    var d = first;
    !d.isAfter(last);
    d = DateTime(d.year, d.month, d.day + 1)
  ) {
    final t = time[d];
    days.add((
      day: d,
      time: t ?? Duration.zero,
      load: load[d] ?? 0,
      count: count[d] ?? 0,
      level: level(t),
    ));
    streak = t == null ? 0 : streak + 1;
    if (streak > longest) longest = streak;
  }
  return TrainingCalendar(
    days: days,
    activeDays: time.length,
    total: time.values.fold(Duration.zero, (a, b) => a + b),
    longestStreak: longest,
  );
}

/// The last [weeks] whole weeks up to [today] (Monday first), or every
/// week from [from]'s on, for the sports [filter] keeps.
Future<TrainingCalendar> loadTrainingCalendar(
  AppDatabase db, {
  DateTime? today,
  DateTime? from,
  int weeks = 53,
  SportFilter filter = SportFilter.all,
}) async {
  final now = dayOf(today ?? DateTime.now());
  final monday = DateTime(now.year, now.month, now.day - (now.weekday - 1));
  if (from != null) {
    final f = dayOf(from);
    final first = DateTime(f.year, f.month, f.day - (f.weekday - 1));
    weeks =
        (DateTime.utc(monday.year, monday.month, monday.day)
                        .difference(
                          DateTime.utc(first.year, first.month, first.day),
                        )
                        .inDays ~/
                    7 +
                1)
            .clamp(1, 1000);
  }
  final first = DateTime(
    monday.year,
    monday.month,
    monday.day - 7 * (weeks - 1),
  );
  final last = DateTime(monday.year, monday.month, monday.day + 6);
  return trainingCalendarOf(
    [
      for (final a in await readActivityItems(
        db,
        since: first,
        before: DateTime(last.year, last.month, last.day + 1),
      ))
        if (filter.matches(a.kind)) a,
    ],
    from: first,
    to: last,
  );
}
