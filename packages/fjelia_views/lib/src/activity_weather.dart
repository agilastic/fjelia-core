// The weather an activity was done in: what the weather service said at
// its start (kept with the activity on every device), the hourly readings
// cached on the phone, and what the watch's own sensor measured.
import 'dart:math' as math;

import 'package:fjelia_core/models/garmin_data.dart';
import 'package:fjelia_data/database.dart';

/// Low, mean and high of a temperature, °C.
typedef TemperatureRange = ({double low, double mean, double high});

/// [a]'s temperature as its own sensor measured it, each sample until the
/// next; null without at least two readings. A wrist sensor reads warmer
/// than the air while worn.
TemperatureRange? measuredTemperature(GarminActivity a) {
  final t = [
    for (final s in a.samples)
      if (s.temperature case final v? when v.isFinite) v,
  ];
  if (t.length < 2) return null;
  return (
    low: t.reduce(math.min),
    mean: t.reduce((x, y) => x + y) / t.length,
    high: t.reduce(math.max),
  );
}

/// What [loadActivityWeather] found.
class ActivityWeather {
  const ActivityWeather({this.context, this.readings = const []});

  /// The weather at the start and what the heat did for acclimation; null
  /// when the phone never looked it up.
  final HeatWorkoutContext? context;

  /// The weather service's readings during the activity, oldest first.
  /// The phone caches them; another device has only [context].
  final List<WeatherSnapshotRecord> readings;

  /// The air temperature from the readings, else the one at the start.
  TemperatureRange? get air {
    final t = [
      for (final r in readings)
        if (r.temperatureC.isFinite) r.temperatureC,
    ];
    if (t.length >= 2) {
      return (
        low: t.reduce(math.min),
        mean: t.reduce((x, y) => x + y) / t.length,
        high: t.reduce(math.max),
      );
    }
    final at = context?.temperatureC;
    return at == null ? null : (low: at, mean: at, high: at);
  }
}

/// The weather of activity [id]: the context the phone worked out for heat
/// acclimation and, where cached, the readings at its start point during
/// it. The same on the phone and the computer.
Future<ActivityWeather> loadActivityWeather(AppDatabase db, String id) async {
  final context = await db.getHeatWorkoutContextForActivity(id);
  if (context == null) return const ActivityWeather();
  final anchor = context.weatherCacheKey == null
      ? null
      : await db.getWeatherSnapshotByKey(context.weatherCacheKey!);
  final readings = anchor == null
      ? const <WeatherSnapshotRecord>[]
      : await db.getWeatherSnapshotsForActivity(
          anchor.latitude,
          anchor.longitude,
          context.activityStart,
          context.activityStart.add(
            Duration(seconds: (context.durationMinutes * 60).round()),
          ),
        );
  return ActivityWeather(context: context, readings: readings);
}
