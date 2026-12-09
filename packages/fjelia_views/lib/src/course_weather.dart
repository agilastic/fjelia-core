import 'dart:math' as math;

import 'package:fjelia_core/services/course/course.dart';
import 'package:fjelia_core/services/course/course_prediction.dart';
import 'package:fjelia_core/services/course/sun.dart';

import '../weather/open_meteo.dart';

/// How far apart the weather is looked at along a course, besides its
/// checkpoints.
const courseWeatherEveryKm = 10.0;

/// How far ahead a forecast reaches; a later arrival has none yet.
const courseWeatherHorizon = Duration(days: 14);

/// A place on the course at the time the athlete is expected there, and the
/// weather forecast for that hour.
class CourseWeatherStop {
  const CourseWeatherStop({
    required this.km,
    required this.at,
    required this.lat,
    required this.lng,
    required this.bearing,
    required this.dark,
    this.name,
    this.weather,
  });

  final double km;

  /// The checkpoint there, if any.
  final String? name;
  final DateTime at;
  final double lat, lng;

  /// The direction of travel there, degrees from north.
  final double bearing;

  /// After sunset or before sunrise, from the sun's position, also beyond
  /// the forecast.
  final bool dark;

  /// The forecast hour; null beyond the forecast or when none came.
  final OpenMeteoPoint? weather;

  /// The wind along the course in km/h: positive in the face, negative from
  /// behind. The forecast's direction is where the wind comes from.
  double? get headwindKmh {
    final w = weather;
    if (w == null) return null;
    return w.windSpeedKmh *
        math.cos((w.windDirection - bearing) * math.pi / 180);
  }

  CourseWeatherStop withWeather(OpenMeteoPoint? w) => CourseWeatherStop(
    km: km,
    at: at,
    lat: lat,
    lng: lng,
    bearing: bearing,
    dark: dark,
    name: name,
    weather: w,
  );
}

/// The places along [course] the weather is looked at: every [everyKm] from
/// the start, each checkpoint (a regular place close to one gives way to
/// it) and the finish, each at its predicted time from [start]. Between
/// checkpoints the time follows the distance; [prediction]'s legs give the
/// time at each checkpoint.
List<CourseWeatherStop> courseWeatherStops(
  Course course,
  CoursePrediction prediction,
  DateTime start, {
  double everyKm = courseWeatherEveryKm,
}) {
  final points = course.points;
  if (points.length < 2) return const [];
  final total = points.last.distanceM / 1000;

  // Elapsed seconds at each leg's end, from the start.
  final marks = <(double, double)>[(0, 0)];
  var km = 0.0;
  for (final leg in prediction.legs) {
    km += leg.km;
    marks.add((km, leg.arrival));
  }
  double elapsedAt(double at) {
    for (var i = 1; i < marks.length; i++) {
      final (k0, s0) = marks[i - 1];
      final (k1, s1) = marks[i];
      if (at <= k1 || i == marks.length - 1) {
        if (k1 <= k0) return s1;
        return s0 + (s1 - s0) * ((at - k0) / (k1 - k0)).clamp(0, 1.5);
      }
    }
    return prediction.seconds;
  }

  int indexAt(double atKm) {
    final m = atKm * 1000;
    var lo = 0, hi = points.length - 1;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (points[mid].distanceM < m) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  double bearingAt(int i) {
    // Over about the next 300 m, or the last 300 m at the end.
    final from = points[i];
    var j = i;
    while (j < points.length - 1 &&
        points[j].distanceM - from.distanceM < 300) {
      j++;
    }
    var a = from, b = points[j];
    if (j == i) {
      var k = i;
      while (k > 0 && from.distanceM - points[k].distanceM < 300) {
        k--;
      }
      a = points[k];
      b = from;
    }
    final p1 = a.lat * math.pi / 180, p2 = b.lat * math.pi / 180;
    final dl = (b.lng - a.lng) * math.pi / 180;
    final y = math.sin(dl) * math.cos(p2);
    final x =
        math.cos(p1) * math.sin(p2) -
        math.sin(p1) * math.cos(p2) * math.cos(dl);
    return (math.atan2(y, x) * 180 / math.pi + 360) % 360;
  }

  final named = <double, String?>{
    for (final c in course.checkpoints)
      if (c.km >= 0 && c.km <= total + 0.5)
        c.km.clamp(0, total).toDouble(): c.name,
  };
  for (var k = 0.0; k < total; k += everyKm) {
    if (named.keys.every((c) => (c - k).abs() > everyKm / 5)) named[k] = null;
  }
  if (named.keys.every((c) => (c - total).abs() > everyKm / 5)) {
    named[total] = null;
  }
  final kms = named.keys.toList()..sort();
  return [
    for (final k in kms)
      () {
        final i = indexAt(k);
        final p = points[i];
        final at = start.add(Duration(seconds: elapsedAt(k).round()));
        return CourseWeatherStop(
          km: k,
          name: named[k],
          at: at,
          lat: p.lat,
          lng: p.lng,
          bearing: bearingAt(i),
          dark: isDark(at, p.lat, p.lng),
        );
      }(),
  ];
}

/// The forecast hour [at] falls in, from [forecast]; null when it has none.
OpenMeteoPoint? courseForecastAt(OpenMeteoResult forecast, DateTime at) {
  final t = at.toLocal();
  for (final p in forecast.points) {
    final h = p.time.toLocal();
    if (h.year == t.year &&
        h.month == t.month &&
        h.day == t.day &&
        h.hour == t.hour) {
      return p;
    }
  }
  return null;
}

/// [courseWeatherStops] with their forecasts from [client]: only for
/// arrivals ahead of [now] and within [courseWeatherHorizon]; a place whose
/// forecast fails keeps none, the others still come.
Future<List<CourseWeatherStop>> loadCourseWeather(
  Course course,
  CoursePrediction prediction,
  DateTime start,
  GlobalWeatherClient client, {
  DateTime? now,
}) async {
  final today = now ?? DateTime.now();
  final stops = courseWeatherStops(course, prediction, start);
  return Future.wait([
    for (final s in stops)
      () async {
        if (s.at.isBefore(today.subtract(const Duration(hours: 1))) ||
            s.at.isAfter(today.add(courseWeatherHorizon))) {
          return s;
        }
        final day = DateTime(s.at.year, s.at.month, s.at.day);
        try {
          final forecast = await client.fetchHourlyWeather(
            latitude: s.lat,
            longitude: s.lng,
            start: day,
            end: day.add(const Duration(days: 1)),
          );
          return s.withWeather(courseForecastAt(forecast, s.at));
        } catch (_) {
          return s;
        }
      }(),
  ]);
}
