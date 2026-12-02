import 'dart:typed_data';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:fjelia_core/services/sync/sync_tables.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_data/relay_wants.dart';
import 'package:fjelia_data/plan_news.dart';
import 'package:fjelia_data/messages.dart';
import 'package:fjelia_data/sync.dart';
import 'package:fjelia_sync/src/identity/link.dart';
import 'package:fjelia_sync/src/identity/change_relay.dart';
import 'package:fjelia_sync/src/identity/link_book.dart';
import 'package:fjelia_sync/src/identity/message_relay.dart';
import 'package:fjelia_sync/src/identity/person.dart';
import 'package:fjelia_sync/src/identity/profile.dart';
import 'package:fjelia_sync/src/identity/relay_client.dart';
import 'package:test/test.dart';

import 'identity_person_test.dart' show Memory;
import 'message_relay_test.dart' show FakeRelay;

/// One device of a person, with its links and the relay.
class Device {
  Device._(this.db, this.store, this.me, this.fake, this.name);
  final AppDatabase db;
  final Memory store;
  PersonIdentity me;
  final FakeRelay fake;
  final String name;

  late final book = LinkBook(db, () => me);

  /// Whether this device's own data also goes to its person's other
  /// devices through the relay.
  bool ownDevices = false;

  /// Changes per envelope.
  int pageSize = 200;

  /// What the relay reported taking from the own devices: origin and the
  /// log position before.
  final ownTaken = <(String, int)>[];

  /// What the relay reported sending to the own devices, in order.
  final ownSent = <int>[];

  /// On a coach's computer, each athlete's data in a database of its own.
  final athleteDbs = <String, AppDatabase>{};
  AppDatabase? databaseOf(String athlete) => athlete == me.personId
      ? db
      : athleteDbs[athlete] ??= AppDatabase(NativeDatabase.memory());
  late final client = RelayClient(
    Uri.parse('https://relay.test'),
    transport: fake.call,
  );
  MessageRelay get relay => MessageRelay(
    db,
    me,
    client,
    store,
    links: book,
    changes: ChangeRelay(
      me: me,
      book: book,
      databaseOf: databaseOf,
      ownDevices: ownDevices,
      onOwnSent: ownSent.add,
      onOwnTaken: (origin, after) => ownTaken.add((origin, after)),
      pageSize: pageSize,
    ),
  );

  static Future<Device> make(String name, FakeRelay fake) async {
    final store = Memory();
    final me = (await PersonIdentity.create(
      store,
      deviceName: '$name device',
      platform: 'ios',
    )).identity;
    final db = AppDatabase(NativeDatabase.memory());
    await db.installMessages();
    await db.installSync();
    await db.savePerson(
      MessagePerson(person: me.personId, name: name, role: PersonRole.self),
    );
    return Device._(db, store, me, fake, name);
  }

  /// A second device of this person, as joining nearby leaves it.
  Future<Device> another() async {
    final other = await Device.make(name, fake);
    me.list = me.list.adding(
      other.me.list.device(other.me.deviceId)!,
      DateTime.now(),
    );
    await me.saveList(store);
    other.me = (await other.me.adopt(
      other.store,
      personKey: me.person.scalarHex,
      signed: me.signedList,
    ))!;
    await other.db.savePerson(
      MessagePerson(person: me.personId, name: name, role: PersonRole.self),
    );
    return other;
  }

