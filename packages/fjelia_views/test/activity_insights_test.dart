import 'package:fjelia_core/models/garmin_data.dart';
import 'package:fjelia_core/services/activity_kind.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  final start = DateTime.utc(2026, 12, 1, 8);
  // Ten minutes, a sample a second: heart rate rising each minute, power
  // steady, cadence 90; running at 4 m/s.
  GarminActivity activity(String type) => GarminActivity(
    id: 'a',
    name: 'A',
    type: type,
    startTime: start,
    duration: const Duration(minutes: 10),
    samples: [
      for (var s = 0; s < 600; s++)
        ActivitySample(
          distanceMeters: s * 4.0,
          timestamp: start.add(Duration(seconds: s)),
          heartRate: 120.0 + s ~/ 60 * 5,
          speed: 4,
          cadence: 90,
          power: 200,
        ),
    ],
  );

  test('effort by minute: a row per value, each minute its mean, placed '
      'between the row\'s low and high end', () {
    final rows = effortByMinute(activity('running'), ActivityKind.running);
    expect(
      [for (final r in rows) r.series],
      [
        ActivitySeries.heartRate,
        ActivitySeries.pace,
        ActivitySeries.cadence,
        ActivitySeries.power,
      ],
    );
    final hr = rows.first;
    expect(hr.minutes, hasLength(10));
    expect(hr.minutes.first, 120);
    expect(hr.minutes.last, 165);
    expect(hr.level(0), 0);
    expect(hr.level(9), 1);
    // 4 m/s: 250 s per km; a steady row sits in the middle.
    final pace = rows[1];
    expect(pace.minutes.first, 250);
    expect(pace.level(0), .5);
    // A ride shows speed, not pace.
    expect(
      effortByMinute(activity('cycling'), ActivityKind.cycling)[1].series,
      ActivitySeries.speed,
    );
  });

  test('effort by minute: the temperature gets a row, frost included', () {
    final a = activity('running');
    final cold = GarminActivity(
      id: 'c',
      name: 'C',
      type: 'running',
      startTime: start,
      duration: a.duration,
      samples: [
        for (final (i, s) in a.samples.indexed)
          ActivitySample(
            distanceMeters: s.distanceMeters,
            timestamp: s.timestamp,
            heartRate: s.heartRate,
            temperature: -2.0 + i ~/ 60,
          ),
      ],
    );
    final row = effortByMinute(cold, ActivityKind.running).last;
    expect(row.series, ActivitySeries.temperature);
    expect(row.minutes.first, -2);
    expect(row.minutes.last, 7);
    expect(
      activitySeries(
        ActivityKind.running,
        cold.samples,
        start,
      ).containsKey(ActivitySeries.temperature),
      isTrue,
    );
    expect(activityCsv(cold).split('\n')[1].split(',').last, '-2');
    expect(activityGpx(cold), isNot(contains('atemp')), reason: 'no route');
  });

  test('heart rate spread: time per 5-beat band, in its zone', () {
    final bins = heartRateSpread(
      activity('running'),
      zoneFloors: [110, 130, 145, 155, 165],
    );
    expect(bins.first.from, 120);
    expect(bins.last.from, 165);
    // A minute at each level; the bands between are empty.
    expect(bins.first.time, const Duration(minutes: 1));
    expect(bins.first.zone, 0);
    expect(bins.firstWhere((b) => b.from == 130).zone, 1);
    expect(bins.last.zone, 4);
    expect(
      bins.fold(Duration.zero, (s, b) => s + b.time),
      const Duration(seconds: 599),
    );
    expect(heartRateSpread(activity('running')).first.zone, -1);
  });

  test('power against heart rate: a point per sample, the halves told '
      'apart, thinned to the most points', () {
    final p = powerAgainstHeartRate(activity('cycling'), maxPoints: 100);
    expect(p.points.length, inInclusiveRange(90, 100));
    expect(p.points.first.secondHalf, isFalse);
    expect(p.points.last.secondHalf, isTrue);
    expect(p.points.first.power, 200);
    final none = GarminActivity(
      id: 'r',
      name: 'Run',
      type: 'running',
      startTime: start,
      duration: const Duration(minutes: 1),
    );
    expect(powerAgainstHeartRate(none).isEmpty, isTrue);
  });
}
