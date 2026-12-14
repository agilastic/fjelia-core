import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  final today = DateTime(2026, 12, 14, 18);
  ActivityItem a(String name, String sport, DateTime start, int minutes) =>
      ActivityItem(
        id: name,
        name: name,
        sport: sport,
        start: start,
        duration: Duration(minutes: minutes),
        load: 10,
      );
  final morning = a('Morning Run', 'running', DateTime(2026, 12, 13, 7), 45);
  final ride = a('Long Ride', 'road_biking', DateTime(2026, 11, 1, 9), 180);
  final swim = a('Pool', 'lap_swimming', DateTime(2025, 6, 2, 18), 25);

  test('a search finds the name or the sport, any case', () {
    const f = ActivityListFilter(query: 'RUN');
    expect([morning, ride, swim].where((x) => f.matches(x, today)), [morning]);
    const bike = ActivityListFilter(query: 'road biking');
    expect([morning, ride, swim].where((x) => bike.matches(x, today)), [ride]);
  });

  test('periods count back from today; this and last year by calendar', () {
    bool keeps(ActivityPeriod p, ActivityItem x) =>
        ActivityListFilter(period: p).matches(x, today);
    expect(keeps(ActivityPeriod.week, morning), isTrue);
    expect(keeps(ActivityPeriod.week, ride), isFalse);
    expect(keeps(ActivityPeriod.quarter, ride), isTrue);
    expect(keeps(ActivityPeriod.thisYear, swim), isFalse);
    expect(keeps(ActivityPeriod.lastYear, swim), isTrue);
  });

  test('lengths: under half an hour, to an hour, to two, longer', () {
    bool keeps(ActivityLength l, ActivityItem x) =>
        ActivityListFilter(length: l).matches(x, today);
    expect(keeps(ActivityLength.short, swim), isTrue);
    expect(keeps(ActivityLength.hour, morning), isTrue);
    expect(keeps(ActivityLength.veryLong, ride), isTrue);
    expect(keeps(ActivityLength.long, ride), isFalse);
    expect(const ActivityListFilter().isEmpty, isTrue);
  });
}
