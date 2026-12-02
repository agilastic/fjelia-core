/// The change log through the relay (docs/remote-coaching.md, step 5): what
/// a linked coach and athlete share reaches the other wherever they are,
/// end to end encrypted, alongside nearby sync.
///
/// Per linked person, a cursor into the log of the database the link's data
/// lives in (the athlete's own on their phone; the athlete's on the coach's
/// computer). Changes after it, within what the link shares and not ones
/// that came from that person, go out a page per envelope; the cursor moves
/// once the relay took the envelope. What arrives is checked against the
/// link again and applied as nearby sync applies it: origin and newest-wins
/// make a change taken twice harmless, so both ways can run side by side.
library;

import 'dart:convert';

import 'package:fjelia_core/services/sync/sync_change.dart';
import 'package:fjelia_core/services/sync/sync_tables.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_data/plan_news.dart';
import 'package:fjelia_data/relay_wants.dart';
import 'package:fjelia_data/sync_debug.dart';
import 'package:fjelia_data/sync.dart'
    show SyncStore, coachLeavesOut, coachOnRequest;

import 'device_list.dart';
import 'link.dart';
import 'link_book.dart';
import 'person.dart';

/// The origin a change taken from the relay keeps: the sending device.
String relayOrigin(String device) => 'relay:$device';

class ChangeRelay {
  ChangeRelay({
    required this.me,
    required this.book,
    required this.databaseOf,
    this.pageSize = 200,
    this.maxPageBytes = 700 * 1024,
    this.ownDevices = false,
    this.onOwnSent,
    this.onOwnTaken,
  });

  /// After changes from this person's own other device were applied: the
  /// origin they carry here and the log position before them, for what
  /// follows a sync (screens read again, watch calendars updated).
  final void Function(String origin, int afterSeq)? onOwnTaken;

  /// After each envelope to this person's own devices: how many changes
  /// went in this run so far.
  final void Function(int sent)? onOwnSent;

  /// Whether this person's own data also goes to their own other devices
  /// (the phone's training to their Mac) while nearby sync cannot reach
  /// them. Photos' and videos' files stay nearby.
  final bool ownDevices;

  final PersonIdentity me;
  final LinkBook book;

  /// Where [athlete]'s data lives on this device: this person's own
  /// database for themself, a coached athlete's own on a coach's computer;
  /// null when it is kept nowhere here.
  final AppDatabase? Function(String athlete) databaseOf;

  final int pageSize;

  /// Pages stay below the relay's limit for one envelope (1 MB), with room
  /// for the envelope around them.
  final int maxPageBytes;

  /// What each active link has new for the other person, as payloads for
  /// [send] with the people they are for. Pages are made lazily: the cursor
  /// moves only after [send] returned.
  Future<int> sendAll({
    required Future<DeviceList?> Function(String person) devicesOf,
    required Future<void> Function(Set<String> people, Object payload) send,
    bool data = true,
  }) async {
    var sent = 0;
    for (final link in await book.links()) {
      if (!link.active) continue;
      final other = link.other(me.personId);
      final db = databaseOf(link.athlete);
      final theirs = await devicesOf(other);
      if (db == null || theirs == null) continue;
      final notBack = await _originsOf(other, theirs);
      final categories = _sends(link);
      if (categories.isEmpty) continue;
      // To a coach: summaries, recordings when asked ([coachLeavesOut]).
      final toCoach = link.athlete == me.personId;
      // A first share goes over several runs, not in one long burst.
      var pages = data ? 0 : maxPagesPerRun;
      while (pages++ < maxPagesPerRun) {
        final after = await db.relayCursor(other);
        final page = await db.syncChangesSince(
          after,
          limit: pageSize,
          categories: categories,
        );
        if (page.isEmpty) break;
        var changes = [
          for (final c in page)
            if (mayReceive(c, link) &&
                !notBack.contains(c.originDevice) &&
                (link.athlete == me.personId || coachMayWrite(c, link)) &&
                !(toCoach && coachOnRequest.contains(c.table)))
              toCoach ? summaryOf(c) : c,
        ];
        // A page too large for one envelope goes as smaller ones.
        var last = page.last.seq;
        while (changes.length > 1 &&
            utf8
                    .encode(jsonEncode([for (final c in changes) c.toJson()]))
                    .length >
                maxPageBytes) {
          changes = changes.sublist(0, changes.length ~/ 2);
          last = changes.last.seq;
        }
        if (changes.isNotEmpty) {
          await send(
            {other},
            {
              'changes': {
                'athlete': link.athlete,
                'epoch': await db.syncLogEpoch(),
                'changes': [for (final c in changes) c.toJson()],
              },
            },
          );
          sent += changes.length;
        }
        await db.setRelayCursor(other, last);
      }
      if (toCoach) sent += await _answerWants(db, link, other, send);
    }
    if (ownDevices && data) {
      sent += await _sendOwn(send);
      await _tellOwnHave(send);
    } else if (!ownDevices) {
      // Switched off: the relay keeps up with the log, so switching on
      // again does not send all that went nearby meanwhile.
      final db = databaseOf(me.personId);
      if (db != null && await db.hasRelayCursor(me.personId)) {
        await db.raiseRelayCursor(me.personId, await db.syncHeadSeq());
      }
    }
    return sent;
  }

