import 'dart:convert';

import 'package:fjelia_core/models/activity_location.dart';
import 'package:fjelia_core/models/plan_views.dart';
import 'package:fjelia_core/services/live/live_tracking.dart';
import 'package:test/test.dart';

const metresPerDegree = 111195.0;

ActivityLocation fix(
  DateTime at,
  double northM, {
  double eastM = 0,
  double? speed,
}) => ActivityLocation(
  at: at,
  latitude: 52 + northM / metresPerDegree,
  longitude: 9 + eastM / (metresPerDegree * 0.6157),
  accuracy: 5,
  speed: speed,
);

Map<String, num> point(int t, double northM, {double eastM = 0}) => {
  't': t,
  'lat': 52 + northM / metresPerDegree,
  'lng': 9 + eastM / (metresPerDegree * 0.6157),
  'accuracy': 4,
  'segment': 0,
};

class _Goal implements RaceGoalView {
  _Goal(this.id, this.name, this.raceDate, {this.participation = 'committed'});
  @override
  final String id, name, participation;
  @override
  final DateTime raceDate;
  @override
  String get primarySport => 'running';
  @override
  double get distanceM => 42195;
  @override
  double? get elevationM => 300;
  @override
  int? get targetFinishSeconds => null;
  @override
  String get priority => 'a';
  @override
  String? get ambition => null;
}