  Future<void> run() => relay.run();
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('a coach links an athlete from afar, and both of the coach\'s '
      'devices know it', () async {
    final fake = FakeRelay();
    final mac = await Device.make('Kim', fake);
    final ipad = await mac.another();
    final ana = await Device.make('Ana', fake);
    final eve = await Device.make('Eve', fake);
    for (final d in [mac, ipad, ana, eve]) {
      await d.run(); // lists up
    }

    final invite = await mac.book.invite('Kim');
    final read = LinkInvite.parse(invite.toUri().toString())!;
    final coachList = (await ana.client.list(read.coach))!;
    // A list that is not the inviting coach's is refused.
    expect(await ana.book.answer(read, eve.me.signedList, name: 'Ana'), isNull);
    final code = (await ana.book.answer(read, coachList, name: 'Ana'))!;
    expect(code, matches(RegExp(r'^\d{6}$')));
    await ana.run();
    // Someone else who got hold of the invitation comes second.
    await eve.book.answer(read, coachList, name: 'Eve');
    await eve.run();

    // Nothing is shared before the coach accepts.
    expect(await ana.db.syncLinks(), isEmpty);
    await mac.run();
    final [request] = await mac.book.requests();
    expect(request.athlete, ana.me.personId);
    expect(request.name, 'Ana');
    expect(request.code, code);
    expect(request.scopes, defaultLinkScopes);
    expect(await mac.db.syncLinks(), isEmpty);

    final link = (await mac.book.accept(request.token))!;
    expect(link.active, isTrue);
    expect(await mac.book.requests(), isEmpty);
    // The same invitation cannot be accepted twice.
    expect(await mac.book.accept(request.token), isNull);
    await mac.run();
    await ana.run();
    await ipad.run();
    for (final d in [ana, mac, ipad]) {
      final [l] = await d.book.links();
      expect(l.id, link.id);
      expect(l.scopes, defaultLinkScopes);
    }
    final [athlete] = await ipad.db.people(role: PersonRole.athlete);
    expect(athlete.person, ana.me.personId);
    final [kim] = await ana.db.people(role: PersonRole.coach);
    expect((kim.person, kim.name), (mac.me.personId, 'Kim'));
    expect(await eve.db.syncLinks(), isEmpty);

    // Ana shares her health; both of the coach's devices learn it.
    await ana.book.changeSharing(link.id, {
      ...defaultLinkScopes,
      SyncCategory.health,
    });
    await ana.run();
    await mac.run();
    await ipad.run();
    for (final d in [mac, ipad]) {
      final l = (await d.book.links()).single;
      expect(l.scopes, contains(SyncCategory.health));
      expect(l.aiAllowed, isFalse, reason: 'off until the athlete says so');
    }

    // Ana lets FjeliaAI analyse it for Kim; the scopes stay.
    await ana.book.changeSharing(link.id, {
      ...defaultLinkScopes,
      SyncCategory.health,
    }, ai: true);
    await ana.run();
    await mac.run();
    final allowed = (await mac.book.links()).single;
    expect(allowed.aiAllowed, isTrue);
    expect(allowed.scopes, contains(SyncCategory.health));
    // Narrowing the scopes later keeps her answer on AI.
    await ana.book.changeSharing(link.id, defaultLinkScopes);
    await ana.run();
    await mac.run();
    expect((await mac.book.links()).single.aiAllowed, isTrue);

    // The coach ends it from the iPad.
    final ended = (await ipad.book.endLink(link.id, forget: true))!;
    // Only an athlete can ask for their data to be deleted.
    expect((ended.active, ended.forgetAsked), (false, false));
    await ipad.run();
    await ana.run();
    await mac.run();
    for (final d in [ana, mac, ipad]) {
      expect((await d.book.links()).single.active, isFalse);
    }
  });

  test('a listed coach: anyone may ask, each asking waits for a yes', () async {
    final fake = FakeRelay();
    final kim = await Device.make('Kim', fake);
    final ana = await Device.make('Ana', fake);
    final ben = await Device.make('Ben', fake);
    final eve = await Device.make('Eve', fake);
    for (final d in [kim, ana, ben, eve]) {
      await d.run();
    }
    final listed = await kim.book.standingInvite('Kim');
    expect((await kim.book.standingInvite('Kim')).token, listed.token);
    for (final (d, name) in [(ana, 'Ana'), (ben, 'Ben')]) {
      await d.book.answer(
        listed,
        (await d.client.list(kim.me.personId))!,
        name: name,
        note: name == 'Ana' ? 'First 70.3 in June' : '',
      );
      await d.run();
    }
    await kim.run();
    final asked = await kim.book.requests();
    expect({for (final r in asked) r.name}, {'Ana', 'Ben'});
    // Each sees the same code as the coach.
    final anaAsked = asked.firstWhere((r) => r.name == 'Ana');
    expect(anaAsked.note, 'First 70.3 in June');
    expect(asked.firstWhere((r) => r.name == 'Ben').note, isEmpty);
    expect(anaAsked.code, listed.code(ana.me.personId));
    expect(await kim.book.accept(anaAsked.token), isNotNull);
    await kim.run();
    await ana.run();
    expect((await ana.book.links()).single.active, isTrue);
    expect((await kim.book.requests()).single.name, 'Ben');

    // Unlisted: nobody new gets through; Ben's asking still waits.
    await kim.book.endStandingInvite();
    await eve.book.answer(
      listed,
      (await eve.client.list(kim.me.personId))!,
      name: 'Eve',
    );
    await eve.run();
    await kim.run();
    expect({for (final r in await kim.book.requests()) r.name}, {'Ben'});
  });

