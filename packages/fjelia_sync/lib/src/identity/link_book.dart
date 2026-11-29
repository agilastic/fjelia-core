/// This person's coach ↔ athlete links (docs/identity-and-sync-security.md,
/// section 6.4): agreed nearby at a sync, or from afar by an invitation
/// through the relay; what changes later (the athlete's sharing, an end)
/// goes to the other person and to this person's own other devices.
///
/// From afar: the coach makes an invitation and sends it however they like.
/// The athlete opens it, sees the six-digit code and answers with a signed
/// proposal. The coach sees the same code with the answer, and accepts once
/// both read the code to each other; the agreement then goes back to the
/// athlete. Until then nothing is shared.
library;

import 'dart:convert';
import 'dart:math' show max;
import 'dart:typed_data';

import 'package:fjelia_core/services/sync/sync_tables.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_data/messages.dart';
import 'package:fjelia_data/sync.dart' show StoredInvite, StoredLink, SyncStore;

import 'crypto.dart';
import 'device_list.dart';
import 'link.dart';
import 'person.dart';
import 'profile.dart';

/// How much an athlete may write with a request.
const maxRequestNote = 500;

/// An answer to one of this coach's invitations, waiting to be accepted.
class LinkRequest {
  const LinkRequest({
    required this.token,
    required this.athlete,
    required this.name,
    required this.code,
    required this.scopes,
    required this.answered,
    this.note = '',
  });

  final String token, athlete, name;

  /// The six-digit code the athlete's screen shows too.
  final String code;

  /// What the athlete offers to share.
  final Set<SyncCategory> scopes;
  final DateTime answered;

  /// What the athlete wrote with it (their goal, their experience); empty
  /// without.
  final String note;
}

class LinkBook {
  LinkBook(this.db, this.identity);

  /// Where people and links are kept (a coach's own database).
  final AppDatabase db;
  final PersonIdentity? Function() identity;

  /// How long an invitation can be answered.
  static const inviteLifetime = Duration(days: 14);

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
  /// the coach at the next sync, nearby or through the relay. Null when
  /// this person is not the athlete of an active link [id]. [ai]: whether
  /// FjeliaAI may analyse it for the coach; null keeps what holds.
  Future<CoachLink?> changeSharing(
    String id,
    Set<SyncCategory> scopes, {
    bool? ai,
    Set<SyncCategory>? writes,
  }) async {
    final me = identity();
    final stored = await db.syncLink(id);
    if (me == null || stored == null || stored.athlete != me.personId) {
      return null;
    }
    final link = await _check(me, stored);
    final next = link?.takingSharing(
      _roundTrip(
        link.signSharing(
          me.person,
          scopes,
          ai: ai ?? link.aiAllowed,
          writes: writes ?? link.writes,
        ),
      ),
      me.person.spki,
    );
    if (next == null) return null;
    await _keepAndTell(me, next);
    return next;
  }

  /// Ends the link [id] from this side; nothing new passes from now on.
  /// [forget]: as the athlete, ask the coach to delete this athlete's data.
  Future<CoachLink?> endLink(String id, {bool forget = false}) async {
    final me = identity();
    final stored = await db.syncLink(id);
    if (me == null || stored == null) return null;
    final link = await _check(me, stored);
    if (link == null || !link.active) return link;
    final (coachKey, athleteKey) = await _keys(me, link.coach, link.athlete);
    if (coachKey == null || athleteKey == null) return null;
    final next = link.takingEnd(
      _roundTrip(link.signEnd(me.person, forget: forget)),
      coachKey: coachKey,
      athleteKey: athleteKey,
    );
    if (next == null) return null;
    await _keepAndTell(me, next);
    return next;
  }

  // --- Nearby (PersonSide) -------------------------------------------------

