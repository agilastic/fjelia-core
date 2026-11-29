/// Today's weather at a chosen place, for the computer's Today: now, the
/// hours ahead, the day's high and low and its chance of rain.
library;

import 'package:fjelia_core/models/weather_place.dart';
import 'package:fjelia_core/services/weather/kind.dart';

import '../weather/open_meteo.dart';

class TodayWeather {
  const TodayWeather({
    required this.place,
    required this.now,
    required this.hours,
    required this.high,
    required this.low,
    this.rainChance,
  });

  final WeatherPlace place;

  /// The hour closest to now.
  final OpenMeteoPoint now;

  /// From now to the end of the day, one per hour.
  final List<OpenMeteoPoint> hours;
  final double high, low;

  /// The highest chance of rain left today, in percent.
  final int? rainChance;

  WeatherKind? get kind => weatherKindOf(now.weatherCode);
}

/// Today's weather at [place] from [client]; null when it has no hours.
Future<TodayWeather?> loadTodayWeather(
  GlobalWeatherClient client,
  WeatherPlace place, {
  DateTime? now,
}) async {
  final at = now ?? DateTime.now();
  final day = DateTime(at.year, at.month, at.day);
  final result = await client.fetchHourlyWeather(
    latitude: place.latitude,
    longitude: place.longitude,
    start: day,
    end: day.add(const Duration(days: 1)),
  );
  final today = [
    for (final p in result.points)
      if (!p.time.isBefore(day) &&
          p.time.isBefore(day.add(const Duration(days: 1))))
        p,
  ]..sort((a, b) => a.time.compareTo(b.time));
  if (today.isEmpty) return null;
  final current = today.reduce(
    (a, b) =>
        a.time.difference(at).abs() <= b.time.difference(at).abs() ? a : b,
  );
  final ahead = [
    for (final p in today)
      if (!p.time.isBefore(current.time)) p,
  ];
  final chances = [
    for (final p in ahead)
      if (p.precipitationProbability case final c?) c,
  ];
  return TodayWeather(
    place: place,
    now: current,
    hours: ahead,
    high: today.map((p) => p.temperatureC).reduce((a, b) => a > b ? a : b),
    low: today.map((p) => p.temperatureC).reduce((a, b) => a < b ? a : b),
    rainChance: chances.isEmpty
        ? null
        : chances.reduce((a, b) => a > b ? a : b),
  );
}
