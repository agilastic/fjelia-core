import 'dart:io';

import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:test/test.dart';

void main() {
  test('a mark keeps how far a computation got, per source', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    expect(await db.derivationMark('whoop', 'nights'), isNull);
    final t = DateTime.utc(2026, 12, 12, 7);
    await db.saveDerivationMark(
      'whoop',
      'nights',
      algoVersion: 1,
      finalThrough: t,
      inputKey: '3/x',
    );
    await db.saveDerivationMark('hilo_ble', 'prv', algoVersion: 2);
    final mark = (await db.derivationMark('whoop', 'nights'))!;
    expect(mark.finalThrough!.isAtSameMomentAs(t), isTrue);
    expect(mark.inputKey, '3/x');
    await db.clearDerivationMarks('whoop');
    expect(await db.derivationMark('whoop', 'nights'), isNull);
    expect((await db.derivationMark('hilo_ble', 'prv'))?.algoVersion, 2);
  });

  test('the archive index adds and drops files', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final t = DateTime.utc(2026, 12, 12);
    await db.updateArchiveFiles(
      'whoop',
      added: [
        (name: 'a', firstAt: t, lastAt: t.add(const Duration(hours: 1))),
        (name: 'b', firstAt: null, lastAt: null),
      ],
    );
    await db.updateArchiveFiles('whoop', gone: ['b']);
    final files = await db.archiveFilesOf('whoop');
    expect(files.single.name, 'a');
    expect(
      files.single.lastAt!.isAtSameMomentAs(t.add(const Duration(hours: 1))),
      isTrue,
    );
  });

  test(
    'migration to 85 adds the marks, the index and the skin column',
    () async {
      final dir = Directory.systemTemp.createTempSync('marks');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/app.db');
      var db = AppDatabase(NativeDatabase(file));
      await db.customStatement('DROP TABLE derivation_marks');
      await db.customStatement('DROP TABLE archive_files');
      await db.customStatement(
        'ALTER TABLE hrv_night_sources DROP COLUMN skin_temp_c',
      );
      await db.customStatement('PRAGMA user_version = 84');
      await db.close();

      db = AppDatabase(NativeDatabase(file));
      addTearDown(db.close);
      await db.saveDerivationMark('whoop', 'nights', algoVersion: 1);
      await db.saveDeviceNight(DateTime(2026, 12, 11), 'whoop', {
        'skin_temp_c': 34.6,
      });
      expect(
        (await db.select(db.hrvNightSources).get()).single.skinTempC,
        34.6,
      );
    },
  );
}
