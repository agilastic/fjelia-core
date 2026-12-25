import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_data/series_pack.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  late AppDatabase db;
  final now = DateTime(2026, 6, 30, 12);
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> addRun(int daysAgo, {int hr = 133, int peak = 0}) async {
    final start = now.subtract(Duration(days: daysAgo));
    await db
        .into(db.activityRecords)
        .insert(
          ActivityRecordsCompanion.insert(
            activityId: 'r$daysAgo',
            name: 'Run',
            type: 'running',
            startDate: start,
            durationSeconds: 1800,
            metricsJson: Value(
              jsonEncode([
                for (var t = 0; t < 1800; t += 3)
                  {
                    't': start.millisecondsSinceEpoch + t * 1000,
                    'hr': peak > 0 && t > 1700 ? peak : hr,
                    'spd': 2.7,
                    'ele': 50.0,
                  },
              ]),
            ),
          ),
        );
  }

  Future<void> athlete() async {
    for (var d = 0; d < 60; d++) {
      await db
          .into(db.hrvRecords)
          .insert(
            HrvRecordsCompanion.insert(
              date: DateTime(2026, 6, 30 - d),
              restingHeartRate: const Value(50),
            ),
          );
    }
    for (var d = 2; d < 20; d += 3) {
      await addRun(d, peak: 180);
    }
    await db
        .into(db.wellnessRecords)
        .insert(
          WellnessRecordsCompanion.insert(
            date: DateTime(2026, 6, 29),
            vo2max: const Value(47),
            vo2maxCycling: const Value(52),
          ),
        );
  }

  test("the platform's value counts until Fjelia has its own", () async {
    await athlete();
    final before = await loadVo2max(db, day: now);
    expect(before.running!.value, 47);
    expect(before.running!.estimate, isNull);

    expect(await refreshTrainedFitness(db, now: now), isTrue);
    final v = await loadVo2max(db, day: now);
    // 32.4 above rest at (133 - 50) / (180 - 50) of the reserve.
    expect(v.running!.value, closeTo(54.2, .5));
    expect(v.running!.platform, 47);
    expect(v.running!.maxHr, 180);
    expect(v.running!.estimate!.sessions, 6);
    expect(v.cycling!.value, 52, reason: 'no rides: the platform stays');
    expect((await vo2maxHistory(db, Vo2Sport.running)), hasLength(2));
    // Too old to count.
    expect(
      (await loadVo2max(db, day: DateTime(2026, 9, 30))).running!.estimate,
      isNull,
    );
  });

  test('nothing new costs nothing; a new run reads that run alone', () async {
    await athlete();
    await refreshTrainedFitness(db, now: now);
    Future<List<String>> read() async => [
      for (final r
          in await db
              .customSelect(
                'SELECT activity_id FROM session_readings ORDER BY rowid',
              )
              .get())
        r.read<String>('activity_id'),
    ];
    final first = await read();
    expect(await refreshTrainedFitness(db, now: now), isFalse);
    var unpacked = 0;
    onSeriesUnpacked = (_) => unpacked++;
    addTearDown(() => onSeriesUnpacked = null);
    await loadVo2max(db, day: now);
    expect(unpacked, 0, reason: 'showing it reads no samples');
    await addRun(1, peak: 180);
    expect(await refreshTrainedFitness(db, now: now), isTrue);
    expect((await read()).take(6), first);
    expect((await read()).last, 'r1');
    expect((await loadVo2max(db, day: now)).running!.estimate!.sessions, 7);
  });
}
