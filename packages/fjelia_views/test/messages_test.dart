import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_data/messages.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  late AppDatabase db;
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await db.installMessages();
    await db.savePerson(
      const MessagePerson(person: 'kim', name: 'Kim', role: PersonRole.self),
    );
    await db.savePerson(
      const MessagePerson(person: 'ana', name: 'Ana', role: PersonRole.athlete),
    );
  });
  tearDown(() => db.close());

  test('a thread shows the person as they are known now', () async {
    final ana = (await db.people(role: PersonRole.athlete)).single;
    await startDirect(db, ana);
    expect((await loadThreads(db)).single.title, 'Ana');
    // Ana names herself and adds a photo; the coach names her too.
    await db.saveProfile(
      'ana',
      name: 'Ana Ruiz',
      photo: Uint8List.fromList([1, 2]),
      version: 2,
    );
    var [row] = await loadThreads(db);
    expect(row.title, 'Ana Ruiz');
    expect(row.photo, [1, 2]);
    await db.setNickname('ana', 'Ana – U23');
    [row] = await loadThreads(db);
    expect(row.title, 'Ana – U23');
  });

  test('a comment shows with the session and in the thread', () async {
    final ana = (await db.people(role: PersonRole.athlete)).single;
    const about = ThreadAbout(
      kind: 'session',
      id: 's-42',
      title: 'Long run',
      day: '2026-11-29',
    );
    await sendComment(db, ana, about, '  Keep it easy  ');
    await sendComment(db, ana, about, '   ');
    final [c] = await loadComments(db, 's-42');
    expect(
      (c.text, c.author, c.mine, c.waiting),
      ('Keep it easy', 'Kim', true, true),
    );
    expect(await loadComments(db, 's-other'), isEmpty);
    // The same message is in the thread with Ana.
    expect((await loadThreads(db)).single.lastText, 'Keep it easy');
  });

  test('a photo goes in the thread, with or without words', () async {
    final ana = (await db.people(role: PersonRole.athlete)).single;
    final thread = await startDirect(db, ana);
    final photo = ThreadPhoto(
      bytes: Uint8List.fromList([9, 9]),
      type: 'image/jpeg',
    );
    await sendPhoto(db, thread, photo);
    final events = await openThread(db, thread);
    expect(events.last.event.photo!.bytes, [9, 9]);
    expect(
      () => sendPhoto(
        db,
        thread,
        ThreadPhoto(bytes: Uint8List(maxPhotoBytes + 1), type: 'image/jpeg'),
      ),
      throwsArgumentError,
    );
  });

  test('a chat can be archived, brought back and deleted', () async {
    final ana = (await db.people(role: PersonRole.athlete)).single;
    const about = ThreadAbout(
      kind: 'session',
      id: 's-7',
      title: 'Tempo',
      day: '2026-11-30',
    );
    await sendComment(db, ana, about, 'How did it go?');
    final thread = (await loadThreads(db)).single.id;

    await db.setChatArchived(thread, true);
    expect(await loadThreads(db), isEmpty);
    expect((await loadThreads(db, archived: true)).single.id, thread);

    await db.setChatArchived(thread, false);
    expect((await loadThreads(db)).single.id, thread);

    await db.deleteChat(thread);
    expect(await loadThreads(db), isEmpty);
    expect(await loadThreads(db, archived: true), isEmpty);
    expect(await loadComments(db, 's-7'), isEmpty);
    // The person stays: deleting a chat is not ending coaching.
    expect(await db.people(role: PersonRole.athlete), hasLength(1));
  });
}
