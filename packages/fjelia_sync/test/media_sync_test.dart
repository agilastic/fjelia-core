import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_sync/fjelia_sync.dart';
import 'package:test/test.dart';

import 'pairing_test.dart' show MemoryStore;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final phoneIdentity = DeviceIdentity.generate();
  final desktopIdentity = DeviceIdentity.generate();

  test('the computer gets the photo and video files it asks for', () async {
    final phoneDb = AppDatabase(NativeDatabase.memory());
    final desktopDb = AppDatabase(NativeDatabase.memory());
    final phoneDir = await Directory.systemTemp.createTemp('phone_media');
    final macDir = await Directory.systemTemp.createTemp('mac_media');
    addTearDown(() async {
      await phoneDb.close();
      await desktopDb.close();
      await phoneDir.delete(recursive: true);
      await macDir.delete(recursive: true);
    });
    await File('${phoneDir.path}/run.jpg').writeAsBytes([1, 2, 3, 4]);
    // A video bigger than a page of changes, streamed.
    await File('${phoneDir.path}/clip.mov')
        .writeAsBytes(List.filled(3 << 20, 7));
    final asked = <String>[];
    final server = SyncServer(
      db: desktopDb,
      identity: desktopIdentity,
      name: 'Studio Mac',
      port: 0,
      wanted: (_) async => {
        'media': ['run.jpg', 'clip.mov', 'gone.jpg', '../escape.jpg'],
      },
      onMediaFile: (peer, name, bytes) async {
        asked.add(name);
        await bytes.pipe(File('${macDir.path}/$name').openWrite());
      },
    );
    await server.start();
    addTearDown(server.stop);
    final phone = SyncClient(
      db: phoneDb,
      identity: phoneIdentity,
      name: 'iPhone',
      secrets: MemoryStore(),
      mediaFile: (name) async => File('${phoneDir.path}/$name'),
    );
    final desktop = await phone.pair(
      await server.offerPairing(hosts: ['127.0.0.1']),
    );
    await phone.push(desktop);

    // The file the phone has, as it is; nothing outside the folder.
    expect(asked, ['run.jpg', 'clip.mov']);
    expect(await File('${macDir.path}/run.jpg').readAsBytes(), [1, 2, 3, 4]);
    expect(await File('${macDir.path}/clip.mov').length(), 3 << 20);
  });

  test('only plain file names are taken', () {
    expect(isMediaFileName('a1b2-c3.jpg'), isTrue);
    for (final bad in ['', '../x.jpg', 'a/b.jpg', '.hidden', 'x y.jpg']) {
      expect(isMediaFileName(bad), isFalse, reason: bad);
    }
  });
}
