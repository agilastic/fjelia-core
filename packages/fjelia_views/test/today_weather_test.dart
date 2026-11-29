import 'package:fjelia_core/models/heat_acclimation.dart';
import 'package:fjelia_core/models/weather_place.dart';
import 'package:fjelia_core/services/weather/kind.dart';
import 'package:fjelia_views/weather/open_meteo.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

class _Hours extends GlobalWeatherClient {
  _Hours(this.points);
  final List<OpenMeteoPoint> points;
  ({double lat, double lng, DateTime start})? asked;

  @override
  String get serviceName => 'test';

  @override
  Future<WeatherSnapshotData> fetchSnapshot({
    required double latitude,
    required double longitude,
    required DateTime at,
  }) => throw UnimplementedError();

  @override
  Future<OpenMeteoResult> fetchHourlyWeather({
    required double latitude,
    required double longitude,
    required DateTime start,
    required DateTime end,
    double? elevation,
  }) async {
    asked = (lat: latitude, lng: longitude, start: start);
    return OpenMeteoResult(
      points: points,
      sunrise: const {},
      sunset: const {},
      fetchedAt: DateTime(2026, 11, 29),
      rawJson: '{}',
      source: 'test',
    );
  }
}

OpenMeteoPoint _hour(int h, double t, {int? rain, int? code}) => OpenMeteoPoint(
  time: DateTime(2026, 11, 29, h),
  temperatureC: t,
  humidityPct: 80,
  pressureHpa: 1010,
  precipitationMm: 0,
  precipitationProbability: rain,
  windSpeedKmh: 12,
  windDirection: 270,
  weatherCode: code,
);

void main() {
  const place = WeatherPlace(
    name: 'Hannover',
    latitude: 52.37,
    longitude: 9.73,
  );

  test('now, the hours left, high and low, chance of rain', () async {
    final client = _Hours([
      _hour(6, 2),
      _hour(14, 9, rain: 20, code: 3),
      _hour(15, 8, rain: 60, code: 61),
      _hour(18, 5, rain: 10),
      // Tomorrow is not today.
      OpenMeteoPoint(
        time: DateTime(2026, 11, 30, 12),
        temperatureC: 20,
        humidityPct: 50,
        pressureHpa: 1000,
        precipitationMm: 0,
        windSpeedKmh: 0,
        windDirection: 0,
      ),
    ]);
    final w = (await loadTodayWeather(
      client,
      place,
      now: DateTime(2026, 11, 29, 14, 20),
    ))!;
    expect((client.asked!.lat, client.asked!.lng), (52.37, 9.73));
    expect(w.now.time.hour, 14);
    expect(w.kind, WeatherKind.cloudy);
    expect([for (final h in w.hours) h.time.hour], [14, 15, 18]);
    expect((w.high, w.low), (9.0, 2.0));
    expect(w.rainChance, 60);
  });

  test('no hours: nothing to show', () async {
    expect(await loadTodayWeather(_Hours(const []), place), isNull);
  });
}