  test('an old invitation cannot be answered', () async {
    final fake = FakeRelay();
    final coach = await Device.make('Kim', fake);
    final ana = await Device.make('Ana', fake);
    await coach.run();
    await ana.run();
    final invite = await coach.book.invite(
      'Kim',
      now: DateTime.now().subtract(const Duration(days: 15)),
    );
    await ana.book.answer(
      invite,
      (await ana.client.list(coach.me.personId))!,
      name: 'Ana',
    );
    await ana.run();
    await coach.run();
    expect(await coach.book.requests(), isEmpty);
  });

  test('a stranger cannot write while no invitation waits', () async {
    final fake = FakeRelay();
    final coach = await Device.make('Kim', fake);
    final eve = await Device.make('Eve', fake);
    await coach.run();
    await eve.run();
    final invite = await coach.book.invite('Kim');
    await coach.book.decline(invite.token);
    await eve.book.answer(
      invite,
      (await eve.client.list(coach.me.personId))!,
      name: 'Eve',
    );
    await eve.run();
    await coach.run();
    expect(await coach.book.requests(), isEmpty);
    expect(await coach.book.expectsStrangers(), isFalse);
  });

  test('names and photos: each person\'s own, and the coach\'s private '
      'names for athletes', () async {
    final fake = FakeRelay();
    final mac = await Device.make('Kims-MacBook-Pro', fake);
    final ipad = await mac.another();
    final ana = await Device.make('Ana', fake);
    for (final d in [mac, ipad, ana]) {
      await d.run();
    }
    final invite = await mac.book.invite('Kim');
    await ana.book.answer(
      invite,
      (await ana.client.list(mac.me.personId))!,
      name: 'Ana',
    );
    await ana.run();
    await mac.run();
    await mac.book.accept((await mac.book.requests()).single.token);
    await mac.run();
    await ana.run();
    await mac.run();
    // With the link, each side got the other's profile.
    expect(
      (await ana.db.people(role: PersonRole.coach)).single.name,
      'Kims-MacBook-Pro',
    );

    // The coach names themself and adds a photo; Ana and the iPad see it.
    final photo = Uint8List.fromList(List.filled(1000, 7));
    await mac.book.publishProfile(name: 'Kim Berg', photo: photo);
    await mac.run();
    await ana.run();
    await ipad.run();
    final kim = (await ana.db.people(role: PersonRole.coach)).single;
    expect((kim.name, kim.photo?.length), ('Kim Berg', 1000));
    expect((await ipad.db.self())!.name, 'Kim Berg');
    // Too big a photo is not made.
    expect(
      () => mac.book.publishProfile(
        name: 'Kim',
        photo: Uint8List(maxProfilePhotoBytes + 1),
      ),
      throwsArgumentError,
    );

    // The coach's own name for Ana reaches the iPad, not Ana.
    await mac.book.setNickname(ana.me.personId, 'Ana – U23');
    await mac.run();
    await ipad.run();
    await ana.run();
    expect(
      (await ipad.db.people(role: PersonRole.athlete)).single.shownName,
      'Ana – U23',
    );
    expect((await ana.db.self())!.nickname, isNull);
    expect((await mac.db.people(role: PersonRole.athlete)).single.name, 'Ana');

    // Nobody else can sign a name for Kim.
    final forged = Profile(
      person: mac.me.personId,
      name: 'Not Kim',
      version: 1 << 50,
    );
    expect(() => forged.signed(ana.me.person), throwsArgumentError);
    final signedByAna = {
      ...forged.signed(mac.me.person),
      'sig': (Profile(
        person: ana.me.personId,
        name: 'x',
        version: 1,
      ).signed(ana.me.person))['sig']!,
    };
    expect(await ana.book.takeProfile(signedByAna, mac.me.personId), isFalse);
    expect(
      (await ana.db.people(role: PersonRole.coach)).single.name,
      'Kim Berg',
    );
  });

