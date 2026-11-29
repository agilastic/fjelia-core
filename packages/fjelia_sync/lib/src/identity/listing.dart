/// A coach's entry in Fjelia's coach directory: public by the coach's own
/// choice, signed with their person key so nobody else can list or change
/// it, and answered through the coach's standing invitation. Matching and
/// the order of the directory are worked out on the athlete's device.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;

import 'crypto.dart';
import 'device_list.dart' show isoSeconds;
import 'link.dart' show LinkInvite;

const maxListingAbout = 600;

/// Licences, certifications and qualifications, as the coach states them.
const maxListingQualifications = 2000;

/// A listing's photo: small, loaded on its own when the coach is shown.
const maxListingPhotoBytes = 64 * 1024;

/// Where athletes are, in four steps, from "just getting started" to
/// "here to compete".
const listingLevels = ['starting', 'experienced', 'committed', 'competing'];

/// What a coach focuses on, by sport.
const listingFocus = {
  'running': ['5k', '10k', 'half', 'marathon', 'trail', 'ultra'],
  'triathlon': ['sprint', 'olympic', '70.3', 'full'],
  'cycling': ['road', 'gravel', 'mtb', 'cx'],
};

/// How a coach takes payment, all directly between athlete and coach:
/// Fjelia handles no money. PayPal (goods and services) and card come with
/// buyer protection.
const listingPayments = ['paypal', 'card', 'transfer', 'invoice', 'other'];

/// Methods with buyer protection, recommended to athletes.
const protectedPayments = {'paypal', 'card'};

