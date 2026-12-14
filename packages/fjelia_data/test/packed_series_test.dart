import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_core/services/sync/sync_change.dart';
import 'package:fjelia_data/sync.dart';
import 'package:test/test.dart';

void main() {
  final samples = jsonEncode([
    for (var t = 0; t < 600; t++) {'t': t, 'hr': 130 + t % 9, 'w': 200.0},
  ]);

  Future<AppDatabase> open() async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.installSync();
    return db;
  }

  Future<String> rawMetrics(AppDatabase db) async =>
      (await db
              .customSelect('SELECT metrics_json AS m FROM activity_records')
              .getSingle())
          .read<String>('m');

  test('samples are stored packed and read as JSON', () async {
    final db = await open();
    await db
        .into(db.activityRecords)
        .insert(
          ActivityRecordsCompanion.insert(
            activityId: 'ride',
            name: 'Ride',
            type: 'cycling',
            startDate: DateTime(2026, 12, 1, 9),
            durationSeconds: 600,
            metricsJson: Value(samples),
            gpxJson: const Value('[[52.1,9.7],[52.2,9.8]]'),
          ),
        );
    final stored = await rawMetrics(db);
    expect(stored, startsWith('fj1:'));
    expect(stored.length, lessThan(samples.length ~/ 6));
    final row = await db.select(db.activityRecords).getSingle();
    expect(jsonDecode(row.metricsJson!), jsonDecode(samples));
    expect(row.gpxJson, '[[52.1,9.7],[52.2,9.8]]');
    // As the analyses read it.
    final a = db.activityRecords;
    final only = await (db.selectOnly(
      a,
    )..addColumns([a.metricsJson])).getSingle();
    expect(
      jsonDecode(only.readWithConverter<String?, String>(a.metricsJson)!),
      jsonDecode(samples),
    );
  });

  test(
    'JSON stored before (an old backup) is packed without logging',
    () async {
      final db = await open();
      await db
          .into(db.activityRecords)
          .insert(
            ActivityRecordsCompanion.insert(
              activityId: 'run',
              name: 'Run',
              type: 'running',
              startDate: DateTime(2026, 12, 1, 9),
              durationSeconds: 600,
            ),
          );
      await db.customStatement('UPDATE sync_state SET applying = 1');
      await db.customStatement('UPDATE activity_records SET metrics_json = ?', [
        samples,
      ]);
      await db.customStatement('UPDATE sync_state SET applying = 0');
      final logged = await db.syncPendingCount(0);
      // Read as it is meanwhile.
      expect(
        jsonDecode(
          (await db.select(db.activityRecords).getSingle()).metricsJson!,
        ),
        jsonDecode(samples),
      );
      await db.packActivitySeries();
      expect(await rawMetrics(db), startsWith('fj1:'));
      expect(await db.syncPendingCount(0), logged);
    },
  );

  test('a restore keeps the sync ids the other devices know', () async {
    final db = await open();
    Future<void> night() => db
        .into(db.sleepRecords)
        .insert(
          SleepRecordsCompanion.insert(
            id: const Value(7),
            date: DateTime(2026, 12, 12),
            totalSleepSeconds: 25000,
            deepSleepSeconds: 5000,
            remSleepSeconds: 5000,
            lightSleepSeconds: 15000,
            awakeSleepSeconds: 600,
          ),
        );
    await night();
    final saved = await db.syncRowIdsForBackup();
    final before = saved.single['sync_id'];
    // A restore: the rows go and come back, with new ids.
    await db.customStatement('DELETE FROM sleep_records');
    await night();
    expect((await db.syncRowIdsForBackup()).single['sync_id'], isNot(before));
    await db.keepSyncRowIds(saved);
    expect((await db.syncRowIdsForBackup()).single['sync_id'], before);
    final log = await db.syncChangesSince(0);
    expect(
      [for (final c in log) (c.key.single, c.op)],
      [(before, SyncOp.upsert)],
    );
  });
}
