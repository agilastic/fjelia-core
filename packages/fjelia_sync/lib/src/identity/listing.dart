/// A coach's profile as an athlete finds it by the coach's code
/// ([coachCode]): there by the coach's own choice, signed with their person
/// key so nobody else can make or change it, and answered through the
/// coach's standing invitation. There is no list to browse: athletes bring
/// their own coach.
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

/// How a coach takes payment, all directly between athlete and coach:
/// Fjelia handles no money. PayPal (goods and services) and card come with
/// buyer protection.
const listingPayments = ['paypal', 'card', 'transfer', 'invoice', 'other'];

/// Methods with buyer protection, recommended to athletes.
const protectedPayments = {'paypal', 'card'};

/// The code a coach gives athletes to find them, such as `K7QM-4XPA`: from
/// their person id, so an app can check that the profile it got is the
/// coach's ([CoachListing.code]). 40 bits in Crockford's base32.
String coachCode(String person) {
  final bits = hash.sha256.convert(utf8.encode('fjelia-coach:$person')).bytes;
  var n = 0;
  for (final b in bits.take(5)) {
    n = n * 256 + b;
  }
  final out = StringBuffer();
  for (var i = 7; i >= 0; i--) {
    out.write(_crockford[(n >> (5 * i)) & 31]);
  }
  final c = out.toString();
  return '${c.substring(0, 4)}-${c.substring(4)}';
}

const _crockford = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

/// [typed] as a code, forgiving how it was typed (lower case, spaces, no
/// dash, O for 0, I or L for 1); null when it cannot be one.
String? normalCoachCode(String typed) {
  final c = typed
      .toUpperCase()
      .replaceAll(RegExp(r'[\s-]'), '')
      .replaceAll('O', '0')
      .replaceAll(RegExp('[IL]'), '1');
  if (c.length != 8 || c.split('').any((x) => !_crockford.contains(x))) {
    return null;
  }
  return '${c.substring(0, 4)}-${c.substring(4)}';
}

class CoachListing {
  const CoachListing({
    required this.person,
    required this.name,
    required this.token,
    this.sports = const [],
    this.languages = const [],
    this.about = '',
    this.price = '',
    this.qualifications = '',
    this.business = '',
    this.photoSha256,
    this.payments = const [],
    this.fjeliaVerified = false,
    this.at,
  });

  final String person, name;

  /// The coach's standing invitation: what an athlete answers to ask.
  final String token;

  /// Sports as Fjelia names them (`running`, `cycling`, `triathlon`, …) and
  /// languages as codes (`de`, `en`, …).
  final List<String> sports, languages;
  final String about;

  /// The price in their words.
  final String price;

  /// Licences, certifications and qualifications in the coach's words
  /// ("DOSB Trainer B – Triathlon", "B.Sc. Sports Science", …); Fjelia
  /// does not check them.
  final String qualifications;

  /// Their business or team.
  final String business;

  /// The photo's SHA-256 (hex): signed here, served on its own.
  final String? photoSha256;

  /// [listingPayments] the coach takes.
  final List<String> payments;

  /// Set by Fjelia after checking identity and certificates; not part of
  /// what the coach signs, so no coach can give it to themselves.
  final bool fjeliaVerified;
  final DateTime? at;

  /// What athletes type to find this coach.
  String get code => coachCode(person);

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
      'about': about.trim(),
      'price': price.trim(),
      'qualifications': ?text(qualifications),
      'business': ?text(business),
      'photo_sha256': ?photoSha256,
      'payments': ?list(payments),
      'at': isoSeconds(now ?? DateTime.now()),
    };
    return {
      'listing': record,
      'sig': base64.encode(key.sign(utf8.encode(canonicalJson(record)))),
    };
  }

  /// The profile in [signed] as the relay hands it out, unchecked: for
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

      final name = text('name', 80);
      if (name.isEmpty) return null;
      final photo = r['photo_sha256'];
      return CoachListing(
        person: r['person'] as String,
        name: name,
        token: r['token'] as String,
        sports: names(r['sports']),
        languages: names(r['languages']),
        about: text('about', maxListingAbout),
        price: text('price', 120),
        qualifications: text('qualifications', maxListingQualifications),
        business: text('business', 80),
        photoSha256:
            photo is String && RegExp(r'^[0-9a-f]{64}$').hasMatch(photo)
            ? photo
            : null,
        payments: names(r['payments']),
        fjeliaVerified: signed['verified'] == true,
        at: DateTime.tryParse('${r['at']}'),
      );
    } on Object {
      return null;
    }
  }

  /// The profile in [signed] if [personKey] (SPKI DER) signed it for its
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
}
