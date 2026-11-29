/// Coach ↔ athlete links (docs/identity-and-sync-security.md, section 6.4):
/// agreed by both people, with what the athlete shares, until either ends
/// it.
///
/// Three signed records make up a link, each kept as signed:
///
/// - the agreement `{"link": {...}, "coach_sig": …, "athlete_sig": …}`,
///   signed by both person keys;
/// - the athlete's sharing `{"sharing": {...}, "sig": …}`: what is shared
///   is the athlete's to change, so a newer version needs only the
///   athlete's signature;
/// - the end `{"end": {...}, "sig": …}`, signed by either person. Final.
library;

import 'dart:convert';

import 'package:fjelia_core/services/sync/sync_change.dart';
import 'package:fjelia_core/services/sync/sync_tables.dart';
import 'package:fjelia_data/sync.dart' show StoredLink;

import '../identity.dart' show randomToken;
import 'crypto.dart';
import 'device_list.dart' show isoSeconds;

/// What a new link shares (remote coaching D6): plan and activities; health,
/// ECG, nutrition and AI coach notes stay back until the athlete turns them
/// on.
const defaultLinkScopes = {SyncCategory.plan, SyncCategory.activities};

/// The categories an athlete can share; `coach` belongs to the coach.
final shareableScopes = {...SyncCategory.values}..remove(SyncCategory.coach);

class CoachLink {
  const CoachLink._({
    required this.coach,
    required this.athlete,
    required this.since,
    required this.scopes,
    required this.agreement,
    this.sharingVersion = 0,
    this.sharing,
    this.ended,
    this.end,
  });

  /// Person ids.
  final String coach, athlete;

  /// When the link was agreed, ISO 8601 UTC.
  final String since;

  /// What the athlete shares now.
  final Set<SyncCategory> scopes;

  /// 0 while the agreement's scopes hold.
  final int sharingVersion;

  /// When either side ended it; null while it holds.
  final String? ended;

  /// Whether the athlete ended it asking the coach to delete their data:
  /// part of the athlete's signed end, so nobody else can ask.
  bool get forgetAsked {
    final r = end?['end'];
    return r is Map && r['forget'] == true && r['by'] == athlete;
  }

  /// The signed records, as they travel and are kept.
  final Map<String, Object?> agreement;
  final Map<String, Object?>? sharing, end;

  bool get active => ended == null;

  /// An assistant coach: sees what the athlete shares, comments and writes,
  /// but changes nothing of the athlete's (their changes are not taken).
  bool get assistant => (agreement['link'] as Map?)?['role'] == 'assistant';

  /// Whether the athlete lets FjeliaAI analyse what they share with this
  /// coach. Health data goes to an AI provider then, so it is the athlete's
  /// own choice, off until they sign a sharing that says so.
  bool get aiAllowed => (sharing?['sharing'] as Map?)?['ai'] == true;

  /// What the coach may change, of what is shared: the athlete's choice in
  /// the signed sharing; until they choose, the plan and their activities'
  /// titles, sports and strength logs. An assistant coach changes nothing.
  Set<SyncCategory> get writes {
    if (assistant) return const {};
    final named = (sharing?['sharing'] as Map?)?['write'];
    final chosen = named is List
        ? _scopes(named) ?? const <SyncCategory>{}
        : defaultCoachWrites;
    return {
      for (final c in chosen)
        if (scopes.contains(c) && coachWritable.containsKey(c)) c,
    };
  }

  /// The same for both sides and stable across sharing changes; a new link
  /// after an ended one has a new id.
  String get id => linkId(coach, athlete, since);

  /// The other person of the link, seen from [person].
  String other(String person) => person == coach ? athlete : coach;

  /// The record both sign to start a link.
  static Map<String, Object> record({
    required String coach,
    required String athlete,
    Set<SyncCategory> scopes = defaultLinkScopes,
    bool assistant = false,
    DateTime? now,
  }) => {
    'v': 1,
    'coach': coach,
    'athlete': athlete,
    'scopes': _names(scopes),
    'since': isoSeconds(now ?? DateTime.now()),
    if (assistant) 'role': 'assistant',
  };

