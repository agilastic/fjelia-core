import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_core/services/activity_kind.dart';
import 'package:fjelia_core/services/training_form.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  final today = DateTime(2026, 12, 2);
  DateTime day(int back) => DateTime(today.year, today.month, today.day - back);

  test('body alerts against the week before', () {
    final steady = HealthMetric([for (var i = 8; i >= 1; i--) (day(i), 60.0)]);
    final hrv = HealthMetric([...steady.series, (today, 48.0)]);
    final rhr = HealthMetric([
      for (var i = 8; i >= 1; i--) (day(i), 50.0),
      (today, 56.0),
    ]);
    final sleep = HealthMetric([(day(1), 5.5), (today, 5.0)]);
    final form = [
      for (var i = 0; i < 8; i++)
        FormPoint(date: day(7 - i), ctl: 50.0 + i * 1.5, atl: 60, load: 80),
    ];
    expect(
      bodyAlerts(
        hrv: hrv,
        restingHr: rhr,
        sleepHours: sleep,
        form: form,
        today: today,
      ),
      {
        AthleteAlert.lowHrv,
        AthleteAlert.highRestingHr,
        AthleteAlert.shortSleep,
        AthleteAlert.fastRamp,
      },
    );
    expect(
      bodyAlerts(
        hrv: steady,
        restingHr: steady,
        sleepHours: HealthMetric([(today, 7.5)]),
        form: form.take(3).toList(),
        today: today,
      ),
      isEmpty,
    );
  });

  test('the snapshot: signals, sport mix, markers, attention', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    for (var i = 8; i >= 0; i--) {
      await db
          .into(db.hrvRecords)
          .insert(
            HrvRecordsCompanion.insert(
              date: day(i),
              hrvLastNight: Value(i == 0 ? 40 : 62),
              restingHeartRate: const Value(48),
            ),
          );
    }
    Future<void> act(String id, int back, String type, int minutes) => db
        .into(db.activityRecords)
        .insert(
          ActivityRecordsCompanion.insert(
            activityId: id,
            name: id,
            type: type,
            startDate: day(back).add(const Duration(hours: 8)),
            durationSeconds: minutes * 60,
            trainingLoad: const Value(50),
          ),
        );
    await act('r1', 1, 'running', 50);
    await act('r2', 3, 'running', 40);
    await act('b1', 2, 'cycling', 120);
    await act('old', 40, 'swimming', 60);
    await db
        .into(db.wellnessRecords)
        .insert(
          WellnessRecordsCompanion.insert(
            date: day(3),
            vo2max: const Value(54),
          ),
        );
    await db
        .into(db.athleteThresholds)
        .insert(
          AthleteThresholdsCompanion.insert(
            athleteId: 'self',
            ftpWatts: const Value(260),
          ),
        );

    final s = await loadAthleteSnapshot(db, now: today);
    expect(s.hrv.latest?.$2, 40);
    expect(s.sportMix, [
      (ActivityKind.cycling, const Duration(minutes: 120)),
      (ActivityKind.running, const Duration(minutes: 90)),
    ]);
    expect(s.vo2max, 54);
    expect(s.thresholds?.ftpWatts, 260);
    expect(s.weeks, hasLength(4));
    expect(s.adherence, isNull);
    expect(s.attention, contains(AthleteAlert.lowHrv));
  });
}
