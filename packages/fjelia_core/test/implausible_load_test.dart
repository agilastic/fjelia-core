import 'package:fjelia_core/services/training_load.dart';
import 'package:test/test.dart';

void main() {
  test('a recorded load the duration cannot carry is worked out from HR', () {
    // A 45-minute walk entered with 2880 (about 30 is real).
    final load = effectiveLoadFromSummary(
      durationSeconds: 2700,
      recordedLoad: 2880,
      elevationMeters: 20,
      averageHeartRate: 100,
    );
    expect(load, closeTo(30.4, 0.5));
  });

  test('a plausible recorded load is kept', () {
    // A 17.5-hour ride with 783 and a hard hour with 300.
    expect(
      effectiveLoadFromSummary(durationSeconds: 63228, recordedLoad: 783.6),
      783.6,
    );
    expect(
      effectiveLoadFromSummary(
        durationSeconds: 3600,
        recordedLoad: 300,
        averageHeartRate: 170,
      ),
      300,
    );
  });

  test('an implausible load without heart rate counts nothing', () {
    expect(
      effectiveLoadFromSummary(durationSeconds: 600, recordedLoad: 5000),
      0,
    );
    expect(maxPlausibleLoad(45, 20), 362);
  });
}