  /// [person]'s signature of [record].
  static String sign(KeyPair person, Map<String, Object?> record) =>
      base64.encode(person.sign(utf8.encode(canonicalJson(record))));

  /// The link of a signed agreement, if both signatures hold for the person
  /// keys [coachKey] and [athleteKey] (SPKI DER) and the record is one.
  static CoachLink? verified(
    Map<String, dynamic> signed, {
    required List<int> coachKey,
    required List<int> athleteKey,
  }) {
    try {
      final r = (signed['link'] as Map).cast<String, dynamic>();
      if (r['v'] != 1) return null;
      if (r['coach'] != idOf(coachKey) || r['athlete'] != idOf(athleteKey)) {
        return null;
      }
      if (r['coach'] == r['athlete']) return null;
      if (r['role'] != null && r['role'] != 'assistant') return null;
      final scopes = _scopes(r['scopes']);
      if (scopes == null || DateTime.tryParse(r['since'] as String) == null) {
        return null;
      }
      final data = utf8.encode(canonicalJson(r));
      if (!verify(coachKey, data, base64.decode(signed['coach_sig']))) {
        return null;
      }
      if (!verify(athleteKey, data, base64.decode(signed['athlete_sig']))) {
        return null;
      }
      return CoachLink._(
        coach: r['coach'] as String,
        athlete: r['athlete'] as String,
        since: r['since'] as String,
        scopes: scopes,
        agreement: {
          'link': r,
          'coach_sig': signed['coach_sig'],
          'athlete_sig': signed['athlete_sig'],
        },
      );
    } on Object {
      return null;
    }
  }

  /// A link kept as its signed records; null when the agreement does not
  /// hold. A sharing or end that does not hold is left out.
  static CoachLink? restore({
    required Map<String, dynamic> agreement,
    Map<String, dynamic>? sharing,
    Map<String, dynamic>? end,
    required List<int> coachKey,
    required List<int> athleteKey,
  }) {
    var link = verified(agreement, coachKey: coachKey, athleteKey: athleteKey);
    if (link == null) return null;
    if (sharing != null) link = link.takingSharing(sharing, athleteKey) ?? link;
    if (end != null) {
      link =
          link.takingEnd(end, coachKey: coachKey, athleteKey: athleteKey) ??
          link;
    }
    return link;
  }

  /// The athlete's new sharing, signed with the athlete's person key.
  ///
  /// [ai] lets FjeliaAI analyse the shared data for the coach ([aiAllowed]);
  /// left out, the sharing says no. [writes]: what the coach may change
  /// ([CoachLink.writes]); left out, the default.
  Map<String, Object> signSharing(
    KeyPair athleteKey,
    Set<SyncCategory> scopes, {
    bool ai = false,
    Set<SyncCategory>? writes,
  }) {
    if (athleteKey.id != athlete) throw ArgumentError('not the athlete');
    final r = <String, Object>{
      'v': 1,
      'link': id,
      'version': sharingVersion + 1,
      'scopes': _names(scopes),
      'ai': ?(ai ? true : null),
      'write': ?(writes == null
          ? null
          : [
              for (final c in SyncCategory.values)
                if (writes.contains(c) && coachWritable.containsKey(c)) c.name,
            ]),
      'at': isoSeconds(DateTime.now()),
    };
    return {'sharing': r, 'sig': sign(athleteKey, r)};
  }

  /// This link with the sharing in [signed]; null unless it is this link's,
  /// newer, and signed by the athlete ([athleteKey]). An ended link keeps
  /// its last sharing.
  CoachLink? takingSharing(Map<String, dynamic> signed, List<int> athleteKey) {
    if (!active || idOf(athleteKey) != athlete) return null;
    try {
      final r = (signed['sharing'] as Map).cast<String, dynamic>();
      if (r['v'] != 1 || r['link'] != id) return null;
      final version = r['version'] as int;
      final scopes = _scopes(r['scopes']);
      if (scopes == null || version <= sharingVersion) return null;
      if (!verify(
        athleteKey,
        utf8.encode(canonicalJson(r)),
        base64.decode(signed['sig'] as String),
      )) {
        return null;
      }
      return CoachLink._(
        coach: coach,
        athlete: athlete,
        since: since,
        scopes: scopes,
        agreement: agreement,
        sharingVersion: version,
        sharing: {'sharing': r, 'sig': signed['sig']},
      );
    } on Object {
      return null;
    }
  }

