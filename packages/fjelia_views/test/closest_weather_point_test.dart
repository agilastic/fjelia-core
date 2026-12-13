import 'package:fjelia_views/weather/open_meteo.dart';
import 'package:test/test.dart';

/// Every weather source picks the hour nearest to the moment the same way.
void main() {
  OpenMeteoPoint at(int hour) => OpenMeteoPoint(
    time: DateTime(2026, 12, 13, hour),
    temperatureC: hour.toDouble(),
    humidityPct: 50,
    pressureHpa: 1013,
    precipitationMm: 0,
    windSpeedKmh: 0,
    windDirection: 0,
  );

  test('the nearest hour, the earlier one on a tie, null without any', () {
    final points = [at(8), at(9), at(10)];
    expect(
      closestWeatherPoint(points, DateTime(2026, 12, 13, 9, 20))?.time.hour,
      9,
    );
    expect(
      closestWeatherPoint(points, DateTime(2026, 12, 13, 9, 40))?.time.hour,
      10,
    );
    expect(
      closestWeatherPoint(points, DateTime(2026, 12, 13, 9, 30))?.time.hour,
      9,
    );
    expect(
      closestWeatherPoint(points, DateTime(2026, 12, 14, 3))?.time.hour,
      10,
    );
    expect(closestWeatherPoint(const [], DateTime(2026)), isNull);
  });
}
