import 'package:fjelia_core/models/prepared_workout.dart';
import 'package:fjelia_core/services/zwift_workout.dart';
import 'package:test/test.dart';

Map<String, dynamic> _step(
  String kind,
  int seconds, {
  Map<String, dynamic> target = const {},
}) => {
  'stepType': {'stepTypeKey': kind},
  'endCondition': {'conditionTypeKey': 'time'},
  'endConditionValue': seconds,
  ...target,
};

PreparedWorkout _ride(
  List<Map<String, dynamic>> steps, {
  String sport = 'cycling_road',
}) => PreparedWorkout(
  sessionId: 's',
  title: 'Threshold 2×10 <hard> & "steady"',
  date: DateTime(2026, 12, 9),
  sport: sport,
  steps: steps,
  description: 'Two blocks at FTP.',
);

void main() {
  test('a ride becomes a Zwift workout: warm-up ramp, interval block, '
      'steady effort, free riding and cool-down, all as shares of FTP', () {
    final zwo = buildZwiftWorkout(
      _ride([
        _step('warmup', 600, target: {'ftpLow': 0.45, 'ftpHigh': 0.65}),
        {
          'numberOfIterations': 2,
          'workoutSteps': [
            _step('interval', 600, target: {'ftpFraction': 1.0}),
            _step('recovery', 300, target: {'zoneNumber': 1}),
          ],
        },
        // Watts against FTP when only watts are known.
        _step(
          'interval',
          900,
          target: {
            'targetType': {'workoutTargetTypeKey': 'power.zone'},
            'targetValueOne': 180,
            'targetValueTwo': 200,
            'cadence': 90,
          },
        ),
        _step('interval', 120),
        _step('cooldown', 480, target: {'zoneNumber': 2}),
      ]),
      ftp: 250,
    );
    expect(zwo, contains('<sportType>bike</sportType>'));
    expect(
      zwo,
      contains(
        '<name>Threshold 2×10 &lt;hard&gt; &amp; &quot;steady&quot;</name>',
      ),
    );
    expect(
      zwo,
      contains('<Warmup Duration="600" PowerLow="0.45" PowerHigh="0.65"/>'),
    );
    expect(
      zwo,
      contains(
        '<IntervalsT Repeat="2" OnDuration="600" OffDuration="300" '
        'OnPower="1.00" OffPower="0.50"/>',
      ),
    );
    expect(
      zwo,
      contains('<SteadyState Duration="900" Power="0.76" Cadence="90"/>'),
    );
    expect(zwo, contains('<FreeRide Duration="120"/>'));
    // A cool-down comes down through its zone.
    expect(
      zwo,
      contains('<Cooldown Duration="480" PowerLow="0.75" PowerHigh="0.56"/>'),
    );
  });

  test('a repeat of more than one effort and one recovery is written out', () {
    final zwo = buildZwiftWorkout(
      _ride([
        {
          'numberOfIterations': 2,
          'workoutSteps': [
            _step('interval', 60, target: {'ftpFraction': 1.2}),
            _step('interval', 60, target: {'ftpFraction': 0.9}),
            _step('recovery', 120, target: {'ftpFraction': 0.5}),
          ],
        },
      ]),
    );
    expect('<SteadyState'.allMatches(zwo), hasLength(6));
    expect(zwo, isNot(contains('IntervalsT')));
  });

  test('a run, a step by distance or no steps are refused with a reason', () {
    expect(
      () => buildZwiftWorkout(_ride([_step('interval', 60)], sport: 'running')),
      throwsA(isA<ZwiftUnsupportedWorkout>()),
    );
    expect(
      () => buildZwiftWorkout(
        _ride([
          {
            'stepType': {'stepTypeKey': 'interval'},
            'endCondition': {'conditionTypeKey': 'distance'},
            'endConditionValue': 5000,
          },
        ]),
      ),
      throwsA(
        isA<ZwiftUnsupportedWorkout>().having(
          (e) => e.reason,
          'reason',
          contains('end by time'),
        ),
      ),
    );
    expect(
      () => buildZwiftWorkout(_ride([])),
      throwsA(isA<ZwiftUnsupportedWorkout>()),
    );
  });
}
