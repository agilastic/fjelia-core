import 'package:fjelia_service_api/fjelia_service_api.dart';
import 'package:test/test.dart';

void main() {
  // What Aktiia sent for a reading shown as 16:35 in the Hilo app.
  final stamp = DateTime.utc(2026, 12, 3, 16, 35, 32).millisecondsSinceEpoch;

  test('an Aktiia time is the local wall clock, not UTC', () {
    expect(aktiiaWallClock(stamp), DateTime(2026, 12, 3, 16, 35, 32));
  });

  test('a reading from the cloud keeps the time the Hilo app shows', () {
    final m = BloodPressureMeasurement.fromJson({
      'dateTime': stamp,
      'timezone': 'CET',
      'sys': 137,
      'dia': 76,
      'hr': 58,
    });
    expect(m.dateTime, DateTime(2026, 12, 3, 16, 35, 32));
    expect(m.dateTime.isUtc, isFalse);
  });
}