  test(
    'training data both ways through the relay, as the link shares it',
    () async {
      final fake = FakeRelay();
      final mac = await Device.make('Kim', fake);
      final ana = await Device.make('Ana', fake);
      await mac.run();
      await ana.run();
      final invite = await mac.book.invite('Kim');
      await ana.book.answer(
        invite,
        (await ana.client.list(mac.me.personId))!,
        name: 'Ana',
      );
      await ana.run();
      await mac.run();
      final link = (await mac.book.accept(
        (await mac.book.requests()).single.token,
      ))!;
      await mac.run();
      await ana.run();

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
      AppDatabase coachCopy() => mac.athleteDbs[ana.me.personId]!;

      // Ana's run and her week off reach Kim's copy of her data, and her
      // own data never rings anyone as a plan change.
      await run(ana.db, 'a1');
      await away(ana.db, 'vacation');
      final quiet = fake.planAlerts;
      await ana.run();
      expect(fake.planAlerts, quiet);
      await mac.run();
      expect(await coachCopy().getActivityById('a1'), isNotNull);
      expect(await absences(coachCopy()), ['vacation']);
      expect(
        (await coachCopy().relayTimes(ana.me.personId)).received,
        isNotNull,
      );

      // A recording reaches Kim only when Kim asks for it: the summary
      // first, the samples and the route when opened.
      await ana.db
          .into(ana.db.activityRecords)
          .insert(
            ActivityRecordsCompanion.insert(
              activityId: 'a9',
              name: 'Long run',
              type: 'running',
              startDate: day,
              durationSeconds: 7200,
              metricsJson: const Value('{"hr":[120,130]}'),
              gpxJson: const Value('[[47.1,11.2]]'),
            ),
          );
      await ana.run();
      await mac.run();
      final summary = (await coachCopy().getActivityById('a9'))!;
      expect(summary.durationSeconds, 7200);
      expect(summary.metricsJson, isNull);
      expect(summary.gpxJson, isNull);
      await mac.book.db.wantRecording(ana.me.personId, 'a9');
      await mac.run();
      await ana.run(); // takes the ask
      await ana.run(); // answers it
      await mac.run();
      final whole = (await coachCopy().getActivityById('a9'))!;
      expect(whole.metricsJson, '{"hr":[120,130]}');
      expect(whole.gpxJson, '[[47.1,11.2]]');
      expect(await ana.db.wantsIn(mac.me.personId), isEmpty);

      // Kim plans a camp for her; it reaches Ana, and nothing comes back.
      await away(coachCopy(), 'camp');
      await mac.run();
      final before = fake.seen.length;
      await ana.run();
      expect(await absences(ana.db), containsAll(['vacation', 'camp']));
      await mac.run();
      await ana.run();
      expect(fake.seen.length, before, reason: 'no echo either way');

      // Kim adds a session, then moves it: Ana is told what changed, and
      // her phone rang for it.
      Future<void> plan(AppDatabase db, DateTime on) => db
          .into(db.trainingSessions)
          .insertOnConflictUpdate(
            TrainingSessionsCompanion.insert(
              id: 's1',
              planId: 'p',
              athleteId: 'self',
              sessionDate: on,
              sessionNumber: 1,
              weekNumber: 1,
              sport: 'running',
              sessionType: 'intervals',
              phase: 'build',
              primaryZone: 4,
              title: 'Hill repeats',
              plannedDurationMin: 60,
              plannedTrimp: 80,
              sessionLevel: 3,
            ),
          );
      final rang = fake.planAlerts;
      await plan(coachCopy(), DateTime(2026, 12, 1));
      await mac.run();
      await ana.run();
      expect(fake.planAlerts, greaterThan(rang));
      final [added] = await ana.db.unseenPlanNews();
      expect(
        (added.kind, added.title, added.coach),
        (PlanNewsKind.added, 'Hill repeats', mac.me.personId),
      );
      expect(added.to, DateTime(2026, 12, 1));
      await ana.db.markPlanNewsSeen();
      await plan(coachCopy(), DateTime(2026, 12, 2));
      await mac.run();
      await ana.run();
      final [moved] = await ana.db.unseenPlanNews();
      expect(
        (moved.kind, moved.from, moved.to),
        (PlanNewsKind.moved, DateTime(2026, 12, 1), DateTime(2026, 12, 2)),
      );
      // Ana's own changes never ring her coach as a plan change.
      expect(await coachCopy().unseenPlanNews(), isEmpty);

      // An activity written in Kim's copy (a rewrite, an import there) is
      // Ana's to record: it never goes back to her.
      await run(coachCopy(), 'kim-made');
      await mac.run();
      await ana.run();
      expect(await ana.db.getActivityById('kim-made'), isNull);

      // Kim may correct the title of Ana's run (activities may change by
      // default); once Ana keeps her activities to herself, not any more.
      Future<void> title(String text) => coachCopy()
          .into(coachCopy().activityTitles)
          .insertOnConflictUpdate(
            ActivityTitlesCompanion.insert(
              activityId: 'a1',
              title: text,
              originalName: 'a1',
              editedAt: DateTime.now(),
            ),
          );
      Future<String?> anasTitle() async => (await (ana.db.select(
        ana.db.activityTitles,
      )..where((t) => t.activityId.equals('a1'))).getSingleOrNull())?.title;
      await title('Hill repeats');
      await mac.run();
      await ana.run();
      expect(await anasTitle(), 'Hill repeats');
      await ana.book.changeSharing(
        link.id,
        {...defaultLinkScopes},
        writes: {SyncCategory.plan},
      );
      await ana.run();
      await mac.run();
      expect((await mac.book.links()).single.writes, {SyncCategory.plan});
      await title('Something else');
      await mac.run();
      await ana.run();
      expect(await anasTitle(), 'Hill repeats');

      // Ana keeps her plan to herself from now on.
      await ana.book.changeSharing(link.id, {SyncCategory.activities});
      await run(ana.db, 'a2');
      await away(ana.db, 'injury');
      await ana.run();
      await mac.run();
      expect(await coachCopy().getActivityById('a2'), isNotNull);
      expect(await absences(coachCopy()), isNot(contains('injury')));

      // Once it ended, nothing new passes; Ana asked Kim to delete her
      // data, and Kim's side sees that she did (signed by her).
      await ana.book.endLink(link.id, forget: true);
      await run(ana.db, 'a3');
      await ana.run();
      await mac.run();
      expect(await coachCopy().getActivityById('a3'), isNull);
      final ended = (await mac.book.links()).single;
      expect((ended.active, ended.forgetAsked), (false, true));
    },
  );