  /// The end of this link, signed by [person] (either side). [forget]:
  /// the athlete asks the coach to delete their data ([forgetAsked]); only
  /// the athlete can.
  Map<String, Object> signEnd(
    KeyPair person, {
    bool forget = false,
    DateTime? now,
  }) {
    if (person.id != coach && person.id != athlete) {
      throw ArgumentError('not a person of this link');
    }
    final r = <String, Object>{
      'v': 1,
      'link': id,
      'by': person.id,
      'ended': isoSeconds(now ?? DateTime.now()),
      'forget': ?(forget && person.id == athlete ? true : null),
    };
    return {'end': r, 'sig': sign(person, r)};
  }

  /// This link ended by [signed]; null unless it is this link's and signed
  /// by the person it names. An ended link stays ended.
  CoachLink? takingEnd(
    Map<String, dynamic> signed, {
    required List<int> coachKey,
    required List<int> athleteKey,
  }) {
    if (!active) return null;
    try {
      final r = (signed['end'] as Map).cast<String, dynamic>();
      if (r['v'] != 1 || r['link'] != id) return null;
      final key = switch (r['by']) {
        final String by when by == coach && idOf(coachKey) == coach => coachKey,
        final String by when by == athlete && idOf(athleteKey) == athlete =>
          athleteKey,
        _ => null,
      };
      if (key == null || DateTime.tryParse(r['ended'] as String) == null) {
        return null;
      }
      if (!verify(
        key,
        utf8.encode(canonicalJson(r)),
        base64.decode(signed['sig'] as String),
      )) {
        return null;
      }
      return CoachLink._(
        coach: coach,
        athlete: athlete,
        since: since,
        scopes: scopes,
        agreement: agreement,
        sharingVersion: sharingVersion,
        sharing: sharing,
        ended: r['ended'] as String,
        end: {'end': r, 'sig': signed['sig']},
      );
    } on Object {
      return null;
    }
  }

  /// As the database keeps it.
  StoredLink toStored() => StoredLink(
    id: id,
    coach: coach,
    athlete: athlete,
    since: since,
    scopes: scopes,
    agreement: jsonEncode(agreement),
    ended: ended,
    sharing: sharing == null ? null : jsonEncode(sharing),
    end: end == null ? null : jsonEncode(end),
  );

  /// [stored] checked again against the two person keys; null when its
  /// agreement does not hold.
  static CoachLink? fromStored(
    StoredLink stored, {
    required List<int> coachKey,
    required List<int> athleteKey,
  }) {
    Map<String, dynamic>? decode(String? text) =>
        text == null ? null : jsonDecode(text) as Map<String, dynamic>;
    try {
      return restore(
        agreement: decode(stored.agreement)!,
        sharing: decode(stored.sharing),
        end: decode(stored.end),
        coachKey: coachKey,
        athleteKey: athleteKey,
      );
    } on FormatException {
      return null;
    }
  }

  static List<String> _names(Set<SyncCategory> scopes) => [
    for (final c in SyncCategory.values)
      if (scopes.contains(c) && shareableScopes.contains(c)) c.name,
  ];

  static Set<SyncCategory>? _scopes(Object? names) {
    if (names is! List) return null;
    final out = <SyncCategory>{};
    for (final n in names) {
      final c = SyncCategory.values.asNameMap()[n];
      if (c == null || !shareableScopes.contains(c)) return null;
      out.add(c);
    }
    return out;
  }
}

/// The id of the link between [coach] and [athlete] agreed at [since].
String linkId(String coach, String athlete, String since) => idOf(
  utf8.encode(
    canonicalJson({'coach': coach, 'athlete': athlete, 'since': since}),
  ),
);

