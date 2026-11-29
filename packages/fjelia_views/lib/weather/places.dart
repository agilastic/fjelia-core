/// Places by name for the weather, from Open-Meteo's geocoding (no key).
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import 'package:fjelia_core/models/weather_place.dart';

/// Up to six places whose name starts like [query]; none below two letters.
Future<List<WeatherPlace>> searchWeatherPlaces(
  String query, {
  http.Client? client,
}) async {
  final term = query.trim();
  if (term.length < 2) return [];
  final http.Client c = client ?? http.Client();
  try {
    final response = await c
        .get(
          Uri.https('geocoding-api.open-meteo.com', '/v1/search', {
            'name': term,
            'count': '6',
            'language': 'en',
            'format': 'json',
          }),
        )
        .timeout(const Duration(seconds: 12));
    if (response.statusCode != 200) {
      throw StateError('City search unavailable. Try again.');
    }
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return [
      for (final row in json['results'] as List? ?? [])
        WeatherPlace(
          name: [
            row['name'],
            row['admin1'],
            row['country'],
          ].whereType<String>().where((s) => s.isNotEmpty).toSet().join(', '),
          latitude: (row['latitude'] as num).toDouble(),
          longitude: (row['longitude'] as num).toDouble(),
        ),
    ];
  } finally {
    if (client == null) c.close();
  }
}
