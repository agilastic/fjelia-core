// The route of an activity with its values on it: where on the way the
// heart rate, pace or power were what they were. Pure computation.
import 'dart:math' as math;

import 'package:fjelia_core/models/garmin_data.dart';
import 'package:fjelia_core/services/activity_kind.dart';

import 'activities.dart';

/// One point of the route with the time and the values there.
class RouteTracePoint {
  const RouteTracePoint({
    required this.lat,
    required this.lng,
    this.seconds,
    this.values = const {},
  });
  final double lat, lng;

  /// Elapsed seconds at this point; null when the samples have no time.
  final double? seconds;

  /// The graphs' values here ([activitySeries]' units).
  final Map<ActivitySeries, double> values;
}

/// [activity]'s route with the samples' values on it. The route has places
/// but no times, the samples times and distances but no places: a route
/// point takes the sample at the same share of the whole distance (the
/// route's own length, measured along it, against the samples' last
/// distance). Without samples with a distance, the route alone.
List<RouteTracePoint> activityRouteTrace(
  GarminActivity activity,
  ActivityKind kind,
) {
  final route = activity.route;
  if (route.length < 2) return const [];
  final samples = [
    for (final s in activity.samples)
      if (s.distanceMeters.isFinite) s,
  ];
  final total = samples.isEmpty ? 0.0 : samples.last.distanceMeters;
  if (samples.length < 2 || total <= 0) {
    return [for (final p in route) RouteTracePoint(lat: p.lat, lng: p.lng)];
  }
  final along = <double>[0];
  for (var i = 1; i < route.length; i++) {
    along.add(along.last + _metres(route[i - 1], route[i]));
  }
  final length = along.last;
  final origin = samples
      .firstWhere((s) => s.timestamp != null, orElse: () => samples.first)
      .timestamp;
  final paced = switch (kind) {
    ActivityKind.running || ActivityKind.walking || ActivityKind.hiking => 1000,
    ActivityKind.swimming => 100,
    _ => null,
  };
  var j = 0;
  return [
    for (var i = 0; i < route.length; i++)
      () {
        final want = length <= 0 ? 0.0 : along[i] / length * total;
        // Half a metre spares rounding a sample exactly there.
        while (j + 1 < samples.length &&
            samples[j + 1].distanceMeters <= want + .5) {
          j++;
        }
        final s = samples[j];
        final values = <ActivitySeries, double>{};
        void put(ActivitySeries key, double? v) {
          if (v != null && v.isFinite) values[key] = v;
        }

        put(ActivitySeries.heartRate, s.heartRate);
        if (s.speed case final v? when v > .3) {
          if (paced != null) {
            put(ActivitySeries.pace, paced / v);
          } else if (kind == ActivityKind.cycling) {
            put(ActivitySeries.speed, v);
          }
        }
        put(ActivitySeries.elevation, s.elevation);
        if (s.power case final w? when w > 0) put(ActivitySeries.power, w);
        if (s.cadence case final c? when c > 0) put(ActivitySeries.cadence, c);
        return RouteTracePoint(
          lat: route[i].lat,
          lng: route[i].lng,
          seconds: s.timestamp == null || origin == null
              ? null
              : s.timestamp!.difference(origin).inMilliseconds / 1000,
          values: values,
        );
      }(),
  ];
}

/// The point of [trace] nearest to [seconds] elapsed; null without times.
int? traceIndexAt(List<RouteTracePoint> trace, double seconds) {
  int? best;
  var gap = double.infinity;
  for (var i = 0; i < trace.length; i++) {
    final t = trace[i].seconds;
    if (t == null) continue;
    final d = (t - seconds).abs();
    if (d < gap) {
      gap = d;
      best = i;
    }
  }
  return best;
}

double _metres(LatLng a, LatLng b) {
  const r = 6371000.0;
  double rad(double d) => d * math.pi / 180;
  final dLat = rad(b.lat - a.lat), dLng = rad(b.lng - a.lng);
  final h =
      math.pow(math.sin(dLat / 2), 2) +
      math.cos(rad(a.lat)) *
          math.cos(rad(b.lat)) *
          math.pow(math.sin(dLng / 2), 2);
  return 2 * r * math.asin(math.min(1, math.sqrt(h)));
}