const listingServices = [
  'plans',
  'coaching',
  'analysis',
  'strength',
  'nutrition',
  'in_person',
];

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
    this.business = '',
    this.levels = const [],
    this.focus = const [],
    this.services = const [],
    this.experienceYears,
    this.places,
    this.freeIntro = false,
    this.priceFrom,
    this.priceTo,
    this.currency = 'EUR',
    this.gender = '',
    this.photoSha256,
    this.payments = const [],
    this.fjeliaVerified = false,
    this.rating,
    this.reviews = 0,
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
  final String about;

  /// The price in their words; [priceFrom] and [priceTo] per month in
  /// [currency], for the budget.
  final String price;
  final int? priceFrom, priceTo;
  final String currency;

  /// Whether they take new athletes now, and how many places are free
  /// (null: not said).
  final bool taking;
  final int? places;

  /// Licences, certifications and qualifications in the coach's words
  /// ("DOSB Trainer B – Triathlon", "B.Sc. Sports Science", …); Fjelia
  /// does not check them.
  final String qualifications;

  /// Their business or team.
  final String business;

  /// [listingLevels] they take, [listingFocus] values they focus on, and
  /// [listingServices] they offer.
  final List<String> levels, focus, services;
  final int? experienceYears;

  /// Whether the first conversation costs nothing.
  final bool freeIntro;

  /// `female`, `male`, `diverse`, or empty: theirs to say or not.
  final String gender;

  /// The photo's SHA-256 (hex): signed here, served on its own.
  final String? photoSha256;

  /// [listingPayments] the coach takes.
  final List<String> payments;

  /// Set by Fjelia's directory after checking identity and certificates;
  /// not part of what the coach signs, so no coach can give it to
  /// themselves.
  final bool fjeliaVerified;

  /// Average stars from athletes coached at least 8 weeks, and how many
  /// reviews; from the directory.
  final double? rating;
  final int reviews;
  final DateTime? at;

  LinkInvite get invite => LinkInvite(coach: person, name: name, token: token);

  /// [photo]'s SHA-256 as a listing names it.
  static String photoHash(Uint8List photo) =>
      hash.sha256.convert(photo).toString();

  /// Signed with [key], which must be [person]'s.
  Map<String, Object> signed(KeyPair key, {DateTime? now}) {
    if (key.id != person) throw ArgumentError('not this person\'s key');
    String? text(String s) => s.trim().isEmpty ? null : s.trim();
    List<String>? list(List<String> l) => l.isEmpty ? null : l;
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
      'qualifications': ?text(qualifications),
      'business': ?text(business),
      'levels': ?list(levels),
      'focus': ?list(focus),
      'services': ?list(services),
      'experience_years': ?experienceYears,
      'places': ?places,
      'free_intro': ?(freeIntro ? true : null),
      'price_from': ?priceFrom,
      'price_to': ?priceTo,
      'currency': ?(priceFrom == null && priceTo == null ? null : currency),
      'gender': ?text(gender),
      'photo_sha256': ?photoSha256,
      'payments': ?list(payments),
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
      List<String> names(Object? v, [int most = 12]) => [
        for (final x in (v as List? ?? const []))
          if (x is String && x.length <= 40) x,
      ].take(most).toList();
      String text(String k, int most) {
        final s = (r[k] as String? ?? '').trim();
        if (s.length > most) throw const FormatException('too long');
        return s;
      }

      int? number(String k, int most) => switch (r[k]) {
        final int n when n >= 0 && n <= most => n,
        _ => null,
      };
      final name = text('name', 80);
      if (name.isEmpty) return null;
      final photo = r['photo_sha256'];
      final rating = signed['rating'];
      return CoachListing(
        person: r['person'] as String,
        name: name,
        token: r['token'] as String,
        sports: names(r['sports']),
        languages: names(r['languages']),
        region: text('region', 120),
        online: r['online'] != false,
        about: text('about', maxListingAbout),
        price: text('price', 120),
        taking: r['taking'] != false,
        qualifications: text('qualifications', maxListingQualifications),
        business: text('business', 80),
        levels: names(r['levels']),
        focus: names(r['focus'], 40),
        services: names(r['services']),
        experienceYears: number('experience_years', 80),
        places: number('places', 1000),
        freeIntro: r['free_intro'] == true,
        priceFrom: number('price_from', 100000),
        priceTo: number('price_to', 100000),
        currency: text('currency', 3).isEmpty ? 'EUR' : text('currency', 3),
        gender: text('gender', 10),
        photoSha256:
            photo is String && RegExp(r'^[0-9a-f]{64}$').hasMatch(photo)
            ? photo
            : null,
        payments: names(r['payments']),
        fjeliaVerified: signed['verified'] == true,
        rating: rating is Map && rating['avg'] is num
            ? (rating['avg'] as num).toDouble()
            : null,
        reviews: rating is Map && rating['count'] is int
            ? rating['count'] as int
            : 0,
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

  /// Whether [query] (any part of the name, business, region, about,
  /// qualifications or a sport) and the filters fit; searched on the
  /// device, the directory never learns what an athlete looks for.
  bool matches({String query = '', String? sport, String? language}) {
    if (sport != null && !sports.contains(sport)) return false;
    if (language != null && !languages.contains(language)) return false;
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return true;
    return [
      name,
      business,
      region,
      about,
      qualifications,
      ...sports,
    ].any((t) => t.toLowerCase().contains(q));
  }

  /// [name] for sorting: letters and digits first, so leading punctuation
  /// ("-- Tim --", "* Jon") gains nothing.
  String get sortName => name.toLowerCase().replaceAll(
    RegExp(r'^[^\p{L}\p{N}]+', unicode: true),
    '',
  );
}

/// What an athlete looks for, answered on their device and never sent.
class CoachMatchQuery {
  const CoachMatchQuery({
    this.sport,
    this.focus,
    this.level,
    this.language,
    this.place = '',
    this.gender = '',
    this.budget,
    this.services = const {},
  });

  final String? sport, focus, level, language;

  /// Where they live, as they put it; matched against a coach's region.
  final String place;

  /// `female`, `male` or empty for no preference.
  final String gender;

  /// Most they would pay a month, in the coach's currency.
  final int? budget;
  final Set<String> services;
}

/// Why a coach fits, for the athlete to see.
enum MatchReason {
  sport,
  focus,
  level,
  language,
  near,
  online,
  budget,
  gender,
  services,
  freeIntro,
  places,
}

class CoachMatch {
  const CoachMatch(this.listing, this.score, this.reasons);
  final CoachListing listing;
  final int score;
  final List<MatchReason> reasons;
}

/// The directory's own order, the same on every device on a day and new
/// the next: who takes athletes first, then shuffled by [day]. Nobody can
/// buy or name their way up.
List<CoachListing> fairOrder(Iterable<CoachListing> listings, DateTime day) {
  final seed = '${day.year}-${day.month}-${day.day}';
  int draw(CoachListing l) => int.parse(
    hash.sha256
        .convert(utf8.encode('$seed:${l.person}'))
        .toString()
        .substring(0, 8),
    radix: 16,
  );
  return listings.toList()..sort((a, b) {
    if (a.taking != b.taking) return a.taking ? -1 : 1;
    return draw(a).compareTo(draw(b));
  });
}

/// Coaches for [q], best fit first: a coach must coach the sport (when
/// one is asked) and be reachable (from afar, or in the place given); the
/// rest adds up, ties in [fairOrder]. Only coaches taking athletes.
List<CoachMatch> matchCoaches(
  Iterable<CoachListing> listings,
  CoachMatchQuery q,
  DateTime day,
) {
  final place = q.place.trim().toLowerCase();
  final matches = <CoachMatch>[];
  for (final l in fairOrder(listings, day)) {
    if (!l.taking) continue;
    if (q.sport != null && !l.sports.contains(q.sport)) continue;
    final near =
        place.isNotEmpty &&
        l.region.isNotEmpty &&
        (l.region.toLowerCase().contains(place) ||
            place.contains(l.region.toLowerCase()));
    if (!l.online && !near) continue;
    if (q.gender.isNotEmpty && l.gender != q.gender) continue;
    final reasons = <MatchReason>[];
    var score = 0;
    void add(bool fits, MatchReason r, int points) {
      if (!fits) return;
      reasons.add(r);
      score += points;
    }

    add(q.sport != null, MatchReason.sport, 10);
    add(q.focus != null && l.focus.contains(q.focus), MatchReason.focus, 6);
    add(q.level != null && l.levels.contains(q.level), MatchReason.level, 5);
    add(
      q.language != null && l.languages.contains(q.language),
      MatchReason.language,
      8,
    );
    add(near, MatchReason.near, 4);
    add(!near && l.online, MatchReason.online, 1);
    add(
      q.budget != null && l.priceFrom != null && l.priceFrom! <= q.budget!,
      MatchReason.budget,
      3,
    );
    add(q.gender.isNotEmpty, MatchReason.gender, 2);
    add(
      q.services.isNotEmpty && q.services.every(l.services.contains),
      MatchReason.services,
      3,
    );
    add(l.freeIntro, MatchReason.freeIntro, 1);
    add(l.places != null && l.places! > 0, MatchReason.places, 1);
    matches.add(CoachMatch(l, score, reasons));
  }
  // Stable: equal scores keep the day's fair order.
  final order = {for (final (i, m) in matches.indexed) m: i};
  return matches..sort((a, b) {
    final c = b.score.compareTo(a.score);
    return c != 0 ? c : order[a]!.compareTo(order[b]!);
  });
}

/// How long an athlete must have been coached before reviewing the coach.
const reviewAfter = Duration(days: 56);

const maxReviewText = 500;

/// An athlete's review of their coach: signed by the athlete, with the
/// agreement both signed, so the directory can check it comes from
/// someone really coached for at least eight weeks.
Map<String, Object> signReview(
  KeyPair athlete, {
  required Map<String, Object?> agreement,
  required String coach,
  required int stars,
  String text = '',
  DateTime? now,
}) {
  final record = <String, Object>{
    'v': 1,
    'coach': coach,
    'athlete': athlete.id,
    'stars': stars.clamp(1, 5),
    'text': ?(text.trim().isEmpty
        ? null
        : text.trim().substring(0, text.trim().length.clamp(0, maxReviewText))),
    'link': agreement,
    'at': isoSeconds(now ?? DateTime.now()),
  };
  return {
    'review': record,
    'sig': base64.encode(athlete.sign(utf8.encode(canonicalJson(record)))),
  };
}

/// A review as the directory shows it: no athlete id, only since when
/// they were coached.
class ListingReview {
  const ListingReview({
    required this.stars,
    required this.text,
    required this.at,
    required this.since,
  });
  final int stars;
  final String text;
  final DateTime at, since;

  static ListingReview? read(Map j) {
    final stars = j['stars'], at = DateTime.tryParse('${j['at']}');
    final since = DateTime.tryParse('${j['since']}');
    if (stars is! int || at == null || since == null) return null;
    return ListingReview(
      stars: stars,
      text: '${j['text'] ?? ''}',
      at: at,
      since: since,
    );
  }
}