/// Whether [change] may go to the other person of [link], by either
/// transport: nothing once the link ended, and only what the athlete
/// shares. The same rule both ways, so a coach's plan edit reaches the
/// athlete only while the plan is shared.
bool mayReceive(SyncChange change, CoachLink link) =>
    link.active && link.scopes.contains(change.category);

/// What a coach may ever change, by area: the plan whole; of activities
/// only titles, sports and strength logs; of health only zones and
/// thresholds. Never a recording, a measurement or a deletion.
const coachWritable = <SyncCategory, Set<String>?>{
  SyncCategory.plan: null,
  SyncCategory.activities: {
    'activity_titles',
    'activity_sports',
    'strength_activity_logs',
    'strength_performed_exercises',
    'strength_performed_sets',
  },
  SyncCategory.health: {
    'hr_zone_definitions',
    'threshold_records',
    'athlete_thresholds',
  },
};

/// What a coach may change until the athlete chooses.
const defaultCoachWrites = {SyncCategory.plan, SyncCategory.activities};

/// Whether [change] is one the coach of [link] may make to the athlete's
/// data.
bool coachMayWrite(SyncChange change, CoachLink link) {
  if (!link.active || !link.writes.contains(change.category)) return false;
  final tables = coachWritable[change.category];
  return tables == null || tables.contains(change.table);
}

/// What a coach sends an athlete to start a link from afar, however they
/// like (a message, an email): who the coach is and a one-time token. The
/// athlete's app then shows the six-digit code of the two people, and the
/// coach's shows the same before the link counts.
class LinkInvite {
  const LinkInvite({
    required this.coach,
    required this.name,
    required this.token,
    this.assistant = false,
  });

  /// A new invitation from [coach].
  factory LinkInvite.create({
    required String coach,
    required String name,
    bool assistant = false,
  }) => LinkInvite(
    coach: coach,
    name: name,
    token: randomToken(16),
    assistant: assistant,
  );

  /// From an assistant coach, who sees but does not change the plan.
  final bool assistant;

  static const version = 1;

  /// The coach's person id.
  final String coach;

  /// The coach's name as the athlete will see it before the link.
  final String name;
  final String token;

  /// The code both read to each other once [athlete] answered.
  String code(String athlete) =>
      confirmCode(base64Url.decode(base64Url.normalize(token)), coach, athlete);

  Map<String, String> get _fields => {
    'v': '$version',
    'c': coach,
    'n': name,
    't': token,
    if (assistant) 'r': 'a',
  };

  /// The invitation as the coach sends it: a web address any message or
  /// mail app makes tappable. What follows `#` stays in the browser; the
  /// page there opens Fjelia with [appUri].
  Uri toUri() => Uri(
    scheme: 'https',
    host: webHost,
    path: '/link/',
    fragment: Uri(queryParameters: _fields).query,
  );

  /// The invitation as Fjelia opens it.
  Uri appUri() => Uri(scheme: 'fjelia', host: 'link', queryParameters: _fields);

  static const webHost = 'www.fjelia.com';

  /// The invitation in [text] (either form), or null when it is not one of
  /// this version.
  static LinkInvite? parse(String text) {
    final uri = Uri.tryParse(text.trim());
    if (uri == null) return null;
    final Map<String, String> q;
    if (uri.scheme == 'fjelia' && uri.host == 'link') {
      q = uri.queryParameters;
    } else if (uri.scheme == 'https' &&
        uri.host == webHost &&
        uri.path.startsWith('/link')) {
      q = Uri.splitQueryString(uri.fragment);
    } else {
      return null;
    }
    if (q['v'] != '$version') return null;
    if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(q['c'] ?? '')) return null;
    final name = (q['n'] ?? '').trim();
    final token = q['t'] ?? '';
    if (name.isEmpty || name.length > 80) return null;
    if (!RegExp(r'^[A-Za-z0-9_-]{16,64}$').hasMatch(token)) return null;
    return LinkInvite(
      coach: q['c']!,
      name: name,
      token: token,
      assistant: q['r'] == 'a',
    );
  }
}
