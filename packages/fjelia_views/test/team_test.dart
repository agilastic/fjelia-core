import 'dart:convert';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  final now = DateTime(2026, 12, 19);
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());
  Future<void> activity(String id, String sport, int days, int power) async {
    final start = now.subtract(Duration(days: days));
    await db
        .into(db.activityRecords)
        .insert(
          ActivityRecordsCompanion.insert(
            activityId: id,
            name: id,
            type: sport,
            startDate: start,
            durationSeconds: 600,
            metricsJson: Value(
              jsonEncode([
                for (int i = 0; i <= 600; i++)
                  {
                    't': start.millisecondsSinceEpoch + i * 1000,
                    'w': power,
                    'd': i * 2,
                  },
              ]),
            ),
          ),
        );
  }

  test(
    'packed series, comparison periods, FTP, missing mass and sport boundaries',
    () async {
      await activity('a', 'cycling', 27, 225);
      await activity('b', 'cycling', 28, 280);
      await activity('c', 'cycling', 56, 420);
      await activity('r', 'running', 1, 525);
      await activity('s', 'swimming', 1, 0);
      final p = (await loadTeamProfile(
        db,
        TeamSport.cycling,
        TeamPeriod.days28,
        now: now,
      ))!;
      expect(p.current, [225, 225, 225, 225, null]);
      expect(p.previous, [280, 280, 280, 280, null]);
      expect(p.values(perKg: true), everyElement(isNull));
      const h = TeamHealth(weight: 50, ftp: 200);
      expect(p.values(perKg: true, health: h), [4.5, 4.5, 4.5, 4.5, null, 4]);
      expect(p.values(prior: true, health: h).last, isNull);
      final r = await loadTeamProfile(
        db,
        TeamSport.running,
        TeamPeriod.all,
        now: now,
      );
      expect(r!.current, [200, 500, null, null, null, null]);
      final s = await loadTeamProfile(
        db,
        TeamSport.swimming,
        TeamPeriod.season,
        now: now,
      );
      expect(s!.current, [25, 50, 100, 200, 400, null]);
    },
  );
  test(
    'night and activity summaries respect each scope when reusing cached data',
    () async {
      for (var i = 0; i <= 7; i++) {
        await db
            .into(db.hrvRecords)
            .insert(
              HrvRecordsCompanion.insert(
                date: now.subtract(Duration(days: i)),
                hrvLastNight: Value(i == 0 ? 40 : 50),
                restingHeartRate: Value(i == 0 ? 55 : 48),
                skinTempDelta: const Value(-.3),
              ),
            );
      }
      await db
          .into(db.athleteThresholds)
          .insert(
            AthleteThresholdsCompanion.insert(
              athleteId: 'self',
              estimatedFtp: const Value(230.7),
            ),
          );
      await db
          .into(db.hrZoneSummaries)
          .insert(
            HrZoneSummariesCompanion.insert(
              activityId: 'a',
              definitionId: 1,
              algorithmVersion: 1,
              sport: 'cycling',
              startDate: now,
              elapsedSeconds: 600,
              coveredSeconds: 600,
              zoneSecondsJson: '[100,200,100,50,150]',
              computedAt: now,
            ),
          );
      final d = await loadCommandData(db, 'A', now: now);
      CommandRow row(bool health, bool activities) => commandRowFor(
        d,
        person: 'a',
        name: 'A',
        now: now,
        health: health,
        activities: activities,
      );
      final health = row(true, false);
      expect(health.summary!.health!.hrvChange, closeTo(-20, .001));
      expect(health.summary!.health!.restChange, 7);
      expect(health.summary!.health!.ftp, 231);
      expect(health.summary!.training, isNull);
      expect(
        health.attention.map((a) => a.kind),
        contains(AttentionKind.lowHrv),
      );
      final training = row(false, true);
      expect(training.summary!.training!.zones, [100, 200, 100, 50, 150]);
      expect(training.summary!.health, isNull);
      expect(
        training.attention.map((a) => a.kind),
        isNot(contains(AttentionKind.lowHrv)),
      );
      final later = await loadCommandData(
        db,
        'A',
        now: now.add(const Duration(days: 2)),
      );
      expect(later.summary.health!.hrv, isNull);
    },
  );
}