  /// Everything of this person's own, to their own other devices: what the
  /// log holds after what went through the relay or nearby already. The
  /// first time, the relay starts at the log's end: what came before goes
  /// nearby, not all of it over a phone's mobile data.
  Future<int> _sendOwn(
    Future<void> Function(Set<String> people, Object payload) send,
  ) async {
    final db = databaseOf(me.personId);
    if (db == null || me.list.devices.every((d) => d.id == me.deviceId)) {
      syncDebugLog('[Relay] own: no other device of this person');
      return 0;
    }
    if (!await db.hasRelayCursor(me.personId)) {
      final head = await db.syncHeadSeq();
      await db.setRelayCursor(me.personId, head);
      syncDebugLog('[Relay] own: first run, starts at the log end $head');
      return 0;
    }
    // Not back what came from them, through the relay or nearby.
    final notBack = await _originsOf(me.personId, me.list);
    var sent = 0, pages = 0;
    final from = await db.relayCursor(me.personId);
    syncDebugLog(
      '[Relay] own: from $from, log end ${await db.syncHeadSeq()}, '
      '${await db.syncPendingCount(from, categories: ownCategories)} waiting',
    );
    // All of it, page by page: one's own data is not spread over runs as a
    // first share with a coach is.
    while (true) {
      final page = await db.syncChangesSince(
        await db.relayCursor(me.personId),
        limit: pageSize,
        categories: ownCategories,
      );
      if (page.isEmpty) break;
      pages++;
      var changes = [
        for (final c in page)
          if (!notBack.contains(c.originDevice)) c,
      ];
      var last = page.last.seq;
      int bytes(List<SyncChange> cs) =>
          utf8.encode(jsonEncode([for (final c in cs) c.toJson()])).length;
      while (changes.length > 1 && bytes(changes) > maxPageBytes) {
        changes = changes.sublist(0, changes.length ~/ 2);
        last = changes.last.seq;
      }
      // One record too large for an envelope (a long recording) goes
      // without its samples and route; they follow nearby.
      if (changes.length == 1 && bytes(changes) > maxPageBytes) {
        final summary = summaryOf(changes.single);
        changes = bytes([summary]) > maxPageBytes ? const [] : [summary];
      }
      if (changes.isNotEmpty) {
        await send(
          {me.personId},
          {
            'changes': {
              'athlete': me.personId,
              'epoch': await db.syncLogEpoch(),
              'changes': [for (final c in changes) c.toJson()],
            },
          },
        );
        sent += changes.length;
        onOwnSent?.call(sent);
      }
      syncDebugLog(
        '[Relay] own: page $pages sent ${changes.length} of ${page.length}, '
        'cursor $last',
      );
      await db.setRelayCursor(me.personId, last);
    }
    syncDebugLog('[Relay] own: done, $sent sent in $pages pages');
    return sent;
  }

