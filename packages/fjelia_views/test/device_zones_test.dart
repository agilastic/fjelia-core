import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_views/coach/hr_zone_history.dart';
import 'package:test/test.dart';

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());
  const watch = [112, 126, 139, 151, 166];

  test('a device\'s zones never override the athlete\'s unless they changed '
      'on the device', () async {
    final history = HrZoneHistory(db);
    expect(takeDeviceZones(await history.book(), 'cycling', watch), isTrue);
    await history.record('cycling', watch, method: ZoneMethod.device);
    expect(
      takeDeviceZones(await history.book(), 'cycling', watch, seen: watch),
      isTrue,
      reason: 'the device\'s own zones: the same again changes nothing',
    );
    await history.record('cycling', const [
      109,
      121,
      133,
      145,
      157,
    ], method: ZoneMethod.manual);
    final book = await history.book();
    expect(takeDeviceZones(book, 'cycling', watch, seen: watch), isFalse);
    expect(takeDeviceZones(book, 'cycling', watch), isFalse);
    expect(
      takeDeviceZones(book, 'cycling', const [
        110,
        124,
        137,
        149,
        162,
      ], seen: watch),
      isTrue,
    );
  });

  test('Auto-adjust: each sport\'s own maximum, a spike left out; a ride '
      'without enough rides 3 % under running', () {
    final runs = [for (var i = 0; i < 19; i++) 170.0 + i % 5, 230.0];
    expect(observedMaxHr(runs), 174);
    expect(observedMaxHr([180, 182]), isNull);
    final max = autoAdjustMaxHr(runMaxes: runs, rideMaxes: [165]);
    expect(max.running, 174);
    expect(max.cycling, 169);
    expect(
      autoAdjustMaxHr(runMaxes: [], rideMaxes: [160, 165, 168], estimate: 180),
      (running: 180, cycling: 168),
    );
  });
}