void main() {
  final t0 = DateTime.utc(2026, 12, 10, 8);

  group('LiveSyncSchedule', () {
    test('sends at once on start, then every 30 minutes', () {
      final s = LiveSyncSchedule(sport: 'running');
      expect(s.due(t0), isTrue);
      s.sent(t0);
      expect(s.due(t0.add(const Duration(minutes: 29))), isFalse);
      expect(s.nextAt(t0), t0.add(const Duration(minutes: 30)));
      expect(s.due(t0.add(const Duration(minutes: 30))), isTrue);
    });

    test('pause, finish and a returning connection send at once', () {
      for (final e in LiveEvent.values) {
        final s = LiveSyncSchedule()..sent(t0);
        s.event(e);
        expect(s.due(t0.add(const Duration(seconds: 1))), isTrue, reason: '$e');
      }
    });

    test('much ground covered makes it every 10 minutes, for a while', () {
      final s = LiveSyncSchedule(sport: 'cycling');
      s.observe(fix(t0, 0), t0);
      s.sent(t0);
      final later = t0.add(const Duration(minutes: 8));
      s.observe(fix(later, 3500), later);
      expect(s.intervalAt(later), const Duration(minutes: 10));
      expect(s.due(t0.add(const Duration(minutes: 10))), isTrue);
      s.sent(t0.add(const Duration(minutes: 10)));
      // No further change: fast holds 30 minutes from the last sign, then 30.
      expect(
        s.intervalAt(later.add(const Duration(minutes: 29))),
        const Duration(minutes: 10),
      );
      expect(
        s.intervalAt(later.add(const Duration(minutes: 31))),
        const Duration(minutes: 30),
      );
    });

    test('a slow steady run stays at 30 minutes', () {
      final s = LiveSyncSchedule(sport: 'running');
      s.observe(fix(t0, 0, speed: 3), t0);
      s.sent(t0);
      for (var m = 1; m <= 20; m++) {
        final at = t0.add(Duration(minutes: m));
        s.observe(fix(at, m * 150.0, speed: 3), at);
      }
      expect(
        s.intervalAt(t0.add(const Duration(minutes: 20))),
        const Duration(minutes: 30),
      );
    });

    test('fast movement, leaving the route and a new direction count', () {
      final fastOne = LiveSyncSchedule(sport: 'running')..sent(t0);
      fastOne.observe(fix(t0, 0, speed: 5), t0);
      expect(fastOne.intervalAt(t0), const Duration(minutes: 10));

      final route = [
        for (var m = 0; m <= 5000; m += 50) (52 + m / metresPerDegree, 9.0),
      ];
      final offRoute = LiveSyncSchedule(sport: 'running', route: route)
        ..sent(t0);
      offRoute.observe(fix(t0, 1000, eastM: 400), t0);
      expect(offRoute.intervalAt(t0), const Duration(minutes: 10));

      final turn = LiveSyncSchedule(sport: 'running');
      turn.observe(fix(t0, 0), t0);
      turn.observe(fix(t0, 100), t0);
      turn.sent(t0);
      turn.observe(fix(t0, 100, eastM: 100), t0);
      expect(turn.intervalAt(t0), const Duration(minutes: 10));
    });

    test('a failed send waits longer each time, never past 30 minutes', () {
      final s = LiveSyncSchedule()..event(LiveEvent.finished);
      s.failed(t0);
      expect(s.due(t0.add(const Duration(seconds: 59))), isFalse);
      expect(s.due(t0.add(const Duration(minutes: 1))), isTrue);
      for (var i = 0; i < 10; i++) {
        s.failed(t0);
      }
      expect(s.retryAt, t0.add(const Duration(minutes: 30)));
      s.event(LiveEvent.reconnected);
      expect(s.due(t0), isTrue);
    });
  });

  group('liveBatch', () {
    test('sends only what is new, thinned, and moves past every point', () {
      final route = [for (var i = 0; i < 100; i++) point(1000 * i, i * 3.0)];
      final first = liveBatch(route, max: 3);
      // Every 3 m, at least 10 m apart: every fourth, three at most.
      expect(first.points.map((p) => p[0]), [0, 4000, 8000]);
      expect(first.upTo, 8000);
      final next = liveBatch(
        route,
        after: first.upTo,
        lastSent: first.points.last,
      );
      expect(next.points.first[0], 12000);
      expect(next.upTo, 99000);
      expect(liveBatch(route, after: 99000).isEmpty, isTrue);
    });

    test('nothing inside a privacy zone goes out', () {
      final home = PrivacyZone(lat: 52, lng: 9, radiusM: 500);
      final route = [for (var i = 0; i <= 100; i++) point(1000 * i, i * 20.0)];
      final batch = liveBatch(route, zones: [home]);
      expect(batch.points, isNotEmpty);
      for (final p in batch.points) {
        expect(home.contains(p[1]!.toDouble(), p[2]!.toDouble()), isFalse);
      }
      expect(batch.upTo, 100000);
    });
  });

  test(
    'races of the day come with their course first; others are left out',
    () {
      final today = DateTime(2026, 12, 10, 7);
      final course = jsonEncode({
        'name': 'Course',
        'points': [
          [52.0, 9.0, 50, 0],
          [52.1, 9.0, 60, 11120],
        ],
      });
      final options = liveRaceOptions(
        [
          _Goal('a', 'Without course', DateTime(2026, 12, 10)),
          _Goal('b', 'Maschsee Ultra', DateTime(2026, 12, 10)),
          _Goal('c', 'Tomorrow', DateTime(2026, 12, 11)),
          _Goal(
            'd',
            'Called off',
            DateTime(2026, 12, 10),
            participation: 'cancelled',
          ),
        ],
        {'b': (courseJson: course, libraryRaceId: 'r-42')},
        today,
      );
      expect(options.map((o) => o.name), ['Maschsee Ultra', 'Without course']);
      final race = options.first;
      expect(race.libraryRaceId, 'r-42');
      expect(race.distanceM, 11120);
      expect(race.start, (52.0, 9.0));
      expect(race.finish, (52.1, 9.0));
      expect(options.last.distanceM, 42195);
      final draft = LiveActivityDraft(
        name: race.name,
        sport: race.sport,
        visibility: LiveVisibility.public,
        race: race,
        route: liveRoute(race.course!),
      ).toJson();
      expect(draft['race_id'], 'r-42');
      expect(draft['race_name'], 'Maschsee Ultra');
      expect(draft['route'], [
        [52.0, 9.0],
        [52.1, 9.0],
      ]);
    },
  );

  test('settings survive a round trip and refuse odd values', () {
    final s = LiveTrackingSettings(
      displayName: 'Anna',
      color: '#2563eb',
      visibility: LiveVisibility.public,
      publishByDefault: true,
      hideEndsM: 500,
      retainDays: 7,
      zones: const [PrivacyZone(lat: 52, lng: 9, radiusM: 300, label: 'Home')],
      consented: true,
      profileId: 'p1',
    );
    final back = LiveTrackingSettings.fromJson(
      jsonDecode(jsonEncode(s.toJson())),
    );
    expect(back.toJson(), s.toJson());
    final odd = LiveTrackingSettings.fromJson({
      'retain_days': 3,
      'visibility': 'everyone',
      'hide_ends_m': -5,
    });
    expect(odd.retainDays, 30);
    expect(odd.visibility, LiveVisibility.unlisted);
    expect(odd.hideEndsM, 0);
  });

  test(
    'the API sends the token, compresses tracks and reports errors',
    () async {
      final calls = <(String, Uri, Map<String, String>, bool)>[];
      var answer = (status: 201, body: utf8.encode('{"id":"abc"}'));
      final api = LiveTrackingApi((
        method,
        url, {
        headers = const {},
        body,
        gzip = false,
      }) async {
        calls.add((method, url, headers, gzip));
        return answer;
      });
      expect(
        await api.createActivity(
          'tok',
          const LiveActivityDraft(
            name: 'Run',
            sport: 'running',
            visibility: LiveVisibility.unlisted,
          ),
        ),
        'abc',
      );
      expect(calls.last.$3['Authorization'], 'Bearer tok');
      expect(
        calls.last.$2.toString(),
        'https://races.fjelia.com/v1/live/activities',
      );
      answer = (status: 200, body: utf8.encode('{}'));
      await api.sendTrack(
        'tok',
        'abc',
        batch: const LiveBatch([], null),
        status: LiveStatus.paused,
      );
      expect(calls.last.$4, isTrue);
      expect(
        api.pageOf('abc').toString(),
        'https://races.fjelia.com/activity/abc',
      );
      answer = (status: 404, body: utf8.encode('{"detail":"Not Found"}'));
      await expectLater(
        api.update('tok', 'abc', status: LiveStatus.finished),
        throwsA(isA<LiveApiException>().having((e) => e.gone, 'gone', isTrue)),
      );
    },
  );
}
