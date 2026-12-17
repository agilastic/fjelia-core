import 'package:fjelia_core/models/week_progress.dart';
import 'package:test/test.dart';

/// The numbers behind the week's sentence, worded by each app in its
/// language (17 Dec 2026: the phone showed it in English only).
void main() {
  final monday = DateTime(2026, 12, 14);
  test('a week running: day, total so far, change against the same days', () {
    final s = weeklyLoadSummary(
      weekNumber: 51,
      current: 240.4,
      previousComparable: 200,
      progress: WeekProgress(weekStart: monday, now: DateTime(2026, 12, 17, 9)),
    );
    expect((s.weekNumber, s.inProgress, s.daysElapsed), (51, true, 4));
    expect((s.current, s.changePercent, s.aboutSame, s.nothingYet),
        (240, 20, false, false));
  });

  test('nothing yet; no comparison; about the same', () {
    final running = WeekProgress(weekStart: monday, now: DateTime(2026, 12, 15));
    expect(
      weeklyLoadSummary(weekNumber: 51, current: 0, previousComparable: 50,
          progress: running).nothingYet,
      isTrue,
    );
    expect(
      weeklyLoadSummary(weekNumber: 51, current: 80, previousComparable: 0,
          progress: running).changePercent,
      isNull,
    );
    expect(
      weeklyLoadSummary(weekNumber: 51, current: 101, previousComparable: 100,
          progress: running).aboutSame,
      isTrue,
    );
  });
}
