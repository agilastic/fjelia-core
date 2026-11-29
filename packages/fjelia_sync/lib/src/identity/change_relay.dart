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
  });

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
    return sent;
  }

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
