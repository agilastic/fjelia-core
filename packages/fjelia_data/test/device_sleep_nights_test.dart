import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:test/test.dart';

/// Each device keeps its own sleep night whole; the day shows the night of
/// the highest-ranked device that has one, whatever the order of writes.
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

  Future<void> night(
    String source,
    int minutes, {
    String phase = 'light',
    double? score,
  }) => db.upsertSleep(
    SleepRecordsCompanion(
      date: Value(day),
      totalSleepSeconds: Value(minutes * 60),
      deepSleepSeconds: const Value(0),
      remSleepSeconds: const Value(0),
      lightSleepSeconds: Value(minutes * 60),
      awakeSleepSeconds: const Value(0),
      sleepStart: Value(DateTime(2026, 12, 11, 23, 40)),
      sleepEnd: Value(
        DateTime(2026, 12, 11, 23, 40).add(Duration(minutes: minutes)),
      ),
      phasesJson: Value('[{"p":"$phase"}]'),
      sleepScore: Value.absentIfNull(score),
      source: Value(source),
    ),
  );

  Future<Map<String, DeviceSleepNight>> own() async => {
    for (final n in await db.select(db.deviceSleepNights).get()) n.source: n,
  };

  for (final h10First in [true, false]) {
    test('each device keeps its night; the leader shows '
        '(${h10First ? 'H10' : 'Garmin'} written first)', () async {
      order = ['fjelia_ecg', 'garmin_api'];
      if (h10First) {
        await night('fjelia_ecg', 500, phase: 'deep');
        await night('garmin_api', 510, score: 80);
      } else {
        await night('garmin_api', 510, score: 80);
        await night('fjelia_ecg', 500, phase: 'deep');
      }
      final shown = (await db.getSleepForDate(day))!;
      expect(shown.totalSleepSeconds, 500 * 60);
      expect(shown.phasesJson, contains('deep'));
      // The H10 has no score: Garmin's, the next device with one.
      expect(shown.sleepScore, 80);
      final origins = await db.getMetricOrigins('sleep_records', day);
      expect(origins['phases_json']?.source, 'fjelia_ecg');
      expect(origins['sleep_score']?.source, 'garmin_api');

      final nights = await own();
      expect(nights['fjelia_ecg']!.totalSleepSeconds, 500 * 60);
      expect(nights['fjelia_ecg']!.kind, 'derived');
      expect(nights['garmin_api']!.totalSleepSeconds, 510 * 60);
      expect(nights['garmin_api']!.kind, 'measured');
    });
  }

  test('a change of order shows the other device\'s night, whole', () async {
    order = ['whoop', 'garmin_api', 'fjelia_ecg'];
    await night('garmin_api', 510, phase: 'rem');
    await night('whoop', 440, phase: 'deep');
    await night('fjelia_ecg', 500, phase: 'awake');
    expect((await db.getSleepForDate(day))!.totalSleepSeconds, 440 * 60);

    for (final (first, minutes, phase) in [
      ('garmin_api', 510, 'rem'),
      ('fjelia_ecg', 500, 'awake'),
      ('whoop', 440, 'deep'),
    ]) {
      order = [first, ...order.where((s) => s != first)];
      await db.reapplyHrvNightPriority();
      final shown = (await db.getSleepForDate(day))!;
      expect(shown.totalSleepSeconds, minutes * 60, reason: first);
      expect(shown.phasesJson, contains(phase), reason: first);
    }
  });

  test('a device writing its night again replaces only its own', () async {
    order = ['garmin_api', 'whoop'];
    await night('garmin_api', 510);
    await night('whoop', 440);
    await night('whoop', 450);
    final nights = await own();
    expect(nights['whoop']!.totalSleepSeconds, 450 * 60);
    expect(nights['garmin_api']!.totalSleepSeconds, 510 * 60);
  });

  test('migration to 83 keeps the night shown under its device', () async {
    final dir = Directory.systemTemp.createTempSync('device_sleep');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/app.db');
    var old = AppDatabase(NativeDatabase(file));
    final t = day.millisecondsSinceEpoch ~/ 1000;
    await old.customStatement(
      'INSERT INTO sleep_records (date, total_sleep_seconds, '
      'deep_sleep_seconds, rem_sleep_seconds, light_sleep_seconds, '
      "awake_sleep_seconds, phases_json, source) VALUES (?, 30060, 0, 0, "
      "30060, 0, '[]', 'mixed')",
      [t],
    );
    await old.customStatement(
      'INSERT INTO summary_metric_origins (summary_table, date, metric, '
      "source, quality, updated_at) VALUES ('sleep_records', ?, "
      "'total_sleep_seconds', 'garmin_api', 'observed', ?)",
      [t, t],
    );
    await old.customStatement('DROP TABLE device_sleep_nights');
    await old.customStatement('PRAGMA user_version = 82');
    await old.close();

    old = AppDatabase(NativeDatabase(file));
    addTearDown(old.close);
    final rows = await old.select(old.deviceSleepNights).get();
    expect(rows.single.source, 'garmin_api');
    expect(rows.single.totalSleepSeconds, 30060);
    expect(rows.single.kind, 'measured');
  });
}