  test(
    'an assistant coach sees the athlete\'s training, changes nothing',
    () async {
      final fake = FakeRelay();
      final lee = await Device.make('Lee', fake);
      final ana = await Device.make('Ana', fake);
      await lee.run();
      await ana.run();
      final invite = await lee.book.invite('Lee', assistant: true);
      final read = LinkInvite.parse(invite.toUri().toString())!;
      expect(read.assistant, isTrue);
      await ana.book.answer(
        read,
        (await ana.client.list(lee.me.personId))!,
        name: 'Ana',
      );
      await ana.run();
      await lee.run();
      final link = (await lee.book.accept(
        (await lee.book.requests()).single.token,
      ))!;
      expect(link.assistant, isTrue);
      await lee.run();
      await ana.run();
      expect((await ana.book.links()).single.assistant, isTrue);

      final day = DateTime.utc(2026, 11, 3);
      await ana.db
          .into(ana.db.activityRecords)
          .insert(
            ActivityRecordsCompanion.insert(
              activityId: 'a1',
              name: 'a1',
              type: 'running',
              startDate: day,
              durationSeconds: 3600,
            ),
          );
      await ana.run();
      await lee.run();
      final copy = lee.athleteDbs[ana.me.personId]!;
      expect(await copy.getActivityById('a1'), isNotNull);

      // Lee plans something in his copy: it does not reach Ana.
      await copy
          .into(copy.absences)
          .insert(
            AbsencesCompanion.insert(
              kind: 'camp',
              startDay: day,
              endDay: day,
              createdAt: day,
            ),
          );
      await lee.run();
      await ana.run();
      expect(await ana.db.select(ana.db.absences).get(), isEmpty);
    },
  );
}