  /// The computer's side: how far it has each of this person's own phones'
  /// logs nearby, told to them through the relay whenever it moved. A phone
  /// whose relay started past that (at its log's end, or the network went
  /// before it could say) sends what lies between ([takeOwnHave]). The log's
  /// epoch says whose log it is.
  Future<void> _tellOwnHave(
    Future<void> Function(Set<String> people, Object payload) send,
  ) async {
    final db = databaseOf(me.personId);
    if (db == null) return;
    for (final p in await db.syncPeers()) {
      final epoch = p.peerLogEpoch;
      if (p.person != me.personId || epoch == null || p.receivedSeq <= 0) {
        continue;
      }
      // Kept beside the relay cursors: what was told last, and when. Told
      // again each [retellAfter]: a phone on an older version, or one that
      // was not listening, may have let it pass ([takeOwnHave] does not go
      // back twice for the same).
      final told = 'told:${p.deviceId}';
      final at = (await db.relayTimes(told)).sent;
      if (await db.relayCursor(told) == p.receivedSeq &&
          at != null &&
          DateTime.now().difference(at) < retellAfter) {
        continue;
      }
      await send(
        {me.personId},
        {
          'own_have': {'epoch': epoch, 'seq': p.receivedSeq},
        },
      );
      await db.setRelayCursor(told, p.receivedSeq);
      syncDebugLog('[Relay] own: told ${p.name} it has ${p.receivedSeq}');
    }
  }

  /// One of this person's own computers says how far it has this device's
  /// log nearby: when the relay cursor is past that, it goes back, once per
  /// position told, so nothing between is left to Wi-Fi. True when it went
  /// back.
  Future<bool> takeOwnHave(Map have, String from) async {
    final db = databaseOf(me.personId);
    final seq = have['seq'];
    if (from != me.personId || db == null || seq is! int) return false;
    if (have['epoch'] != await db.syncLogEpoch()) return false; // another log
    const heard = 'own_have';
    if (await db.relayCursor(heard) == seq) return false;
    await db.setRelayCursor(heard, seq);
    final cursor = await db.relayCursor(me.personId);
    if (seq >= cursor) return false;
    await db.setRelayCursor(me.personId, seq);
    syncDebugLog('[Relay] own: the computer has $seq, back from $cursor');
    return true;
  }

  /// How often the computer tells its phone again how far it has its log.
  static const retellAfter = Duration(hours: 1);

  /// What goes to this person's own devices: all but the coach's tables,
  /// as nearby sync between them.
  static final ownCategories = {...SyncCategory.values}
    ..remove(SyncCategory.coach);

  /// The recordings [coach] asked for, whole, a few per envelope.
  Future<int> _answerWants(
    AppDatabase db,
    CoachLink link,
    String coach,
    Future<void> Function(Set<String> people, Object payload) send,
  ) async {
    final wanted = await db.wantsIn(coach);
    var sent = 0;
    for (var i = 0; i < wanted.length; i += 3) {
      final ids = wanted.sublist(i, (i + 3).clamp(0, wanted.length));
      final changes = [
        for (final table in ['activity_records', 'dfa_alpha1_results'])
          ...await db.syncChangesFor(table, ids),
      ];
      final shared = [
        for (final c in changes)
          if (mayReceive(c, link)) c,
      ];
      if (shared.isNotEmpty) {
        await send(
          {coach},
          {
            'changes': {
              'athlete': link.athlete,
              'epoch': await db.syncLogEpoch(),
              'changes': [for (final c in shared) c.toJson()],
            },
          },
        );
        sent += shared.length;
      }
      await db.wantsAnswered(coach, ids);
    }
    return sent;
  }

  /// This coach's asks for recordings, to each athlete.
  Future<void> sendWants(
    Future<void> Function(Set<String> people, Object payload) send,
  ) async {
    for (final MapEntry(key: athlete, value: ids)
        in (await book.db.wantsOut()).entries) {
      final link = (await book.links())
          .where(
            (l) => l.active && l.athlete == athlete && l.coach == me.personId,
          )
          .firstOrNull;
      if (link != null) {
        await send(
          {athlete},
          {
            'want': {'athlete': athlete, 'activities': ids},
          },
        );
      }
      await book.db.wantsSent(athlete, ids);
    }
  }

  /// A coach's ask for recordings of this athlete: answered with the next
  /// run, when the link holds and shares activities.
  Future<bool> takeWant(Map want, String from) async {
    final ids = want['activities'];
    if (want['athlete'] != me.personId || ids is! List) return false;
    final link = (await book.links())
        .where((l) => l.active && l.athlete == me.personId && l.coach == from)
        .firstOrNull;
    final db = databaseOf(me.personId);
    if (link == null ||
        db == null ||
        !link.scopes.contains(SyncCategory.activities)) {
      return false;
    }
    await db.wantedBy(from, [
      for (final id in ids.take(50))
        if (id is String) id,
    ]);
    return true;
  }

  /// At most this many pages a run per link: a first share spreads out.
  static const maxPagesPerRun = 10;

