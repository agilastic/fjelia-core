import 'dart:async';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_core/services/sync/sync_tables.dart';
import 'package:fjelia_data/messages.dart';
import 'package:fjelia_sync/fjelia_sync.dart';
import 'package:test/test.dart';

import 'pairing_test.dart' show MemoryStore;

/// A device with its person, as an app sets it up.
class Side {
  Side(this.name);
  final String name;
  final db = AppDatabase(NativeDatabase.memory());
  final store = MemoryStore();
  PersonIdentity? me;
  late PersonSide person;

  Future<PersonSide> start() async {
    me = (await PersonIdentity.create(
      store,
      deviceName: name,
      platform: 'test',
    )).identity;
    await db.installMessages();
    await db.savePerson(
      MessagePerson(person: me!.personId, name: name, role: PersonRole.self),
    );
    return person = PersonSide(
      db: db,
      store: store,
      identity: () => me,
      name: () => name,
      onChanged: (i) => me = i,
    );
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final phoneIdentity = DeviceIdentity.generate();
  final macIdentity = DeviceIdentity.generate();

  Future<(SyncServer, SyncClient)> connect(
    Side mac,
    Side phone, {
    AppDatabase Function(SyncPeer peer)? databaseOf,
    int pageSize = 200,
  }) async {
    final server = SyncServer(
      db: mac.db,
      identity: macIdentity,
      name: mac.name,
      port: 0,
      person: await mac.start(),
      databaseOf: databaseOf,
    );
    await server.start();
    addTearDown(server.stop);
    final client = SyncClient(
      db: phone.db,
      identity: phoneIdentity,
      name: phone.name,
      secrets: MemoryStore(),
      person: await phone.start(),
      pageSize: pageSize,
    );
    return (server, client);
  }

  test('a coach and an athlete meet at the sync', () async {
    final coach = Side('Kim'), ana = Side('Ana');
    final (server, phone) = await connect(coach, ana);
    final peer = await phone.pair(
      await server.offerPairing(hosts: ['127.0.0.1'], role: PeerRole.athlete),
    );
    await phone.sync(peer);
    final [athlete] = await coach.db.people(role: PersonRole.athlete);
    expect((athlete.name, athlete.person), ('Ana', ana.me!.personId));
    expect(athlete.deviceList, isNotNull);
    final [kim] = await ana.db.people(role: PersonRole.coach);
    expect((kim.name, kim.person), ('Kim', coach.me!.personId));
    // Each side's profile came along, signed.
    expect(kim.profileVersion, greaterThan(0));
    expect(athlete.profileVersion, greaterThan(0));
  });

  test('a coach and an athlete paired today become a link', () async {
    final coach = Side('Kim'), ana = Side('Ana');
    final (server, phone) = await connect(coach, ana);
    final peer = await phone.pair(
      await server.offerPairing(hosts: ['127.0.0.1'], role: PeerRole.athlete),
    );
    await phone.sync(peer);
    final [atCoach] = await coach.db.syncLinks();
    final [atAthlete] = await ana.db.syncLinks();
    expect(atCoach.id, atAthlete.id);
    expect(
      (atCoach.coach, atCoach.athlete),
      (coach.me!.personId, ana.me!.personId),
    );
    expect(atCoach.active, isTrue);
    // It shares what the pairing shared before.
    expect(atAthlete.scopes, peer.categories);
    final link = CoachLink.fromStored(
      atAthlete,
      coachKey: coach.me!.person.spki,
      athleteKey: ana.me!.person.spki,
    )!;
    expect(link.scopes, peer.categories);
    // The computer knows whose device the phone is.
    final [phoneAtMac] = await coach.db.syncPeers();
    expect(phoneAtMac.person, ana.me!.personId);
    // A second sync keeps the one link.
    await phone.sync(peer);
    expect(await coach.db.syncLinks(), hasLength(1));
    expect(await ana.db.syncLinks(), hasLength(1));
  });

  test('an athlete\'s own computer joins the phone\'s person', () async {
    final mac = Side('Ana'), phone = Side('Ana');
    final (server, client) = await connect(mac, phone);
    final macDevice = mac.me!.deviceId;
    final peer = await client.pair(
      await server.offerPairing(hosts: ['127.0.0.1']),
    );
    await client.sync(peer);
    expect(mac.me!.personId, phone.me!.personId);
    expect(mac.me!.deviceId, macDevice);
    expect(phone.me!.list.devices.map((d) => d.id), contains(macDevice));
    expect(mac.me!.list.version, phone.me!.list.version);
    expect((await mac.db.self())!.person, phone.me!.personId);
    expect(await mac.db.people(), hasLength(1));
    // One's own computer is no link.
    expect(await mac.db.syncLinks(), isEmpty);
    expect(await phone.db.syncLinks(), isEmpty);
    // It survives a restart.
    expect(
      (await PersonIdentity.load(mac.store))!.personId,
      phone.me!.personId,
    );
    // A second sync changes nothing.
    final version = phone.me!.list.version;
    await client.sync(peer);
    expect(phone.me!.list.version, version);

    // What nearby sync gave the other of one's own devices does not go
    // through the relay as well: both relay cursors move on.
    final me = phone.me!.personId;
    await phone.db
        .into(phone.db.activityRecords)
        .insert(
          ActivityRecordsCompanion.insert(
            activityId: 'run',
            name: 'Run',
            type: 'running',
            startDate: DateTime(2026, 12, 2),
            durationSeconds: 600,
          ),
        );
    final ownHead = await phone.db.syncHeadSeq();
    await mac.db
        .into(mac.db.trainingPlans)
        .insert(
          TrainingPlansCompanion.insert(
            id: 'p',
            athleteId: 'self',
            startDate: DateTime(2026, 12, 1),
            endDate: DateTime(2027, 2, 1),
            status: 'active',
            generatedAt: DateTime(2026, 12, 1),
          ),
        );
    await client.sync(peer); // the phone takes the plan
    await client.sync(peer); // and says it has it
    expect(await phone.db.relayCursor(me), ownHead);
    expect(await mac.db.relayCursor(me), greaterThan(0));
  });

  test('a change that came both nearby and through the relay does not go '
      'back and forth', () async {
    final mac = Side('Ana'), phone = Side('Ana');
    final (server, client) = await connect(mac, phone);
    final peer = await client.pair(
      await server.offerPairing(hosts: ['127.0.0.1']),
    );
    await client.sync(peer); // joined: the computer is the phone's own
    await phone.db
        .into(phone.db.activityRecords)
        .insert(
          ActivityRecordsCompanion.insert(
            activityId: 'run',
            name: 'Run',
            type: 'running',
            startDate: DateTime(2026, 12, 2),
            durationSeconds: 600,
          ),
        );
    await client.sync(peer);
    // The same change reached the computer through the relay as well,
    // under the phone's relay name.
    final mine = await phone.db.syncChangesSince(0);
    await mac.db.applySyncChanges(
      mine,
      fromDevice: 'relay:${phone.me!.deviceId}',
    );
    await client.sync(peer);
    final phoneHead = await phone.db.syncHeadSeq();
    final macHead = await mac.db.syncHeadSeq();
    await client.sync(peer);
    await client.sync(peer);
    expect(await phone.db.syncHeadSeq(), phoneHead);
    expect(await mac.db.syncHeadSeq(), macHead);
  });

  test('the network goes halfway: the relay goes on from the last page '
      'the own computer took', () async {
    final mac = Side('Ana'), phone = Side('Ana');
    final (server, client) = await connect(mac, phone, pageSize: 1);
    final peer = await client.pair(
      await server.offerPairing(hosts: ['127.0.0.1']),
    );
    await client.sync(peer); // joined: the computer is the phone's own
    final me = phone.me!.personId;
    final start = await phone.db.syncHeadSeq();
    for (final id in ['a', 'b', 'c']) {
      await phone.db
          .into(phone.db.activityRecords)
          .insert(
            ActivityRecordsCompanion.insert(
              activityId: id,
              name: id,
              type: 'running',
              startDate: DateTime(2026, 12, 2),
              durationSeconds: 600,
            ),
          );
    }
    var pages = 0;
    await expectLater(
      client.sync(
        peer,
        onPage: (_) {
          if (++pages == 1) unawaited(server.stop());
        },
      ),
      throwsA(anything),
    );
    expect(await phone.db.relayCursor(me), greaterThan(start));
    expect(
      await phone.db.relayCursor(me),
      lessThan(await phone.db.syncHeadSeq()),
    );
  });

  test('the link decides what passes, both ways, until it ends', () async {
    final coach = Side('Kim'), ana = Side('Ana');
    final (server, phone) = await connect(coach, ana);
    final peer = await phone.pair(
      await server.offerPairing(hosts: ['127.0.0.1'], role: PeerRole.athlete),
    );
    final day = DateTime.utc(2026, 11, 3);
    Future<void> run(AppDatabase db, String id) => db
        .into(db.activityRecords)
        .insert(
          ActivityRecordsCompanion.insert(
            activityId: id,
            name: id,
            type: 'running',
            startDate: day,
            durationSeconds: 3600,
          ),
        );
    Future<void> away(AppDatabase db, String kind) => db
        .into(db.absences)
        .insert(
          AbsencesCompanion.insert(
            kind: kind,
            startDay: day,
            endDay: day,
            createdAt: day,
          ),
        );
    Future<List<String>> absences(AppDatabase db) async => [
      for (final a in await db.select(db.absences).get()) a.kind,
    ];

    await run(ana.db, 'a1');
    await away(ana.db, 'vacation');
    await phone.sync(peer);
    expect(await coach.db.getActivityById('a1'), isNotNull);
    expect(await absences(coach.db), ['vacation']);

    // Ana keeps the plan to herself from now on.
    final [link] = await ana.person.book.links();
    final narrowed = await ana.person.book.changeSharing(link.id, {
      SyncCategory.activities,
    });
    expect(narrowed!.scopes, {SyncCategory.activities});
    expect(
      await coach.person.book.changeSharing(link.id, {...shareableScopes}),
      isNull,
    );
    await run(ana.db, 'a2');
    await away(ana.db, 'injury');
    await away(coach.db, 'camp');
    await phone.sync(peer);
    expect(await coach.db.getActivityById('a2'), isNotNull);
    expect(await absences(coach.db), isNot(contains('injury')));
    expect(await absences(ana.db), isNot(contains('camp')));
    // The coach learnt the new sharing at that sync.
    expect((await coach.db.syncLink(link.id))!.scopes, {
      SyncCategory.activities,
    });

    // The coach ends it: nothing new passes, and the pairing does not
    // start another link.
    expect((await coach.person.book.endLink(link.id))!.active, isFalse);
    await run(ana.db, 'a3');
    await phone.sync(peer);
    expect((await ana.db.syncLink(link.id))!.active, isFalse);
    expect(await coach.db.getActivityById('a3'), isNull);
    await run(ana.db, 'a4');
    await phone.sync(peer);
    expect(await coach.db.getActivityById('a4'), isNull);
    expect(await ana.db.syncLinks(), hasLength(1));
    expect(await coach.db.syncLinks(), hasLength(1));
  });

  test('the computer knows whose phone it is before any change', () async {
    final coach = Side('Kim'), ana = Side('Ana');
    final asked = <String?>[];
    final (server, phone) = await connect(
      coach,
      ana,
      databaseOf: (peer) {
        asked.add(peer.person);
        return coach.db;
      },
    );
    final peer = await phone.pair(
      await server.offerPairing(hosts: ['127.0.0.1'], role: PeerRole.athlete),
    );
    await phone.sync(peer);
    expect(asked, isNotEmpty);
    expect(asked.toSet(), {ana.me!.personId});
  });
}
