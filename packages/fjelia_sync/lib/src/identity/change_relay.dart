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
import 'package:fjelia_data/sync.dart' show SyncStore;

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
      while (true) {
        final after = await db.relayCursor(other);
        final page = await db.syncChangesSince(
          after,
          limit: pageSize,
          categories: categories,
        );
        if (page.isEmpty) break;
        var changes = [
          for (final c in page)
            if (mayReceive(c, link) && !notBack.contains(c.originDevice)) c,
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
    }
    return sent;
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
      if (athlete == me.personId && change.category != SyncCategory.plan) {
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
    if (link.assistant) return const {};
    return {
      if (link.scopes.contains(SyncCategory.plan)) SyncCategory.plan,
    };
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
