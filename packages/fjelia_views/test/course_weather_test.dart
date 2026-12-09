import 'package:fjelia_views/fjelia_views.dart';
import 'package:fjelia_core/models/heat_acclimation.dart' show WeatherSnapshotData;
import 'package:fjelia_views/weather/open_meteo.dart';
import 'package:test/test.dart';

/// A course 30 km due north from 52° N, a point every 100 m, a checkpoint
/// at 15 km (synthetic, no real route).
final _course = Course(
  points: [
    for (var m = 0; m <= 30000; m += 100)
      CoursePoint(52 + m / 111195, 10, 100, m.toDouble()),
  ],
  checkpoints: const [CourseCheckpoint(name: 'Brocken', km: 15)],
);

/// Two hours to the checkpoint, two more to the finish.
const _prediction = CoursePrediction(
  seconds: 14400,
  fatigue: 1,
  legs: [
    CourseLeg(
      from: 'Start',
      to: 'Brocken',
      km: 15,
      gain: 0,
      loss: 0,
      seconds: 7200,
      arrival: 7200,
    ),
    CourseLeg(
      from: 'Brocken',
      to: 'Finish',
      km: 15,
      gain: 0,
      loss: 0,
      seconds: 7200,
      arrival: 14400,
    ),
  ],
);

/// Every hour of the asked day: 4 °C, 60 % rain, a 20 km/h north wind.
class _Forecast implements GlobalWeatherClient {
  final asked = <DateTime>[];
  bool fail = false;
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
    asked.add(start);
    if (fail) throw StateError('offline');
    return OpenMeteoResult(
      points: [
        for (var h = 0; h < 24; h++)
          OpenMeteoPoint(
            time: start.add(Duration(hours: h)),
            temperatureC: 4,
            humidityPct: 80,
            pressureHpa: 1010,
            precipitationMm: .4,
            precipitationProbability: 60,
            windSpeedKmh: 20,
            windDirection: 0,
          ),
      ],
      sunrise: const {},
      sunset: const {},
      fetchedAt: start,
      rawJson: '',
      source: 'test',
    );
  }
}

void main() {
  final start = DateTime(2027, 2, 6, 9);

  test('places every 10 km, the checkpoint by name and the finish, each at '
      'its predicted time', () {
    final stops = courseWeatherStops(_course, _prediction, start);
    expect([for (final s in stops) s.km], [0, 10, 15, 20, 30]);
    expect(stops[2].name, 'Brocken');
    expect(stops[2].at, DateTime(2027, 2, 6, 11));
    // Halfway to the checkpoint by distance, halfway by time.
    expect(stops[1].at.difference(start).inMinutes, 80);
    expect(stops.last.at, DateTime(2027, 2, 6, 13));
    // Due north.
    expect(stops[1].bearing, closeTo(0, 1));
  });

  test('a north wind on a course going north is a headwind; the forecast '
      'hour is the one of the arrival', () async {
    final client = _Forecast();
    final stops = await loadCourseWeather(
      _course,
      _prediction,
      start,
      client,
      now: DateTime(2027, 2, 1),
    );
    final brocken = stops.firstWhere((s) => s.name == 'Brocken');
    expect(brocken.weather!.time, DateTime(2027, 2, 6, 11));
    expect(brocken.weather!.precipitationProbability, 60);
    expect(brocken.headwindKmh, closeTo(20, .5));
    expect(client.asked.toSet(), {DateTime(2027, 2, 6)});
  });

  test('beyond the forecast, after the race, or when the service fails, '
      'there is no forecast but the places stay', () async {
    final client = _Forecast();
    final far = await loadCourseWeather(
      _course,
      _prediction,
      start,
      client,
      now: DateTime(2027, 1, 1),
    );
    expect(far.every((s) => s.weather == null), isTrue);
    expect(client.asked, isEmpty);
    final past = await loadCourseWeather(
      _course,
      _prediction,
      start,
      client,
      now: DateTime(2027, 3, 1),
    );
    expect(past.every((s) => s.weather == null), isTrue);
    client.fail = true;
    final failed = await loadCourseWeather(
      _course,
      _prediction,
      start,
      client,
      now: DateTime(2027, 2, 1),
    );
    expect(failed, hasLength(5));
    expect(failed.every((s) => s.headwindKmh == null), isTrue);
  });

  test('a February morning at 52° N starts in the dark before about 7:40', () {
    final early = courseWeatherStops(
      _course,
      _prediction,
      DateTime.utc(2027, 2, 6, 5),
    );
    expect(early.first.dark, isTrue);
    expect(early.last.dark, isFalse);
  });
}
