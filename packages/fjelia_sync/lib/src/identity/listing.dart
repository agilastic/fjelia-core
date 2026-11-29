/// A coach's entry in Fjelia's coach directory: public by the coach's own
/// choice, signed with their person key so nobody else can list or change
/// it, and answered through the coach's standing invitation.
library;

import 'dart:convert';

import 'crypto.dart';
import 'device_list.dart' show isoSeconds;
import 'link.dart' show LinkInvite;

const maxListingAbout = 600;

/// Licences, certifications and qualifications, as the coach states them.
const maxListingQualifications = 2000;

class CoachListing {
  const CoachListing({
    required this.person,
    required this.name,
    required this.token,
    this.sports = const [],
    this.languages = const [],
    this.region = '',
    this.online = true,
    this.about = '',
    this.price = '',
    this.taking = true,
    this.qualifications = '',
    this.at,
  });

  final String person, name;

  /// The coach's standing invitation: what an athlete answers to ask.
  final String token;

  /// Sports as Fjelia names them (`running`, `cycling`, `triathlon`, …) and
  /// languages as codes (`de`, `en`, …).
  final List<String> sports, languages;

  /// Where they coach in person, if anywhere; [online] when from afar too.
  final String region;
  final bool online;
  final String about, price;

  /// Whether they take new athletes now.
  final bool taking;

  /// Licences, certifications and qualifications in the coach's words
  /// ("DOSB Trainer B – Triathlon", "B.Sc. Sports Science", …); Fjelia
  /// does not check them.
  final String qualifications;
  final DateTime? at;

  LinkInvite get invite => LinkInvite(coach: person, name: name, token: token);

  /// Signed with [key], which must be [person]'s.
  Map<String, Object> signed(KeyPair key, {DateTime? now}) {
    if (key.id != person) throw ArgumentError('not this person\'s key');
    final record = <String, Object>{
      'v': 1,
      'person': person,
      'name': name.trim(),
      'token': token,
      'sports': sports,
      'languages': languages,
      'region': region.trim(),
      'online': online,
      'about': about.trim(),
      'price': price.trim(),
      'taking': taking,
      'qualifications': ?(qualifications.trim().isEmpty
          ? null
          : qualifications.trim()),
      'at': isoSeconds(now ?? DateTime.now()),
    };
    return {
      'listing': record,
      'sig': base64.encode(key.sign(utf8.encode(canonicalJson(record)))),
    };
  }

  /// The listing in [signed] as a directory hands it out, unchecked: for
  /// showing; [verified] checks it before anyone answers it.
  static CoachListing? read(Map signed) {
    try {
      final r = (signed['listing'] as Map).cast<String, dynamic>();
      if (r['v'] != 1) return null;
      List<String> names(Object? v) => [
        for (final x in (v as List? ?? const []))
          if (x is String && x.length <= 40) x,
      ].take(12).toList();
      final name = (r['name'] as String).trim();
      final about = (r['about'] as String? ?? '').trim();
      final qualifications = (r['qualifications'] as String? ?? '').trim();
      if (name.isEmpty ||
          name.length > 80 ||
          about.length > maxListingAbout ||
          qualifications.length > maxListingQualifications) {
        return null;
      }
      return CoachListing(
        person: r['person'] as String,
        name: name,
        token: r['token'] as String,
        sports: names(r['sports']),
        languages: names(r['languages']),
        region: (r['region'] as String? ?? '').trim(),
        online: r['online'] != false,
        about: about,
        price: (r['price'] as String? ?? '').trim(),
        taking: r['taking'] != false,
        qualifications: qualifications,
        at: DateTime.tryParse('${r['at']}'),
      );
    } on Object {
      return null;
    }
  }

  /// The listing in [signed] if [personKey] (SPKI DER) signed it for its
  /// person; else null.
  static CoachListing? verified(Map signed, List<int> personKey) {
    try {
      final r = (signed['listing'] as Map).cast<String, dynamic>();
      if (r['person'] != idOf(personKey)) return null;
      if (!verify(
        personKey,
        utf8.encode(canonicalJson(r)),
        base64.decode(signed['sig'] as String),
      )) {
        return null;
      }
      return read(signed);
    } on Object {
      return null;
    }
  }

  /// Whether [query] (any part of the name, region, about or a sport) and
  /// the filters fit; searched on the device, the directory never learns
  /// what an athlete looks for.
  bool matches({String query = '', String? sport, String? language}) {
    if (sport != null && !sports.contains(sport)) return false;
    if (language != null && !languages.contains(language)) return false;
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return true;
    return [
      name,
      region,
      about,
      qualifications,
      ...sports,
    ].any((t) => t.toLowerCase().contains(q));
  }
}
