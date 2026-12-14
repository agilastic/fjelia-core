import 'package:fjelia_core/models/garmin_data.dart';
import 'package:fjelia_core/services/activity_kind.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  final start = DateTime.utc(2026, 12, 14, 9);
  // A run straight north: 0.009° of latitude is about a kilometre.
  final route = [for (var i = 0; i <= 10; i++) LatLng(52 + i * .0009, 9.7)];
  GarminActivity run(List<ActivitySample> samples) => GarminActivity(
    id: 'a',
    name: 'Run',
    type: 'running',
    startTime: start,
    duration: const Duration(minutes: 5),
    route: route,
    samples: samples,
  );
  // One sample every 100 m: heart rate climbing, 4 m/s.
  final samples = [
    for (var i = 0; i <= 10; i++)
      ActivitySample(
        distanceMeters: i * 100.0,
        heartRate: 120.0 + i,
        speed: 4,
        timestamp: start.add(Duration(seconds: 25 * i)),
      ),
  ];

  test('each route point takes the values at its share of the distance', () {
    final trace = activityRouteTrace(run(samples), ActivityKind.running);
    expect(trace, hasLength(11));
    expect(trace.first.values[ActivitySeries.heartRate], 120);
    expect(trace[5].values[ActivitySeries.heartRate], 125);
    expect(trace.last.values[ActivitySeries.heartRate], 130);
    // Running shows pace: 1000 m at 4 m/s.
    expect(trace[3].values[ActivitySeries.pace], 250);
    expect(trace[4].seconds, 100);
  });

  test('a route measured longer than the samples still spans them', () {
    // The samples say 500 m for the same route: the halfway point takes
    // the sample at 250 m.
    final short = [
      for (final s in samples)
        ActivitySample(
          distanceMeters: s.distanceMeters / 2,
          heartRate: s.heartRate,
          timestamp: s.timestamp,
        ),
    ];
    final trace = activityRouteTrace(run(short), ActivityKind.running);
    expect(trace[5].values[ActivitySeries.heartRate], 125);
  });

  test('the nearest point to a moment; without samples only the route', () {
    final trace = activityRouteTrace(run(samples), ActivityKind.running);
    expect(traceIndexAt(trace, 112), 4);
    final bare = activityRouteTrace(run(const []), ActivityKind.running);
    expect(bare, hasLength(11));
    expect(bare.first.values, isEmpty);
    expect(traceIndexAt(bare, 10), isNull);
  });
}
