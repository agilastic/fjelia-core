import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:fjelia_core/services/sync/sync_tables.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_data/sync.dart';
import 'package:fjelia_sync/fjelia_sync.dart' show RelayError;
import 'package:test/test.dart';

import 'link_relay_test.dart' show Device;
import 'message_relay_test.dart' show FakeRelay;

Future<void> _activity(
  AppDatabase db,
  String id, {
  String? metrics,
  String name = 'Run',
}) => db
    .into(db.activityRecords)
    .insertOnConflictUpdate(
      ActivityRecordsCompanion.insert(
        activityId: id,
        name: name,
        type: 'running',
        startDate: DateTime(2026, 12, 2, 7),
        durationSeconds: 3600,
        metricsJson: Value(metrics),
      ),
    );

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late FakeRelay fake;
  late Device phone, mac;
  setUp(() async {
    fake = FakeRelay();
    phone = await Device.make('Alex', fake);
    mac = await phone.another();
    phone.ownDevices = mac.ownDevices = true;
  });

  test('a refused page is sent again from the same cursor', () async {
    await phone.run();
    await mac.run();
    final before = await phone.db.relayCursor(phone.me.personId);
    await _activity(phone.db, 'waiting');
    fake.full.add(mac.me.deviceId);
    await expectLater(phone.run(), throwsA(isA<RelayError>()));
    expect(await phone.db.relayCursor(phone.me.personId), before);
    fake.full.clear();
    await phone.run();
    await mac.run();
    expect(await mac.db.getActivityById('waiting'), isNotNull);
  });

  test('the phone\'s new training reaches its Mac through the relay; what '
      'came before waits for nearby', () async {
    await _activity(phone.db, 'before');
    await phone.run(); // starts at the end of the log
    await mac.run();
    expect(await mac.db.getActivityById('before'), isNull);

    await _activity(phone.db, 'away');
    await phone.run();
    await mac.run();
    expect((await mac.db.getActivityById('away'))?.name, 'Run');
    // The phone can say what went: one change, the activity.
    expect(phone.ownSent, [1]);

    // Nothing goes back: the Mac sends only its own.
    await mac.run();
    final sentBack = fake.seen.length;
    await mac.run();
    expect(fake.seen.length, sentBack);
  });

  test('a recording too large for an envelope goes without its samples; a '
      'change the Mac holds already is not taken again', () async {
    await phone.run();
    // Samples that do not pack small (they are stored packed).
    final noise = math.Random(1);
    await _activity(
      phone.db,
      'long',
      metrics: base64.encode([
        for (var i = 0; i < 1200 * 1024; i++) noise.nextInt(256),
      ]),
    );
    await phone.run();
    await mac.run();
    final row = (await mac.db.getActivityById('long'))!;
    expect(row.metricsJson, isNull);

    // The Mac renamed it since: the phone's older change does not undo it.
    await (mac.db.update(mac.db.activityRecords)
          ..where((t) => t.activityId.equals('long')))
        .write(const ActivityRecordsCompanion(name: Value('Long Run')));
    await phone.db.setRelayCursor(phone.me.personId, 0); // sent again
    await phone.run();
    await mac.run();
    expect((await mac.db.getActivityById('long'))!.name, 'Long Run');
  });

  test(
    'a backlog larger than a run\'s pages for a coach goes in one run',
    () async {
      await phone.run();
      phone.pageSize = 2; // 13 pages, more than the 10 a run for a coach
      for (var i = 0; i < 25; i++) {
        await _activity(phone.db, 'a$i');
      }
      await phone.run();
      await mac.run();
      expect(await mac.db.getActivityById('a24'), isNotNull);
    },
  );

  test('the relay started past what the computer had nearby: the computer '
      'says so, and the gap goes too', () async {
    // Nearby gave the Mac the phone's log up to here.
    await _activity(phone.db, 'before');
    final nearby = await phone.db.syncHeadSeq();
    await mac.db.saveSyncPeer(
      SyncPeer(
        deviceId: 'phone-nearby',
        name: 'iPhone',
        fingerprint: 'f' * 64,
        pairedAt: DateTime(2026, 11, 25),
        categories: {SyncCategory.activities},
        peerLogEpoch: await phone.db.syncLogEpoch(),
        receivedSeq: nearby,
        person: phone.me.personId,
      ),
    );
    // Yesterday's activity, then the relay starts at the log's end.
    await _activity(phone.db, 'yesterday');
    await phone.run();
    await mac.run();
    expect(await mac.db.getActivityById('yesterday'), isNull);

    await mac.run(); // tells the phone how far it has it
    await phone.run(); // takes that, and sends from there next time
    await phone.run();
    await mac.run();
    expect(await mac.db.getActivityById('yesterday'), isNotNull);

    // Told once: the phone does not go back again.
    final cursor = await phone.db.relayCursor(phone.me.personId);
    await mac.run();
    await phone.run();
    expect(await phone.db.relayCursor(phone.me.personId), cursor);

    // An hour on, the Mac tells again (a phone on an older version may
    // have let it pass); the phone, having heard it, stays where it is.
    final told = 'told:phone-nearby';
    await mac.db.setRelayCursor(
      told,
      await mac.db.relayCursor(told),
      at: DateTime.now().subtract(const Duration(hours: 2)),
    );
    final before = fake.seen.length;
    await mac.run();
    expect(fake.seen.length, before + 1);
    await phone.run();
    expect(await phone.db.relayCursor(phone.me.personId), cursor);
  });

  test('back to the phone: a session changed on the Mac', () async {
    await phone.run();
    await mac.run();
    await mac.db
        .into(mac.db.trainingSessions)
        .insert(
          TrainingSessionsCompanion.insert(
            id: 's1',
            planId: 'p',
            athleteId: 'self',
            sessionDate: DateTime(2026, 12, 5),
            sessionNumber: 1,
            weekNumber: 1,
            sport: 'cycling',
            sessionType: 'easy',
            phase: 'base',
            primaryZone: 2,
            title: 'Easy Ride',
            plannedDurationMin: 60,
            plannedTrimp: 50,
            sessionLevel: 2,
          ),
        );
    await mac.run();
    final before = await phone.db.syncHeadSeq();
    await phone.run();
    final s = await (phone.db.select(
      phone.db.trainingSessions,
    )..where((t) => t.id.equals('s1'))).getSingleOrNull();
    expect(s?.title, 'Easy Ride');
    // The phone is told, to follow up as after a nearby sync.
    final [(origin, after)] = phone.ownTaken;
    expect(origin, 'relay:${mac.me.deviceId}');
    expect(after, before);
    final keys = await phone.db.syncKeysFrom(
      'training_sessions',
      origin,
      afterSeq: after,
    );
    expect(keys.single.first, 's1');
  });

  test('switched off, the phone sends nothing of its own; switched on '
      'again, only what is new', () async {
    await phone.run();
    phone.ownDevices = false;
    await _activity(phone.db, 'away');
    await phone.run();
    await mac.run();
    expect(await mac.db.getActivityById('away'), isNull);
    phone.ownDevices = true;
    await phone.run();
    await _activity(phone.db, 'later');
    await phone.run();
    await mac.run();
    expect(await mac.db.getActivityById('away'), isNull);
    expect(await mac.db.getActivityById('later'), isNotNull);
  });

  test('what nearby sync gave the Mac does not go through the relay', () async {
    await phone.run();
    await _activity(phone.db, 'nearby');
    await phone.db.raiseRelayCursor(
      phone.me.personId,
      await phone.db.syncHeadSeq(),
    );
    await phone.run();
    await mac.run();
    expect(await mac.db.getActivityById('nearby'), isNull);
  });
}
