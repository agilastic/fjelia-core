/// Meeting nearby (docs/identity-and-sync-security.md, section 13): over a
/// pairing already trusted, a coach and an athlete learn each other's person
/// and devices, and an athlete's own computer joins the person of the
/// athlete's phone, so messages reach all of them.
///
/// The phone (the sync client) starts: it sends its person; the computer
/// answers with its own and with what the pairing is to it. For the
/// athlete's own computer the phone then adds it to the device list and
/// hands over the person key. With a coach, the phone then proposes a link
/// that shares what the pairing shares today, and the computer signs it too
/// (section 13).
library;

import 'dart:convert';

import 'package:fjelia_data/database.dart';
import 'package:fjelia_data/messages.dart';
import 'package:fjelia_core/services/sync/sync_tables.dart';
import 'package:fjelia_data/sync.dart'
    show PeerRole, StoredLink, SyncPeer, SyncStore;

import '../identity.dart' show SecretStore;
import 'device_list.dart';
import 'link.dart';
import 'person.dart';

const personPath = '/v1/person';

/// One side's person: who they are and the store their identity is kept in.
class PersonSide {
  PersonSide({
    required this.db,
    required this.store,
    required this.identity,
    required this.name,
    this.onChanged,
  });

  /// Where people and messages are kept (a coach's own database).
  final AppDatabase db;
  final SecretStore store;

  /// This device's identity, or null while it has none (the first start
  /// makes it).
  final PersonIdentity? Function() identity;

  /// This person's name as others see it.
  final String Function() name;

  /// After the identity changed (a computer joined the phone's person).
  final void Function(PersonIdentity identity)? onChanged;

  Map<String, Object> _hello(PersonIdentity me) => {
    'v': 1,
    'list': me.signedList,
    'name': name(),
  };

  /// The phone's first message.
  Map<String, Object>? hello() {
    final me = identity();
    return me == null ? null : _hello(me);
  }

  /// The computer's answer to [body] from [peer].
  Future<Map<String, Object>> answer(SyncPeer peer, Map body) async {
    final me = identity() ?? (throw StateError('no identity'));
    if (body['join'] case final Map join) {
      return {'joined': await _join(me, join)};
    }
    if (body['link'] case final Map proposal) {
      if (peer.role != PeerRole.athlete) return {'linked': false};
      return await _countersign(me, proposal) ?? {'linked': false};
    }
    if (body['link_state'] case final Map state) {
      if (peer.role != PeerRole.athlete) return {'linked': false};
      return {'link_state': ?await _merge(me, state)};
    }
    final list = DeviceList.verified(
      (body['list'] as Map).cast<String, dynamic>(),
    );
    if (list == null) throw const FormatException('device list');
    if (peer.role == PeerRole.athlete) {
      await _keep(list, body['list'], body['name'], PersonRole.athlete);
      return {..._hello(me), 'role': 'coach'};
    }
    // The athlete's own phone: this computer becomes one of its devices.
    final device = me.list.device(me.deviceId)!;
    return {..._hello(me), 'role': 'self', 'device': device.toJson()};
  }