  /// [c] as a coach gets it: without the recordings ([coachLeavesOut]).
  static SyncChange summaryOf(SyncChange c) {
    final out = coachLeavesOut[c.table];
    final row = c.row;
    if (out == null || row == null) return c;
    return SyncChange(
      seq: c.seq,
      table: c.table,
      key: c.key,
      op: c.op,
      category: c.category,
      athleteId: c.athleteId,
      changedAt: c.changedAt,
      originDevice: c.originDevice,
      row: {
        for (final e in row.entries)
          if (!out.contains(e.key)) e.key: e.value,
      },
    );
  }

  /// Changes from [from] (the envelope's person, already checked) sent by
  /// their device [device]: taken into the athlete's database when a link
  /// between the two holds and shares them. Returns how many applied.
  Future<int> take(Map payload, String from, String device) async {
    final athlete = payload['athlete'];
    final raw = payload['changes'];
    if (athlete is! String || raw is! List) return 0;
    if (from == me.personId) {
      return athlete == from ? _takeOwn(raw, device) : 0;
    }
    // The athlete sends their own data; their coach sends changes to it.
    if (athlete != from && athlete != me.personId) return 0;
    final link = (await book.links())
        .where(
          (l) =>
              l.active && l.athlete == athlete && l.other(me.personId) == from,
        )
        .firstOrNull;
    final db = databaseOf(athlete);
    if (link == null || db == null) return 0;
    // An assistant coach changes nothing of the athlete's, and a coach only
    // their plan.
    if (athlete == me.personId && link.assistant) return 0;
    final changes = <SyncChange>[];
    for (final c in raw) {
      if (c is! Map) continue;
      final SyncChange change;
      try {
        change = SyncChange.fromJson(c.cast<String, Object?>());
      } on Object {
        continue;
      }
      if (!mayReceive(change, link)) continue;
      if (athlete == me.personId && !coachMayWrite(change, link)) {
        continue;
      }
      changes.add(change);
    }
    if (changes.isEmpty) return 0;
    // The coach changed this athlete's plan: say what, before it applies.
    if (athlete == me.personId) await db.notePlanChanges(from, changes);
    final applied = await db.applySyncChanges(
      changes,
      fromDevice: relayOrigin(device),
    );
    await db.setRelayReceived(from);
    return applied;
  }

  /// Changes from this person's own other device [device]: all of them, as
  /// nearby sync takes them, but none this database holds already (the
  /// same change came nearby, perhaps whole where this one is a summary).
  Future<int> _takeOwn(List raw, String device) async {
    final db = databaseOf(me.personId);
    if (db == null) return 0;
    final changes = <SyncChange>[];
    for (final c in raw) {
      if (c is! Map) continue;
      final SyncChange change;
      try {
        change = SyncChange.fromJson(c.cast<String, Object?>());
      } on Object {
        continue;
      }
      if (change.category == SyncCategory.coach) continue;
      if (await db.holdsSyncChange(
        change.table,
        change.keyText,
        change.changedAt,
      )) {
        continue;
      }
      changes.add(change);
    }
    syncDebugLog(
      '[Relay] own: from $device ${raw.length} changes, '
      '${changes.length} new',
    );
    if (changes.isEmpty) return 0;
    final before = await db.syncHeadSeq();
    final applied = await db.applySyncChanges(
      changes,
      fromDevice: relayOrigin(device),
      ownOrigins: {relayOrigin(me.deviceId)},
    );
    await db.setRelayReceived(me.personId);
    if (applied > 0) onOwnTaken?.call(relayOrigin(device), before);
    return applied;
  }

  /// What goes to the other person of [link]: an athlete sends what they
  /// share; a coach only their changes to the athlete's plan (activities
  /// and health are the athlete's own, and the coach's copy of them is never
  /// sent back); an assistant coach nothing.
  Set<SyncCategory> _sends(CoachLink link) {
    if (link.athlete == me.personId) return link.scopes;
    return link.writes;
  }

  /// Origins of changes that came from [person]: through the relay from
  /// their devices, or from their phone paired here (the pairings are kept
  /// with this person's own data).
  Future<Set<String?>> _originsOf(String person, DeviceList list) async => {
    for (final d in list.devices) relayOrigin(d.id),
    for (final p in await book.db.syncPeers())
      if (p.person == person) p.deviceId,
  };
}
