import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:test/test.dart';

/// A day's night values come whole from the highest-ranked device with a
/// night: never put together from several devices, whatever the order in
/// which they were written.
void main() {
  final day = DateTime(2026, 12, 12);
  var order = <String>[];
  late AppDatabase db;
  setUp(
    () => db = AppDatabase(
      NativeDatabase.memory(),
      metricPriorityReader: (_) async => order,
    ),
  );
  tearDown(() => db.close());

  Future<void> garmin() => db.upsertHrv(
    HrvRecordsCompanion(
      date: Value(day),
      hrvLastNight: const Value(38),
      hrvWeeklyAvg: const Value(41),
      restingHeartRate: const Value(49),
      spo2: const Value(97),
      respirationRate: const Value(13.6),
      stressLevel: const Value(21),
      skinTempDelta: const Value(.2),
      source: const Value('garmin_api'),
    ),
  );
  Future<void> strap() => db.upsertHrv(
    HrvRecordsCompanion(
      date: Value(day),
      hrvLastNight: const Value(60),
      restingHeartRate: const Value(45),
      skinTempDelta: const Value(.4),
      source: const Value('whoop'),
    ),
  );
  Future<void> h10() => db
      .saveDeviceNight(day, 'fjelia_ecg', {
        'hrv_last_night': 36,
        'resting_heart_rate': 47,
      })
      .then((_) => db.deriveHrvNight(day));

  void expectStrap(HrvRecord r) {
    expect([r.hrvLastNight, r.restingHeartRate, r.skinTempDelta], [60, 45, .4]);
    expect(r.spo2, isNull, reason: 'the strap does not measure it');
    expect(r.respirationRate, isNull);
    expect(r.stressLevel, isNull);
  }

  void expectGarmin(HrvRecord r) {
    expect(
      [r.hrvLastNight, r.restingHeartRate, r.spo2, r.stressLevel],
      [38, 49, 97, 21],
    );
    expect(r.skinTempDelta, .2);
  }

  for (final garminFirst in [true, false]) {
    final written = garminFirst ? 'Garmin first' : 'the strap first';
    test('the strap leads: its whole night shows ($written)', () async {
      order = ['whoop', 'garmin_api', 'fjelia_ecg'];
      if (garminFirst) {
        await garmin();
        await strap();
      } else {
        await strap();
        await garmin();
      }
      final r = (await db.getHrvForDate(day))!;
      expectStrap(r);
      expect(r.hrvWeeklyAvg, 41, reason: 'not a night value');
      final origins = await db.getMetricOrigins('hrv_records', day);
      expect(origins['hrv_last_night']?.source, 'whoop');
      expect(origins['skin_temp_delta']?.source, 'whoop');
      expect(origins.containsKey('spo2'), isFalse);
    });

    test('Garmin leads: its whole night shows ($written)', () async {
      order = ['garmin_api', 'whoop', 'fjelia_ecg'];
      if (garminFirst) {
        await garmin();
        await strap();
      } else {
        await strap();
        await garmin();
      }
      expectGarmin((await db.getHrvForDate(day))!);
    });
  }

  test('a change of order switches the whole night, each way', () async {
    order = ['garmin_api', 'whoop', 'fjelia_ecg'];
    await garmin();
    await strap();
    await h10();
    expectGarmin((await db.getHrvForDate(day))!);

    order = ['whoop', 'garmin_api', 'fjelia_ecg'];
    await db.reapplyHrvNightPriority();
    expectStrap((await db.getHrvForDate(day))!);

    order = ['fjelia_ecg', 'whoop', 'garmin_api'];
    await db.reapplyHrvNightPriority();
    final r = (await db.getHrvForDate(day))!;
    expect([r.hrvLastNight, r.restingHeartRate], [36, 47]);
    expect(r.spo2, isNull);
    expect(r.skinTempDelta, isNull);

    order = ['garmin_api', 'whoop', 'fjelia_ecg'];
    await db.reapplyHrvNightPriority();
    expectGarmin((await db.getHrvForDate(day))!);
  });

  test('a device under another key of the same name ranks the same', () async {
    // The order may name the strap "ownoop", its nights are stored as
    // "whoop".
    order = ['ownoop', 'garmin', 'polar_h10'];
    await garmin();
    await strap();
    expectStrap((await db.getHrvForDate(day))!);
  });

  test('a value entered by hand stays, also when the order changes', () async {
    order = ['whoop', 'garmin_api'];
    await garmin();
    await strap();
    await db.upsertHrv(
      HrvRecordsCompanion(date: Value(day), spo2: const Value(95)),
      metricSources: const {'spo2': 'manual'},
    );
    order = ['garmin_api', 'whoop'];
    await db.reapplyHrvNightPriority();
    final r = (await db.getHrvForDate(day))!;
    expect(r.spo2, 95);
    expect(r.hrvLastNight, 38);
  });

  test('a day without any device night is left as it is', () async {
    order = ['whoop', 'garmin_api'];
    await db.upsertHrv(
      HrvRecordsCompanion(date: Value(day), spo2: const Value(96)),
    );
    expect((await db.getHrvForDate(day))!.spo2, 96);
  });
}
