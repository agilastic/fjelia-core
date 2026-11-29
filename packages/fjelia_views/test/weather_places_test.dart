import 'dart:convert';

import 'package:fjelia_core/services/weather/kind.dart';
import 'package:fjelia_views/weather/places.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

void main() {
  test('WMO codes as kinds of weather', () {
    expect(weatherKindOf(null), isNull);
    expect(weatherKindOf(0), WeatherKind.clear);
    expect(weatherKindOf(2), WeatherKind.partly);
    expect(weatherKindOf(61), WeatherKind.rain);
    expect(weatherKindOf(81), WeatherKind.rain);
    expect(weatherKindOf(73), WeatherKind.snow);
    expect(weatherKindOf(95), WeatherKind.thunder);
  });

  test('places by name, without a key', () async {
    late Uri asked;
    final client = MockClient((r) async {
      asked = r.url;
      return http.Response(
        jsonEncode({
          'results': [
            {
              'name': 'Hannover',
              'admin1': 'Lower Saxony',
              'country': 'Germany',
              'latitude': 52.37,
              'longitude': 9.73,
            },
          ],
        }),
        200,
      );
    });
    expect(await searchWeatherPlaces('H', client: client), isEmpty);
    final found = await searchWeatherPlaces(' Hannover ', client: client);
    expect(asked.host, 'geocoding-api.open-meteo.com');
    expect(asked.queryParameters['name'], 'Hannover');
    expect(found.single.name, 'Hannover, Lower Saxony, Germany');
    expect((found.single.latitude, found.single.longitude), (52.37, 9.73));
    final down = MockClient((_) async => http.Response('', 503));
    expect(() => searchWeatherPlaces('Bonn', client: down), throwsStateError);
  });
}
