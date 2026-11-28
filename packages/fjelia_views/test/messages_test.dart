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
}
