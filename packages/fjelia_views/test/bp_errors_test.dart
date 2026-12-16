import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:fjelia_core/services/hilo/offline_bp.dart' show BpValue;
import 'package:fjelia_data/database.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  final day = DateTime(2026, 12, 16);
  Future<void> bp(DateTime at, int sys, int dia, String type) => db
      .into(db.bpMeasurements)
      .insert(
        BpMeasurementsCompanion.insert(
          measuredAt: at,
          systolic: sys,
          diastolic: dia,
          heartRate: 60,
          measurementType: Value(type),
        ),
      );

  test('each cuff reading against the bracelet\'s nearest estimate, with '
      'the day\'s circumstances', () async {
    // 28 nights of 40 ms, then 33: 7 below.
    for (var i = 1; i <= 28; i++) {
      await db
          .into(db.hrvRecords)
          .insert(
            HrvRecordsCompanion.insert(
              date: DateTime(2026, 12, 16 - i),
              hrvLastNight: const Value(40),
              stressLevel: const Value(20),
            ),
          );
    }
    await db
        .into(db.hrvRecords)
        .insert(
          HrvRecordsCompanion.insert(
            date: day,
            hrvLastNight: const Value(33),
            stressLevel: const Value(30),
          ),
        );
    final cuffAt = day.add(const Duration(hours: 8, minutes: 40));
    await bp(cuffAt, 139, 76, 'CUFF');
    // The bracelet echoing the cuff: no estimate.
    await bp(cuffAt.add(const Duration(seconds: 20)), 139, 76, 'POD');
    // Its estimate ten minutes before.
    await bp(cuffAt.subtract(const Duration(minutes: 10)), 127, 70, 'OFFLINE');
    // A cuff reading with no estimate near: no sample.
    await bp(day.add(const Duration(hours: 20)), 125, 70, 'CUFF');
    final samples = await loadBpErrorSamples(
      db,
      now: day.add(const Duration(hours: 23)),
      // The archive's copy of the same round counts once.
      extraCuffs: [(at: cuffAt, systolic: 139, diastolic: 76)],
    );
    expect(samples, hasLength(1));
    final s = samples.single;
    expect(s.error.systolic, 12);
    expect(s.error.diastolic, 6);
    expect(s.covariates[BpCovariate.hrv], -7);
    expect(s.covariates[BpCovariate.nightStress], 10);
    expect(s.covariates[BpCovariate.loadBefore], 0);
  });

  test('estimates given are held against the cuff instead of the stored '
      'ones', () async {
    final cuffAt = day.add(const Duration(hours: 9));
    await bp(cuffAt, 130, 80, 'CUFF');
    await bp(cuffAt.subtract(const Duration(minutes: 5)), 140, 90, 'OFFLINE');
    final samples = await loadBpErrorSamples(
      db,
      now: day.add(const Duration(hours: 23)),
      estimates: [
        (
          at: cuffAt.subtract(const Duration(minutes: 5)),
          value: const BpValue(126, 77),
        ),
      ],
    );
    expect(samples.single.error.systolic, 4);
  });

  test('an estimate more than ten minutes away is no pair: the pressure '
      'may have changed meanwhile', () async {
    final cuffAt = day.add(const Duration(hours: 9));
    await bp(cuffAt, 130, 80, 'CUFF');
    await bp(cuffAt.subtract(const Duration(minutes: 20)), 120, 75, 'OFFLINE');
    expect(
      await loadBpErrorSamples(db, now: day.add(const Duration(hours: 23))),
      isEmpty,
    );
  });

  test('a day with nothing recorded has no deviation', () async {
    final c = await loadBpDayCovariates(db, from: day, to: day);
    expect(c[day]![BpCovariate.hrv], isNull);
    expect(c[day]![BpCovariate.load3Days], 0);
  });
}