  /// What the phone makes of the computer's [answer]: the follow-up to send,
  /// if any. [sharing] is what the pairing sends the computer today, which a
  /// link made from it keeps sharing.
  Future<Map<String, Object>?> met(
    Map answer, {
    Set<SyncCategory>? sharing,
  }) async {
    final me = identity();
    if (me == null) return null;
    if (answer['link'] case final Map agreement) {
      await _keepLink(me, agreement);
      return null;
    }
    if (answer['link_state'] case final Map state) {
      await _merge(me, state);
      return null;
    }
    if (answer['list'] is! Map) return null; // joined, linked: nothing more
    final list = DeviceList.verified(
      (answer['list'] as Map).cast<String, dynamic>(),
    );
    if (list == null) return null;
    if (answer['role'] == 'coach') {
      await _keep(list, answer['list'], answer['name'], PersonRole.coach);
      // A link there was: what each side changed (sharing, an end) goes
      // both ways. An ended one is not made again by the pairing.
      final links = await db.syncLinks(person: list.person);
      if (links.isNotEmpty) {
        return {'link_state': _stateOf(links.first)};
      }
      final record = CoachLink.record(
        coach: list.person,
        athlete: me.personId,
        scopes: sharing ?? defaultLinkScopes,
      );
      return {
        'link': {
          'link': record,
          'athlete_sig': CoachLink.sign(me.person, record),
        },
      };
    }
    if (answer['role'] != 'self' || list.person == me.personId) return null;
    final device = ListedDevice.fromJson(
      (answer['device'] as Map).cast<String, dynamic>(),
    );
    if (!list.devices.any((d) => d.id == device.id)) return null;
    if (me.list.device(device.id) == null) {
      me.list = me.list.adding(device, DateTime.now());
      await me.saveList(store);
    }
    return {
      'join': {'person_key': me.person.scalarHex, 'list': me.signedList},
    };
  }

  Future<void> _keep(
    DeviceList list,
    Object? signed,
    Object? name,
    PersonRole role,
  ) => db.savePerson(
    MessagePerson(
      person: list.person,
      name: name is String && name.trim().isNotEmpty && name.length <= 80
          ? name.trim()
          : 'Unknown',
      role: role,
      deviceList: jsonEncode(signed),
      listVersion: list.version,
    ),
  );

  Future<bool> _linked({
    required String coach,
    required String athlete,
  }) async =>
      (await db.syncLinks(person: athlete))
          .any((l) => l.active && l.coach == coach && l.athlete == athlete);

  /// This person's links, checked again, the newest first.
  Future<List<CoachLink>> links() async {
    final me = identity();
    if (me == null) return const [];
    return [
      for (final stored in await db.syncLinks(person: me.personId))
        ?await _check(me, stored),
    ];
  }

  /// The athlete shares [scopes] on the link [id] from now on; it reaches
  /// the coach at the next sync. Null when this person is not the athlete of
  /// an active link [id].
  Future<CoachLink?> changeSharing(String id, Set<SyncCategory> scopes) async {
    final me = identity();
    final stored = await db.syncLink(id);
    if (me == null || stored == null || stored.athlete != me.personId) {
      return null;
    }
    final link = await _check(me, stored);
    final next = link?.takingSharing(
      jsonDecode(jsonEncode(link.signSharing(me.person, scopes))),
      me.person.spki,
    );
    if (next == null) return null;
    await db.saveSyncLink(next.toStored());
    return next;
  }

  /// Ends the link [id] from this side; nothing new passes from now on.
  Future<CoachLink?> endLink(String id) async {
    final me = identity();
    final stored = await db.syncLink(id);
    if (me == null || stored == null) return null;
    final link = await _check(me, stored);
    if (link == null || !link.active) return link;
    final other = await _keyOf(link.other(me.personId));
    if (other == null) return null;
    final mine = me.person.spki;
    final next = link.takingEnd(
      jsonDecode(jsonEncode(link.signEnd(me.person))),
      coachKey: link.coach == me.personId ? mine : other,
      athleteKey: link.athlete == me.personId ? mine : other,
    );
    if (next == null) return null;
    await db.saveSyncLink(next.toStored());
    return next;
  }

  Future<CoachLink?> _check(PersonIdentity me, StoredLink stored) async {
    final mine = me.person.spki;
    final coachKey = stored.coach == me.personId
        ? mine
        : await _keyOf(stored.coach);
    final athleteKey = stored.athlete == me.personId
        ? mine
        : await _keyOf(stored.athlete);
    if (coachKey == null || athleteKey == null) return null;
    return CoachLink.fromStored(
      stored,
      coachKey: coachKey,
      athleteKey: athleteKey,
    );
  }

  static Map<String, Object> _stateOf(StoredLink l) => {
    'id': l.id,
    if (l.sharing != null) 'sharing': jsonDecode(l.sharing!) as Object,
    if (l.end != null) 'end': jsonDecode(l.end!) as Object,
  };

