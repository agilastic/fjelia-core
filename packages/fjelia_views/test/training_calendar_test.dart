import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  ActivityItem act(DateTime start, int minutes) => ActivityItem(
    id: '$start',
    name: 'Run',
    sport: 'running',
    start: start,
    duration: Duration(minutes: minutes),
    load: minutes.toDouble(),
  );

  test('a square a day: time, load, level by quarters, the longest run', () {
    final from = DateTime(2026, 11, 30), to = DateTime(2026, 12, 13);
    final c = trainingCalendarOf(
      [
        act(DateTime(2026, 12, 1, 7), 30),
        act(DateTime(2026, 12, 1, 18), 30),
        act(DateTime(2026, 12, 2, 7), 20),
        act(DateTime(2026, 12, 3, 7), 90),
        act(DateTime(2026, 12, 7, 7), 45),
        // Outside: not counted.
        act(DateTime(2026, 11, 1, 7), 60),
      ],
      from: from,
      to: to,
    );
    expect(c.days, hasLength(14));
    expect(c.days.first.day, from);
    final dec1 = c.days[1];
    expect(
      (dec1.time, dec1.count, dec1.load),
      (const Duration(minutes: 60), 2, 60.0),
    );
    expect(c.activeDays, 4);
    expect(c.total, const Duration(minutes: 215));
    expect(c.longestStreak, 3);
    // 20 < 45 < 60 < 90 minutes: one level each, none for a rest day.
    expect([for (final d in c.days.take(4)) d.level], [0, 3, 1, 4]);
    expect(c.days[7].level, 2);
  });
}