  /// The athlete's proposal for the coach met nearby: a link that keeps
  /// sharing [sharing], or what changed on the link there was. An ended
  /// link is not made again by the pairing.
  Future<Map<String, Object>> proposeTo(
    String coach,
    Set<SyncCategory>? sharing,
  ) async {
    final me = identity()!;
    final links = await db.syncLinks(person: coach);
    if (links.isNotEmpty) return {'link_state': stateOf(links.first)};
    final record = CoachLink.record(
      coach: coach,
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

  /// The coach's side of a proposal from an athlete met: signed by the
  /// coach too, kept, and the agreement to send back; null when it is not
  /// a link of this coach with someone known.
  Future<Map<String, Object>?> countersign(Map proposal) async {
    final me = identity()!;
    final record = (proposal['link'] as Map).cast<String, dynamic>();
    final athlete = record['athlete'];
    if (athlete is! String) return null;
    final athleteKey = await keyOf(athlete);
    if (athleteKey == null) return null;
    for (final l in await db.syncLinks(person: athlete)) {
      if (l.active && l.coach == me.personId) {
        return (jsonDecode(l.agreement) as Map).cast<String, Object>();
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
    await _tellOwnDevices(me, link);
    return link.agreement.cast<String, Object>();
  }

  /// An agreement signed by both: kept unless a link with the same person
  /// holds already. This person must be in it, and the other person known.
  /// With [tell], this person's other devices learn it too (an agreement
  /// that came only to this device, nearby).
  Future<CoachLink?> keepAgreement(Map agreement, {bool tell = false}) async {
    final me = identity();
    if (me == null) return null;
    final signed = agreement.cast<String, dynamic>();
    final record = signed['link'];
    if (record is! Map) return null;
    final coach = record['coach'], athlete = record['athlete'];
    if (coach is! String || athlete is! String) return null;
    if (coach != me.personId && athlete != me.personId) return null;
    final (coachKey, athleteKey) = await _keys(me, coach, athlete);
    if (coachKey == null || athleteKey == null) return null;
    final link = CoachLink.verified(
      signed,
      coachKey: coachKey,
      athleteKey: athleteKey,
    );
    if (link == null) return null;
    final known = await db.syncLink(link.id);
    if (known != null) return _check(me, known);
    final holds = (await db.syncLinks(person: athlete))
        .any((l) => l.active && l.coach == coach && l.athlete == athlete);
    if (holds) return null;
    await db.saveSyncLink(link.toStored());
    if (tell) await _tellOwnDevices(me, link);
    await _sendProfileTo({link.other(me.personId)});
    return link;
  }

  /// [link] as the other side sends it: what changed after the agreement.
  static Map<String, Object> stateOf(StoredLink l) => {
    'id': l.id,
    if (l.sharing != null) 'sharing': jsonDecode(l.sharing!) as Object,
    if (l.end != null) 'end': jsonDecode(l.end!) as Object,
  };

  /// Takes the other side's newer sharing or end of a link both have, and
  /// returns this side's state of it after; null for a link not known here.
  Future<Map<String, Object>?> merge(Map state) async {
    final me = identity();
    final id = state['id'];
    final stored = id is String ? await db.syncLink(id) : null;
    if (me == null || stored == null) return null;
    var link = await _check(me, stored);
    if (link == null) return null;
    final (coachKey, athleteKey) = await _keys(me, link.coach, link.athlete);
    if (coachKey == null || athleteKey == null) return null;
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
    return stateOf(changed);
  }

  // --- From afar: the coach ------------------------------------------------

  /// A new invitation from this person, named [name] for the athlete.
  Future<LinkInvite> invite(
    String name, {
    bool assistant = false,
    DateTime? now,
  }) async {
    final me = identity() ?? (throw StateError('no identity'));
    final invite = LinkInvite.create(
      coach: me.personId,
      name: name,
      assistant: assistant,
    );
    await db.saveSyncInvite(invite.token, now ?? DateTime.now());
    return invite;
  }

  static const _standingSchema =
      'CREATE TABLE IF NOT EXISTS coach_standing_invite ('
      'token TEXT PRIMARY KEY, name TEXT NOT NULL)';

  /// The invitation a coach listed in the directory: any athlete may answer
  /// it, each answer waiting to be accepted like any other; it holds until
  /// [endStandingInvite]. The same one each time.
  Future<LinkInvite> standingInvite(String name) async {
    final me = identity() ?? (throw StateError('no identity'));
    await db.customStatement(_standingSchema);
    final row = await db
        .customSelect('SELECT token FROM coach_standing_invite')
        .getSingleOrNull();
    if (row != null) {
      await db.customStatement('UPDATE coach_standing_invite SET name = ?', [
        name,
      ]);
      return LinkInvite(
        coach: me.personId,
        name: name,
        token: row.read<String>('token'),
      );
    }
    final invite = LinkInvite.create(coach: me.personId, name: name);
    await db.customStatement(
      'INSERT INTO coach_standing_invite (token, name) VALUES (?, ?)',
      [invite.token, name],
    );
    return invite;
  }

  /// No more answers to the standing invitation (the listing came down);
  /// those that came already still wait.
  Future<void> endStandingInvite() async {
    await db.customStatement(_standingSchema);
    await db.customStatement('DELETE FROM coach_standing_invite');
  }

  Future<String?> _standingToken() async {
    await db.customStatement(_standingSchema);
    return (await db
            .customSelect('SELECT token FROM coach_standing_invite')
            .getSingleOrNull())
        ?.read<String>('token');
  }

  /// Answers to this person's invitations, waiting to be accepted.
  Future<List<LinkRequest>> requests() async {
    final me = identity();
    if (me == null) return const [];
    return [for (final i in await db.openSyncInvites()) ?_requestOf(me, i)];
  }

  /// Accepts the answer to the invitation [token], once both read the same
  /// code: the link holds, and the agreement goes to the athlete.
  Future<CoachLink?> accept(String token) async {
    final me = identity();
    final invite = await db.syncInvite(token);
    if (me == null || invite == null || invite.done) return null;
    final request = _requestOf(me, invite);
    if (request == null) return null;
    final proposal = jsonDecode(invite.proposal!) as Map<String, dynamic>;
    final list = DeviceList.verified(
      jsonDecode(invite.list!) as Map<String, dynamic>,
      person: request.athlete,
    );
    if (list == null) return null;
    final record = (proposal['link'] as Map).cast<String, dynamic>();
    final link = CoachLink.verified(
      {
        'link': record,
        'athlete_sig': proposal['athlete_sig'],
        'coach_sig': CoachLink.sign(me.person, record),
      },
      coachKey: me.person.spki,
      athleteKey: list.personKey,
    );
    if (link == null) return null;
    await db.savePerson(
      MessagePerson(
        person: request.athlete,
        name: request.name,
        role: PersonRole.athlete,
        deviceList: invite.list,
        listVersion: list.version,
      ),
    );
    await db.saveSyncLink(link.toStored());
    await db.closeSyncInvite(token);
    await _sendProfileTo({request.athlete});
    await _queue(
      {request.athlete, me.personId},
      {
        'agreed': link.agreement,
        'person': {'list': jsonDecode(invite.list!), 'name': request.name},
      },
    );
    return link;
  }

  /// Declines the answer to [token]; the invitation cannot be used again.
  Future<void> decline(String token) => db.closeSyncInvite(token);

  LinkRequest? _requestOf(PersonIdentity me, StoredInvite i) {
    final athlete = i.athlete;
    if (athlete == null || i.proposal == null || i.answered == null) {
      return null;
    }
    // An answer to the standing invitation is kept as `token.athlete`; its
    // code is the standing invitation's.
    final invite = LinkInvite(
      coach: me.personId,
      name: '',
      token: i.token.split('.').first,
    );
    final proposal = jsonDecode(i.proposal!) as Map;
    final record = proposal['link'] as Map<String, dynamic>;
    return LinkRequest(
      token: i.token,
      athlete: athlete,
      name: i.name ?? 'Unknown',
      code: invite.code(athlete),
      scopes: {
        for (final n in record['scopes'] as List)
          ?SyncCategory.values.asNameMap()[n],
      },
      answered: i.answered!,
      note: proposal['note'] as String? ?? '',
    );
  }

  // --- From afar: the athlete ----------------------------------------------

  /// Answers [invite] with a proposal sharing [scopes], to go through the
  /// relay. [coachList] is the coach's signed device list from the relay.
  /// Returns the code to read to the coach, or null when the list is not
  /// the inviting coach's.
  Future<String?> answer(
    LinkInvite invite,
    Map<String, dynamic> coachList, {
    required String name,
    Set<SyncCategory> scopes = defaultLinkScopes,
    String note = '',
  }) async {
    final me = identity() ?? (throw StateError('no identity'));
    if (invite.coach == me.personId) return null;
    final said = note.trim();
    final list = DeviceList.verified(coachList, person: invite.coach);
    if (list == null) return null;
    final known = (await db.people())
        .where((p) => p.person == invite.coach)
        .firstOrNull;
    await db.savePerson(
      MessagePerson(
        person: invite.coach,
        name: known?.name ?? invite.name,
        role: PersonRole.coach,
        deviceList: jsonEncode(coachList),
        listVersion: list.version,
      ),
    );
    final record = CoachLink.record(
      coach: invite.coach,
      athlete: me.personId,
      scopes: scopes,
      assistant: invite.assistant,
    );
    await _queue(
      {invite.coach},
      {
        'request': {
          'token': invite.token,
          'link': record,
          'athlete_sig': CoachLink.sign(me.person, record),
          'name': name,
          'list': me.signedList,
          'note': ?(said.isEmpty
              ? null
              : said.substring(0, said.length.clamp(0, maxRequestNote))),
        },
      },
    );
    return invite.code(me.personId);
  }

  // --- Through the relay ---------------------------------------------------

  /// Whether someone this person does not know yet may write: only while an
  /// invitation is open, and then only to answer it.
  Future<bool> expectsStrangers() async =>
      await _standingToken() != null ||
      (await db.openSyncInvites()).any((i) => i.answered == null);

  /// Takes a link record that came through the relay from [from] (the
  /// envelope's person, already checked). False when it was not one, or
  /// not taken.
  Future<bool> take(Map record, String from) async {
    final me = identity();
    if (me == null) return false;
    if (record['request'] case final Map request) {
      return from != me.personId && await _takeRequest(me, request, from);
    }
    if (record['agreed'] case final Map agreed) {
      if (record['person'] case final Map other) {
        await _meet(me, other, agreed, from);
      }
      return await keepAgreement(agreed) != null;
    }
    if (record['state'] case final Map state) {
      return await merge(state) != null;
    }
    if (record['profile'] != null) {
      return takeProfile(record['profile'], from);
    }
    if (record['nickname'] case final Map n when from == me.personId) {
      final person = n['person'], nickname = n['nickname'];
      if (person is! String || (nickname != null && nickname is! String)) {
        return false;
      }
      await db.setNickname(person, nickname as String?);
      return true;
    }
    return false;
  }

  // --- Names and photos ----------------------------------------------------

  /// This person's name and [photo] (small already: at most
  /// [maxProfilePhotoBytes]) from now on, for everyone they are linked with
  /// and for their own devices.
  Future<void> publishProfile({required String name, Uint8List? photo}) async {
    final me = identity() ?? (throw StateError('no identity'));
    final clean = name.trim();
    if (clean.isEmpty || clean.length > 80) {
      throw ArgumentError.value(name, 'name');
    }
    if (photo != null && photo.length > maxProfilePhotoBytes) {
      throw ArgumentError('photo too large');
    }
    final self = await db.self();
    await db.savePerson(
      MessagePerson(person: me.personId, name: clean, role: PersonRole.self),
    );
    final profile = Profile(
      person: me.personId,
      name: clean,
      photo: photo,
      version: max(
        DateTime.now().millisecondsSinceEpoch,
        (self?.profileVersion ?? 0) + 1,
      ),
    );
    await db.saveProfile(
      me.personId,
      name: clean,
      photo: photo,
      version: profile.version,
    );
    await _queue(
      {...await _linkedPeople(me), me.personId},
      {'profile': profile.signed(me.person)},
    );
  }

  /// This person's profile as it is now, signed; made from their name when
  /// they never set one. Null before they have an identity.
  Future<Map<String, Object>?> ownProfile() async {
    final me = identity();
    final self = await db.self();
    if (me == null || self == null) return null;
    final version = max(self.profileVersion, 1);
    if (self.profileVersion == 0) {
      await db.saveProfile(
        me.personId,
        name: self.name,
        photo: null,
        version: version,
      );
    }
    return Profile(
      person: me.personId,
      name: self.name,
      photo: self.photo,
      version: version,
    ).signed(me.person);
  }

  /// [signed], the profile of [from] (a person known here, or this one):
  /// kept when its signature holds and it is newer.
  Future<bool> takeProfile(Object? signed, String from) async {
    final me = identity();
    if (me == null || signed is! Map) return false;
    final key = from == me.personId ? me.person.spki : await keyOf(from);
    if (key == null) return false;
    final profile = Profile.verified(signed, key);
    if (profile == null) return false;
    return db.saveProfile(
      profile.person,
      name: profile.name,
      photo: profile.photo,
      version: profile.version,
    );
  }

  /// What this person calls [person] (null: their own name again); their
  /// other devices learn it, nobody else.
  Future<void> setNickname(String person, String? nickname) async {
    final me = identity() ?? (throw StateError('no identity'));
    final clean = nickname?.trim();
    final value = clean == null || clean.isEmpty
        ? null
        : clean.substring(0, clean.length.clamp(0, 80));
    await db.setNickname(person, value);
    await _queue(
      {me.personId},
      {
        'nickname': {'person': person, 'nickname': value},
      },
    );
  }

  Future<Set<String>> _linkedPeople(PersonIdentity me) async => {
    for (final l in await db.syncLinks(person: me.personId))
      if (l.active) l.coach == me.personId ? l.athlete : l.coach,
  };

  Future<void> _sendProfileTo(Set<String> people) async {
    final profile = await ownProfile();
    if (profile != null) await _queue(people, {'profile': profile});
  }

  Future<bool> _takeRequest(PersonIdentity me, Map r, String from) async {
    final given = r['token'], name = r['name'];
    if (given is! String || name is! String) return false;
    // The standing invitation: a waiting answer of its own per athlete.
    final standing = given == await _standingToken();
    final token = standing ? '$given.$from' : given;
    if (standing) await db.saveSyncInvite(token, DateTime.now());
    final invite = await db.syncInvite(token);
    if (invite == null || invite.done || invite.answered != null) return false;
    if (!standing && DateTime.now().difference(invite.made) > inviteLifetime) {
      return false;
    }
    final record = r['link'];
    if (record is! Map || r['list'] is! Map) return false;
    if (record['coach'] != me.personId || record['athlete'] != from) {
      return false;
    }
    final list = DeviceList.verified(
      (r['list'] as Map).cast<String, dynamic>(),
      person: from,
    );
    final sig = r['athlete_sig'];
    if (list == null || sig is! String) return false;
    final signed = verify(
      list.personKey,
      utf8.encode(canonicalJson(record)),
      base64.decode(sig),
    );
    if (!signed) return false;
    final clean = name.trim();
    final note = r['note'] is String ? (r['note'] as String).trim() : '';
    return db.answerSyncInvite(
      token,
      athlete: from,
      name: clean.isEmpty || clean.length > 80 ? 'Unknown' : clean,
      proposal: jsonEncode({
        'link': record,
        'athlete_sig': sig,
        if (note.isNotEmpty && note.length <= maxRequestNote) 'note': note,
      }),
      list: jsonEncode(r['list']),
    );
  }

  /// On this person's other device: the other person of a link agreed on
  /// one of their devices, so the agreement can be checked.
  Future<void> _meet(
    PersonIdentity me,
    Map other,
    Map agreed,
    String from,
  ) async {
    if (from != me.personId) return;
    final record = agreed['link'];
    final signed = other['list'];
    if (record is! Map || signed is! Map) return;
    final person = record['coach'] == me.personId
        ? record['athlete']
        : record['coach'];
    if (person is! String || await keyOf(person) != null) return;
    final list = DeviceList.verified(
      signed.cast<String, dynamic>(),
      person: person,
    );
    if (list == null) return;
    final name = other['name'];
    await db.savePerson(
      MessagePerson(
        person: person,
        name: name is String && name.length <= 80 ? name : 'Unknown',
        role: record['coach'] == me.personId
            ? PersonRole.athlete
            : PersonRole.coach,
        deviceList: jsonEncode(signed),
        listVersion: list.version,
      ),
    );
  }

  /// Link records waiting for the relay: (id, people, record).
  Future<List<({int id, Set<String> people, Map<String, dynamic> record})>>
  outbox() async => [
    for (final o in await db.linkOutbox())
      (
        id: o.id,
        people: o.people,
        record: jsonDecode(o.payload) as Map<String, dynamic>,
      ),
  ];

  Future<void> sent(int id) => db.linkRecordSent(id);

  Future<void> _queue(Set<String> people, Map<String, Object?> record) =>
      db.queueLinkRecord(people, jsonEncode(record));

  // --- Keys ----------------------------------------------------------------

  Future<void> _keepAndTell(PersonIdentity me, CoachLink link) async {
    await db.saveSyncLink(link.toStored());
    await _queue(
      {link.other(me.personId), me.personId},
      {'state': stateOf(link.toStored())},
    );
  }

  /// This person's other devices learn a link agreed here.
  Future<void> _tellOwnDevices(PersonIdentity me, CoachLink link) async {
    if (me.list.devices.length < 2) return;
    final other = link.other(me.personId);
    final known = (await db.people())
        .where((p) => p.person == other)
        .firstOrNull;
    if (known?.deviceList == null) return;
    await _queue(
      {me.personId},
      {
        'agreed': link.agreement,
        'person': {'list': jsonDecode(known!.deviceList!), 'name': known.name},
      },
    );
  }

  Future<(List<int>?, List<int>?)> _keys(
    PersonIdentity me,
    String coach,
    String athlete,
  ) async => (
    coach == me.personId ? me.person.spki : await keyOf(coach),
    athlete == me.personId ? me.person.spki : await keyOf(athlete),
  );

  Future<CoachLink?> _check(PersonIdentity me, StoredLink stored) async {
    final (coachKey, athleteKey) = await _keys(
      me,
      stored.coach,
      stored.athlete,
    );
    if (coachKey == null || athleteKey == null) return null;
    return CoachLink.fromStored(
      stored,
      coachKey: coachKey,
      athleteKey: athleteKey,
    );
  }

  /// The person key of someone known, from their kept device list.
  Future<List<int>?> keyOf(String person) async {
    for (final p in await db.people()) {
      if (p.person != person || p.deviceList == null) continue;
      return DeviceList.verified(
        jsonDecode(p.deviceList!) as Map<String, dynamic>,
        person: person,
      )?.personKey;
    }
    return null;
  }

  static Map<String, dynamic> _roundTrip(Map<String, Object> m) =>
      jsonDecode(jsonEncode(m)) as Map<String, dynamic>;
}