  /// Takes the other side's newer sharing or end of a link both have, and
  /// returns this side's state of it after; null for a link not known here.
  Future<Map<String, Object>?> _merge(PersonIdentity me, Map state) async {
    final id = state['id'];
    final stored = id is String ? await db.syncLink(id) : null;
    if (stored == null) return null;
    var link = await _check(me, stored);
    if (link == null) return null;
    final mine = me.person.spki;
    final other = await _keyOf(link.other(me.personId));
    if (other == null) return null;
    final coachKey = link.coach == me.personId ? mine : other;
    final athleteKey = link.athlete == me.personId ? mine : other;
    if (state['sharing'] case final Map sharing) {
      link =
          link.takingSharing(sharing.cast<String, dynamic>(), athleteKey) ??
          link;
    }
    if (state['end'] case final Map end) {
      link =
          link.takingEnd(
            end.cast<String, dynamic>(),
            coachKey: coachKey,
            athleteKey: athleteKey,
          ) ??
          link;
    }
    final changed = link.toStored();
    if (changed.sharing != stored.sharing || changed.end != stored.end) {
      await db.saveSyncLink(changed);
    }
    return _stateOf(changed);
  }

  /// The person key of someone met, from their kept device list.
  Future<List<int>?> _keyOf(String person) async {
    for (final p in await db.people()) {
      if (p.person != person || p.deviceList == null) continue;
      return DeviceList.verified(
        jsonDecode(p.deviceList!) as Map<String, dynamic>,
        person: person,
      )?.personKey;
    }
    return null;
  }

  /// The coach's side: the athlete's proposal signed by the coach too, kept
  /// and sent back; null when it is not a link of this coach with an athlete
  /// met.
  Future<Map<String, Object>?> _countersign(
    PersonIdentity me,
    Map proposal,
  ) async {
    final record = (proposal['link'] as Map).cast<String, dynamic>();
    final athlete = record['athlete'];
    if (athlete is! String) return null;
    final athleteKey = await _keyOf(athlete);
    if (athleteKey == null) return null;
    for (final l in await db.syncLinks(person: athlete)) {
      if (l.active && l.coach == me.personId) {
        return {'link': jsonDecode(l.agreement) as Object};
      }
    }
    final link = CoachLink.verified(
      {
        'link': record,
        'athlete_sig': proposal['athlete_sig'],
        'coach_sig': CoachLink.sign(me.person, record),
      },
      coachKey: me.person.spki,
      athleteKey: athleteKey,
    );
    if (link == null) return null;
    await db.saveSyncLink(link.toStored());
    return {'link': link.agreement.cast<String, Object>()};
  }

  /// The athlete's side: the agreement the coach signed.
  Future<void> _keepLink(PersonIdentity me, Map agreement) async {
    final signed = agreement.cast<String, dynamic>();
    final coach = (signed['link'] as Map?)?['coach'];
    if (coach is! String) return;
    final coachKey = await _keyOf(coach);
    if (coachKey == null) return;
    final link = CoachLink.verified(
      signed,
      coachKey: coachKey,
      athleteKey: me.person.spki,
    );
    if (link == null || await _linked(coach: coach, athlete: me.personId)) {
      return;
    }
    await db.saveSyncLink(link.toStored());
  }

  Future<bool> _join(PersonIdentity me, Map join) async {
    final adopted = await me.adopt(
      store,
      personKey: join['person_key'] as String,
      signed: (join['list'] as Map).cast<String, dynamic>(),
    );
    if (adopted == null) return false;
    final old = await db.self();
    await db.savePerson(
      MessagePerson(
        person: adopted.personId,
        name: name(),
        role: PersonRole.self,
      ),
    );
    if (old != null && old.person != adopted.personId) {
      await db.forgetPerson(old.person);
    }
    onChanged?.call(adopted);
    return true;
  }
}
