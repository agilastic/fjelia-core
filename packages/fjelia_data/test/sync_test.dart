import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_core/services/sync/sync_change.dart';
import 'package:fjelia_core/services/sync/sync_tables.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_data/sync.dart';
import 'package:test/test.dart';

void main() {
  late AppDatabase phone;
  late AppDatabase desktop;
  final day = DateTime.utc(2026, 11, 3);

  setUp(() {
    phone = AppDatabase(NativeDatabase.memory());
    desktop = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() async {
    await phone.close();
    await desktop.close();
  });

  ActivityRecordsCompanion activity(String id, String name) =>
      ActivityRecordsCompanion.insert(
        activityId: id,
        name: name,
        type: 'running',
        startDate: day,
        durationSeconds: 3600,
      );

  AbsencesCompanion absence(String kind) => AbsencesCompanion.insert(
    kind: kind,
    startDay: day,
    endDay: day.add(const Duration(days: 3)),
    createdAt: day,
  );

  /// Sends everything the desktop has not received yet, in small pages.
  Future<int> sync({int from = 0}) async {
    var seq = from;
    while (true) {
      final page = await phone.syncChangesSince(seq, limit: 2);
      if (page.isEmpty) return seq;
      await desktop.applySyncChanges(page, fromDevice: 'phone');
      seq = page.last.seq;
    }
  }

  test('every table is synced, kept on the device or held back', () {
    final named = {
      ...syncTables.map((t) => t.name),
      ...deviceOnlyTables,
      ...coachPhaseTables,
    };
    final tables = phone.allTables.map((t) => t.actualTableName).toSet();
    expect(tables.difference(named), isEmpty, reason: 'needs a decision');
    expect(named.difference(tables), isEmpty, reason: 'no such table');
    expect(
      syncTables.length + deviceOnlyTables.length + coachPhaseTables.length,
      tables.length,
      reason: 'a table is named twice',
    );
  });

  test('a computer holds synced data once something came to it', () async {
    await phone.installSync();
    await desktop.installSync();
    expect(await desktop.holdsSyncedData(), isFalse);
    // Its own records are not something sent to it.
    await desktop.into(desktop.activityRecords).insert(activity('own', 'Own'));
    expect(await desktop.holdsSyncedData(), isFalse);
    await phone.into(phone.activityRecords).insert(activity('run', 'Run'));
    await sync();
    expect(await desktop.holdsSyncedData(), isTrue);
  });

  test('a file mostly empty after deletions is compacted', () async {
    await phone.installSync();
    for (var i = 0; i < 400; i++) {
      await phone
          .into(phone.activityRecords)
          .insert(
            activity(
              'a$i',
              'x' * 2000,
            ).copyWith(hrZonesJson: Value('z' * 4000)),
          );
    }
    // Little empty: left as it is.
    expect(await phone.compactIfWasteful(atLeast: 0), 0);
    await phone.delete(phone.activityRecords).go();
    await phone.customStatement('DELETE FROM sync_changes');
    expect(await phone.compactIfWasteful(atLeast: 1 << 30), 0);
    expect(await phone.compactIfWasteful(atLeast: 0), greaterThan(0));
    final free = await phone.customSelect('PRAGMA freelist_count').getSingle();
    expect(free.data.values.first, 0);
  });

  test('every key names real columns', () async {
    for (final t in syncTables) {
      final columns = {
        for (final r
            in await phone.customSelect('PRAGMA table_info("${t.name}")').get())
          r.read<String>('name'),
      };
      expect(t.key.isNotEmpty || t.rowId != null, isTrue, reason: t.name);
      expect(
        columns,
        containsAll([...t.key, ?t.rowId, ...t.localRefs.keys]),
        reason: t.name,
      );
    }
  });

  test(
    'rows written before the log existed are sent on the first sync',
    () async {
      await phone.into(phone.activityRecords).insert(activity('a1', 'Run'));
      await phone.into(phone.absences).insert(absence('vacation'));
      await phone.customStatement('DROP TABLE sync_changes');
      await phone.customStatement('DROP TABLE sync_row_ids');
      await phone.customStatement('DROP TABLE sync_state');
      await phone.installSync();

      await sync();
      final run = await desktop.getActivityById('a1');
      expect(run?.name, 'Run');
      expect(await desktop.select(desktop.absences).get(), hasLength(1));
    },
  );

  test(
    'sync notifies only affected tables, including trigger writes',
    () async {
      await phone.into(phone.absences).insert(absence('vacation'));
      final first = desktop.tableUpdates().first;
      final seq = await sync();
      expect((await first).map((u) => u.table), ['absences']);

      await phone.into(phone.activityRecords).insert(activity('a', 'Run'));
      final next = await sync(from: seq);
      await phone.renameActivity('a', 'Easy');
      final titles = (await phone.syncChangesSince(next))
          .where((c) => c.table == 'activity_titles')
          .toList();
      expect(titles, hasLength(1));
      final renamed = desktop.tableUpdates().first;
      await desktop.applySyncChanges(titles, fromDevice: 'phone');
      final touched = (await renamed).map((u) => u.table).toSet();
      expect(touched, containsAll(['activity_titles', 'activity_records']));
      expect(touched, isNot(contains('race_goals')));
      expect((await desktop.getActivityById('a'))!.name, 'Easy');
    },
  );

  test('inserts, edits and deletes reach the desktop', () async {
    await phone.into(phone.activityRecords).insert(activity('a1', 'Run'));
    await phone.into(phone.activityRecords).insert(activity('a2', 'Ride'));
    final vacation = await phone
        .into(phone.absences)
        .insert(absence('vacation'));
    await phone.into(phone.absences).insert(absence('illness'));
    var seq = await sync();
    expect(await desktop.select(desktop.activityRecords).get(), hasLength(2));

    await phone.renameActivity('a1', 'Easy run');
    await (phone.delete(
      phone.activityRecords,
    )..where((a) => a.activityId.equals('a2'))).go();
    await (phone.update(phone.absences)..where((a) => a.id.equals(vacation)))
        .write(const AbsencesCompanion(note: Value('Lofoten')));
    seq = await sync(from: seq);

    expect((await desktop.getActivityById('a1'))?.name, 'Easy run');
    expect(await desktop.getActivityById('a2'), isNull);
    final absences = await desktop.select(desktop.absences).get();
    expect(absences.map((a) => (a.kind, a.note)), {
      ('vacation', 'Lofoten'),
      ('illness', null),
    });

    await phone.delete(phone.absences).go();
    await sync(from: seq);
    expect(await desktop.select(desktop.absences).get(), isEmpty);
  });

  test('a record changed twice is sent once, in its newest state', () async {
    await phone.into(phone.activityRecords).insert(activity('a1', 'Run'));
    await phone.renameActivity('a1', 'Tempo');
    await phone.renameActivity('a1', 'Tempo run');
    final changes = await phone.syncChangesSince(0);
    final runs = changes.where((c) => c.table == 'activity_records');
    expect(runs, hasLength(1));
    expect(runs.single.row?['name'], 'Tempo run');
    expect(runs.single.row, isNot(contains('id')));
  });

  test('received changes are not logged as this device\'s own', () async {
    await phone.into(phone.absences).insert(absence('vacation'));
    await sync();
    final logged = await desktop.syncChangesSince(0);
    expect(logged.single.originDevice, 'phone');
    // The desktop's own log keeps the phone's sync id.
    final sent = await phone.syncChangesSince(0);
    expect(logged.single.key, sent.single.key);
  });

  test('a reference to a device-numbered row travels by sync id', () async {
    // The desktop numbers its zone definitions differently.
    await desktop
        .into(desktop.hrZoneDefinitions)
        .insert(
          HrZoneDefinitionsCompanion.insert(
            sport: 'cycling',
            floorsJson: '[]',
            method: 'manual',
            source: 'desktop',
            effectiveFrom: day,
          ),
        );
    final defs = await phone.select(phone.hrZoneDefinitions).get();
    final definition = defs.isEmpty
        ? await phone
              .into(phone.hrZoneDefinitions)
              .insert(
                HrZoneDefinitionsCompanion.insert(
                  sport: 'running',
                  floorsJson: '[120,140,160,175]',
                  method: 'manual',
                  source: 'athlete',
                  effectiveFrom: day,
                ),
              )
        : defs.first.id;
    await phone
        .into(phone.hrZoneSummaries)
        .insert(
          HrZoneSummariesCompanion.insert(
            activityId: 'a1',
            definitionId: definition,
            algorithmVersion: 1,
            sport: 'running',
            startDate: day,
            elapsedSeconds: 60,
            coveredSeconds: 60,
            zoneSecondsJson: '[60,0,0,0,0]',
            computedAt: day,
          ),
        );
    await sync();

    final summary = await desktop.select(desktop.hrZoneSummaries).getSingle();
    final local = await (desktop.select(
      desktop.hrZoneDefinitions,
    )..where((d) => d.id.equals(summary.definitionId))).getSingle();
    final original = await (phone.select(
      phone.hrZoneDefinitions,
    )..where((d) => d.id.equals(definition))).getSingle();
    expect(local.sport, original.sport);
    expect(local.floorsJson, original.floorsJson);
  });

  test('ECG waveforms are only sent on request', () async {
    await phone.customStatement(
      "INSERT INTO ecg_sample_chunks VALUES ('r1', 0, '[1,2,3]')",
    );
    expect(
      (await phone.syncChangesSince(
        0,
      )).where((c) => c.category == SyncCategory.ecg),
      isEmpty,
    );
    final asked = await phone.syncChangesSince(0, onRequest: true);
    expect(asked.map((c) => c.table), contains('ecg_sample_chunks'));
  });

  test('a change survives the wire', () async {
    await phone.into(phone.absences).insert(absence('injury'));
    final sent = (await phone.syncChangesSince(0)).single;
    final received = SyncChange.fromJson(sent.toJson());
    expect(received.key, sent.key);
    expect(received.row, sent.row);
    expect(received.op, SyncOp.upsert);
    expect(received.changedAt, sent.changedAt);
  });

  test('reopening keeps the log and its triggers', () async {
    await phone.into(phone.absences).insert(absence('injury'));
    final epoch = await phone.syncLogEpoch();
    await phone.installSync();
    expect(await phone.syncLogEpoch(), epoch);
    expect(await phone.syncChangesSince(0), hasLength(1));
    await phone.into(phone.absences).insert(absence('illness'));
    expect(await phone.syncChangesSince(0), hasLength(2));
  });

  test(
    'a session deleted elsewhere leaves its watch entries to clean up',
    () async {
      Future<void> session(String id) => phone.customStatement(
        'INSERT INTO training_sessions (id, plan_id, athlete_id, session_date, '
        'session_number, week_number, sport, session_type, phase, primary_zone, '
        'title, planned_duration_min, planned_trimp, session_level, status, '
        'garmin_workout_id, garmin_alternative_id) VALUES '
        "(?, 'p', 'self', 1800000000, 1, 1, 'running', 'easy', 'base', 2, "
        "'Run', 40, 40, 1, 'planned', 'gw-$id', 'gs-$id')",
        [id],
      );
      await session('s1');
      await session('s2');
      await phone.customStatement(
        "INSERT INTO workout_deliveries (session_id, provider_id, remote_id, sent_at) "
        "VALUES ('s1', 'coros', 'c-1', 0), ('s1', 'garmin', NULL, 0)",
      );
      // The computer deletes s1.
      final deletion = (await phone.syncChangesSince(0)).lastWhere(
        (c) => c.table == 'training_sessions' && c.key.single == 's1',
      );
      await phone.applySyncChanges([
        SyncChange(
          seq: deletion.seq,
          table: deletion.table,
          key: deletion.key,
          op: SyncOp.delete,
          category: deletion.category,
          athleteId: deletion.athleteId,
          changedAt: DateTime.now().add(const Duration(minutes: 1)),
        ),
      ], fromDevice: 'desktop');
      final queued = await phone
          .customSelect(
            'SELECT provider_id, remote_id, schedule_id FROM provider_cleanups '
            'ORDER BY provider_id',
          )
          .get();
      expect(
        [
          for (final r in queued)
            (
              r.read<String>('provider_id'),
              r.read<String>('remote_id'),
              r.readNullable<String>('schedule_id'),
            ),
        ],
        [('coros', 'c-1', null), ('garmin', 'gw-s1', 'gs-s1')],
      );
      expect(
        await phone.customSelect('SELECT * FROM workout_deliveries').get(),
        isEmpty,
      );
      // Deleting on the phone itself queues nothing: it removes its own.
      await phone.customStatement(
        "DELETE FROM training_sessions WHERE id = 's2'",
      );
      expect(
        await phone.customSelect('SELECT * FROM provider_cleanups').get(),
        hasLength(2),
      );
    },
  );

  test('a device never gets its own changes back', () async {
    await phone.into(phone.absences).insert(absence('vacation'));
    await sync();
    await desktop.into(desktop.absences).insert(absence('injury'));
    final back = await desktop.syncChangesSince(0, exceptOrigin: 'phone');
    expect(back.single.row?['kind'], 'injury');
    expect(back.single.originDevice, isNull); // made on the desktop
  });

  test('the records a device changed are known after a sync', () async {
    await desktop.into(desktop.absences).insert(absence('injury'));
    final before = await desktop.syncHeadSeq();
    await phone.into(phone.absences).insert(absence('vacation'));
    await sync();
    final keys = await desktop.syncKeysFrom(
      'absences',
      'phone',
      afterSeq: before,
    );
    expect(keys, hasLength(1));
    expect(
      await desktop.syncKeysFrom('absences', 'other', afterSeq: 0),
      isEmpty,
    );
  });

  test('the newer edit wins on both sides', () async {
    await phone.into(phone.activityRecords).insert(activity('a1', 'Run'));
    await sync();
    // Both rename; the desktop later.
    await phone.renameActivity('a1', 'Phone name');
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await desktop.renameActivity('a1', 'Desktop name');
    // The phone's older rename does not overwrite the desktop's.
    final fromPhone = await phone.syncChangesSince(0);
    final taken = await desktop.applySyncChanges(
      fromPhone,
      fromDevice: 'phone',
    );
    expect(taken, lessThan(fromPhone.length));
    expect((await desktop.getActivityById('a1'))?.name, 'Desktop name');
    // The desktop's newer one reaches the phone.
    final fromDesktop = await desktop.syncChangesSince(
      0,
      exceptOrigin: 'phone',
    );
    await phone.applySyncChanges(fromDesktop, fromDevice: 'desktop');
    expect((await phone.getActivityById('a1'))?.name, 'Desktop name');
  });

  test('clearing one phone keeps the computer\'s own records', () async {
    await phone.into(phone.absences).insert(absence('vacation'));
    await sync();
    await desktop.into(desktop.absences).insert(absence('injury'));
    await desktop.clearSyncedData(origin: 'phone');
    final left = await desktop.select(desktop.absences).get();
    expect(left.single.kind, 'injury');
    expect((await desktop.syncChangesSince(0)).single.row?['kind'], 'injury');
  });

  test('links are kept by id and found by either person', () async {
    await desktop.installSync();
    const link = StoredLink(
      id: 'l1',
      coach: 'c',
      athlete: 'a',
      since: '2026-11-01T00:00:00Z',
      scopes: {SyncCategory.plan, SyncCategory.activities},
      agreement: '{}',
    );
    await desktop.saveSyncLink(link);
    await desktop.saveSyncLink(
      const StoredLink(
        id: 'l2',
        coach: 'c',
        athlete: 'b',
        since: '2026-11-02T00:00:00Z',
        scopes: {},
        agreement: '{}',
      ),
    );
    expect([for (final l in await desktop.syncLinks()) l.id], ['l2', 'l1']);
    expect(
      [for (final l in await desktop.syncLinks(person: 'a')) l.id],
      ['l1'],
    );
    await desktop.saveSyncLink(
      StoredLink(
        id: link.id,
        coach: link.coach,
        athlete: link.athlete,
        since: link.since,
        scopes: link.scopes,
        agreement: link.agreement,
        ended: '2026-11-05T00:00:00Z',
        end: '{}',
      ),
    );
    final ended = (await desktop.syncLink('l1'))!;
    expect(ended.active, isFalse);
    expect(ended.scopes, {SyncCategory.plan, SyncCategory.activities});
    expect((await desktop.syncLink('l2'))!.scopes, isEmpty);
    await desktop.removeSyncLink('l1');
    expect(await desktop.syncLink('l1'), isNull);
  });

  test('a peer learns its person and keeps it', () async {
    await desktop.installSync();
    await desktop.saveSyncPeer(
      SyncPeer(
        deviceId: 'd1',
        name: 'Phone',
        fingerprint: 'f',
        pairedAt: day,
        categories: const {SyncCategory.plan},
        role: PeerRole.athlete,
      ),
    );
    expect((await desktop.syncPeer('d1'))!.person, isNull);
    await desktop.setSyncPeerPerson('d1', 'p1');
    expect((await desktop.syncPeer('d1'))!.person, 'p1');
  });

  test('an invitation takes its first answer only', () async {
    await desktop.installSync();
    await desktop.saveSyncInvite('t1', day);
    expect((await desktop.openSyncInvites()).single.answered, isNull);
    expect(
      await desktop.answerSyncInvite(
        't1',
        athlete: 'ana',
        name: 'Ana',
        proposal: '{}',
        list: '{}',
      ),
      isTrue,
    );
    expect(
      await desktop.answerSyncInvite(
        't1',
        athlete: 'eve',
        name: 'Eve',
        proposal: '{}',
        list: '{}',
      ),
      isFalse,
    );
    expect(
      await desktop.answerSyncInvite(
        'nope',
        athlete: 'eve',
        name: 'Eve',
        proposal: '{}',
        list: '{}',
      ),
      isFalse,
    );
    expect((await desktop.syncInvite('t1'))!.athlete, 'ana');
    await desktop.closeSyncInvite('t1');
    expect(await desktop.openSyncInvites(), isEmpty);
    expect((await desktop.syncInvite('t1'))!.done, isTrue);
  });

  test('link records wait in the outbox until sent', () async {
    await desktop.installSync();
    await desktop.queueLinkRecord({'b', 'a'}, '{"x":1}');
    await desktop.queueLinkRecord({'c'}, '{"x":2}');
    final [first, second] = await desktop.linkOutbox();
    expect(first.people, {'a', 'b'});
    expect(second.payload, '{"x":2}');
    await desktop.linkRecordSent(first.id);
    expect((await desktop.linkOutbox()).single.id, second.id);
  });

  test('how far the log went to each person through the relay', () async {
    await desktop.installSync();
    expect(await desktop.relayCursor('kim'), 0);
    await desktop.setRelayCursor('kim', 12, at: day);
    expect(await desktop.relayCursor('kim'), 12);
    await desktop.setRelayReceived('kim', at: day);
    final times = await desktop.relayTimes('kim');
    expect((times.sent, times.received), (day.toLocal(), day.toLocal()));
    expect(await desktop.relayCursor('kim'), 12);
    // A log that started again sends everything again.
    await desktop.customStatement("UPDATE sync_state SET log_epoch = 'new'");
    expect(await desktop.relayCursor('kim'), 0);
  });

  test(
    'a row whose reference is not here is left out, the rest comes',
    () async {
      await desktop.installSync();
      final at = DateTime(2026, 11, 1);
      SyncChange change(String table, Map<String, Object?> row, int seq) =>
          SyncChange(
            seq: seq,
            table: table,
            key: [row['activity_id']],
            op: SyncOp.upsert,
            category: SyncCategory.activities,
            athleteId: 'self',
            changedAt: at,
            row: row,
          );
      final taken = await desktop.applySyncChanges([
        // Its zone definition is health data, not shared here.
        change('hr_zone_summaries', {
          'activity_id': 'a1',
          'definition_id': 'def-not-here',
          'algorithm_version': 1,
          'sport': 'running',
          'start_date': at.millisecondsSinceEpoch ~/ 1000,
          'elapsed_seconds': 3600.0,
          'covered_seconds': 3600.0,
          'zone_seconds_json': '{}',
          'duplicate': 0,
          'computed_at': at.millisecondsSinceEpoch ~/ 1000,
        }, 1),
        change('activity_titles', {
          'activity_id': 'a1',
          'title': 'Hill run',
          'original_name': 'Run',
          'edited_at': at.millisecondsSinceEpoch ~/ 1000,
        }, 2),
      ], fromDevice: 'phone');
      expect(taken, greaterThan(0));
      expect(
        await desktop.customSelect('SELECT * FROM hr_zone_summaries').get(),
        isEmpty,
      );
      expect(
        (await desktop
                .customSelect('SELECT title FROM activity_titles')
                .getSingle())
            .read<String>('title'),
        'Hill run',
      );
    },
  );

  test('a change taken twice, or come back, is not logged again', () async {
    await phone.into(phone.absences).insert(absence('vacation'));
    final changes = await phone.syncChangesSince(0);
    await desktop.applySyncChanges(changes, fromDevice: 'phone');
    final head = await desktop.syncHeadSeq();
    // The same again (nearby once more, or through the relay): no new
    // entries, so nothing goes back and forth.
    expect(await desktop.applySyncChanges(changes, fromDevice: 'phone'), 0);
    expect(await desktop.syncHeadSeq(), head);
    // The desktop sends them on; the phone, their origin, does not take
    // its own back.
    final echo = await desktop.syncChangesSince(0);
    final phoneHead = await phone.syncHeadSeq();
    final relayed = [
      for (final c in echo)
        SyncChange(
          seq: c.seq,
          table: c.table,
          key: c.key,
          op: c.op,
          category: c.category,
          athleteId: c.athleteId,
          changedAt: c.changedAt,
          originDevice: 'relay:phone-person-device',
          row: c.row,
        ),
    ];
    expect(
      await phone.applySyncChanges(
        relayed,
        fromDevice: 'desktop',
        ownOrigins: {'phone', 'relay:phone-person-device'},
      ),
      0,
    );
    expect(await phone.syncHeadSeq(), phoneHead);
    // And a desktop can leave out what came from the phone under either
    // name.
    expect(
      await desktop.syncChangesSince(
        0,
        exceptOrigin: 'phone',
        exceptOrigins: {'relay:phone-person-device'},
      ),
      isEmpty,
    );
  });
}
