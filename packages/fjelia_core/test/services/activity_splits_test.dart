import 'package:fjelia_core/models/garmin_data.dart';
import 'package:fjelia_core/models/indoor_recording.dart';
import 'package:fjelia_core/models/ftms.dart';
import 'package:fjelia_core/models/training_device.dart';
import 'package:fjelia_core/services/activity_splits.dart';
import 'package:test/test.dart';

void main() {
  test('each kilometre has its time, heart rate and climb; the rest too', () {
    // 4 m/s for 1 km, then 2.5 m/s for 1.3 km, 10 m up in the first.
    final samples = <Map<String, num>>[];
    var d = 0.0;
    for (var t = 0; t <= 770; t++) {
      samples.add({
        'timer': t,
        'd': d,
        'hr': d < 1000 ? 150 : 130,
        'ele': 100 + (d < 1000 ? d / 100 : 10),
      });
      d += d < 1000 ? 4 : 2.5;
    }
    final splits = activitySplits(splitPointsOfRecording(samples));
    expect(splits, hasLength(3));
    expect(splits[0].seconds, closeTo(250, .1));
    expect(splits[0].secondsPerKm, closeTo(250, .1));
    expect(splits[0].heartRate, closeTo(150, .5));
    expect(splits[0].climb, closeTo(10, .2));
    expect(splits[1].seconds, closeTo(400, .1));
    expect(splits[2].meters, closeTo(300, 1));
    expect(splits[2].secondsPerKm, closeTo(400, .5));
  });
  test('the marks lie between samples, also several in one step', () {
    final splits = activitySplits([
      (seconds: 0, meters: 0, heartRate: null, elevation: null),
      (seconds: 1000, meters: 2500, heartRate: null, elevation: null),
    ]);
    expect(splits.map((s) => s.seconds), [400, 400, 200]);
    expect(splits.first.heartRate, isNull);
    expect(splits.first.climb, isNull);
  });
  test('a pause of the watch does not count', () {
    final start = DateTime.utc(2026);
    ActivitySample at(int s, double m) => ActivitySample(
      timestamp: start.add(Duration(seconds: s)),
      distanceMeters: m,
    );
    final splits = activitySplits(
      splitPointsOfActivity([
        at(0, 0),
        at(150, 500),
        at(750, 502),
        at(900, 1000),
      ]),
    );
    expect(splits.single.seconds, closeTo(300, .1));
  });
  test('nothing to split', () {
    expect(activitySplits(const []), isEmpty);
    expect(
      splitPointsOfActivity(const [ActivitySample(distanceMeters: 5)]),
      isEmpty,
    );
  });

  test('laps: own time and distance, a double tap is one, kept in JSON', () {
    final at = DateTime.utc(2026);
    final c = IndoorCapture(
      id: 'x',
      startedAt: at,
      device: const TrainingDevice(id: 'phone', name: 'Fjelia'),
      machine: FtmsMachine.treadmill,
      name: 'Run',
      autoPause: true,
    );
    expect(c.laps, isEmpty);
    c.elapsedMs = 60000;
    c.totals['d'] = 200;
    expect(c.lap(at), isTrue);
    expect(c.lap(at), isFalse);
    c.elapsedMs = 100000;
    c.totals['d'] = 350;
    final back = IndoorCapture.fromJson(c.toJson().cast<String, dynamic>());
    expect(back.autoPause, isTrue);
    expect(
      [for (final l in back.laps) (l.index, l.seconds, l.meters)],
      [(0, 60.0, 200.0), (1, 40.0, 150.0)],
    );
  });
}
