import 'dart:typed_data';

import 'package:fjelia_sync/fjelia_sync.dart';
import 'package:fjelia_sync/src/identity/crypto.dart';
import 'package:fjelia_sync/src/identity/link.dart';
import 'package:test/test.dart';

void main() {
  final kim = KeyPair.generate(), eve = KeyPair.generate();
  CoachListing listing() => CoachListing(
    person: kim.id,
    name: 'Kim',
    token: 'dG9rZW4',
    sports: const ['running', 'triathlon'],
    languages: const ['de', 'en'],
    region: 'Hannover',
    about: 'Marathon and 70.3.',
    price: '€80–120 a month',
    qualifications: 'DOSB Trainer B – Triathlon\nB.Sc. Sports Science',
  );

  test('only the coach can list themselves, and nobody can change it', () {
    final signed = listing().signed(kim);
    final back = CoachListing.verified(signed, kim.spki)!;
    expect((back.name, back.region, back.taking), ('Kim', 'Hannover', true));
    expect(back.sports, ['running', 'triathlon']);
    expect(back.qualifications, contains('DOSB Trainer B'));
    expect(back.invite.coach, kim.id);
    expect(CoachListing.verified(signed, eve.spki), isNull);
    final changed = {
      ...signed,
      'listing': {...(signed['listing'] as Map), 'price': 'free'},
    };
    expect(CoachListing.verified(changed, kim.spki), isNull);
    expect(() => listing().signed(eve), throwsArgumentError);
  });

  test('searched on the device, by words, sport and language', () {
    final l = listing();
    expect(l.matches(query: 'hannover'), isTrue);
    expect(l.matches(query: '70.3', sport: 'triathlon'), isTrue);
    expect(l.matches(sport: 'swimming'), isFalse);
    expect(l.matches(language: 'fr'), isFalse);
    expect(l.matches(query: 'yoga'), isFalse);
    expect(l.matches(query: 'dosb'), isTrue, reason: 'qualifications too');
  });
  test('the fuller entry survives signing and reading', () {
    final full = CoachListing(
      person: kim.id,
      name: 'Kim',
      token: 'dG9rZW4',
      business: 'Nordlicht Endurance',
      levels: const ['starting', 'competing'],
      focus: const ['marathon', '70.3'],
      services: const ['plans', 'coaching'],
      experienceYears: 12,
      places: 3,
      freeIntro: true,
      priceFrom: 80,
      priceTo: 120,
      gender: 'female',
      photoSha256: CoachListing.photoHash(Uint8List.fromList([1, 2, 3])),
    );
    final back = CoachListing.verified(full.signed(kim), kim.spki)!;
    expect(
      (back.business, back.experienceYears, back.places),
      ('Nordlicht Endurance', 12, 3),
    );
    expect(
      (back.freeIntro, back.priceFrom, back.priceTo, back.currency),
      (true, 80, 120, 'EUR'),
    );
    expect(back.levels, ['starting', 'competing']);
    expect(back.focus, ['marathon', '70.3']);
    expect(back.gender, 'female');
    expect(back.photoSha256, hasLength(64));
  });

  test('a fair order: taking first, then the day\'s shuffle', () {
    final all = [
      for (var i = 0; i < 20; i++) coach('p$i', '-- Coach $i', taking: i != 3),
    ];
    final monday = fairOrder(all, DateTime(2026, 11, 30));
    expect(monday.last.person, 'p3', reason: 'not taking: last');
    expect(
      [
        for (final l in fairOrder(all.reversed, DateTime(2026, 11, 30)))
          l.person,
      ],
      [for (final l in monday) l.person],
      reason: 'the same on every device that day',
    );
    expect(
      [for (final l in fairOrder(all, DateTime(2026, 12, 1))) l.person],
      isNot([for (final l in monday) l.person]),
      reason: 'new the next day',
    );
    expect(coach('x', '-- Tim --').sortName, 'tim --');
  });

  test('Coach Match: must fit, then the best fit first, with reasons', () {
    final day = DateTime(2026, 11, 30);
    final all = [
      coach(
        'a',
        'Ana',
        sports: ['triathlon'],
        focus: ['70.3'],
        levels: ['starting'],
        priceFrom: 90,
      ),
      coach('b', 'Ben', sports: ['triathlon'], languages: ['en']),
      coach('c', 'Cleo', sports: ['running']),
      coach(
        'd',
        'Dan',
        sports: ['triathlon'],
        online: false,
        region: 'Hamburg',
      ),
      coach('e', 'Eva', sports: ['triathlon'], taking: false),
      coach(
        'f',
        'Fay',
        sports: ['triathlon'],
        online: false,
        region: 'Hannover',
      ),
    ];
    final got = matchCoaches(
      all,
      const CoachMatchQuery(
        sport: 'triathlon',
        focus: '70.3',
        level: 'starting',
        language: 'de',
        place: 'Hannover',
        budget: 100,
      ),
      day,
    );
    expect([for (final m in got) m.listing.name], ['Ana', 'Fay', 'Ben']);
    expect(
      got.first.reasons,
      containsAll([
        MatchReason.sport,
        MatchReason.focus,
        MatchReason.level,
        MatchReason.language,
        MatchReason.budget,
      ]),
    );
    expect(got[1].reasons, contains(MatchReason.near));
    // A preferred gender keeps only coaches who said theirs.
    expect(
      matchCoaches(all, const CoachMatchQuery(gender: 'female'), day),
      isEmpty,
    );
  });
  test('payments, the badge and the rating; the badge is not the coach\'s', () {
    final signed = CoachListing(
      person: kim.id,
      name: 'Kim',
      token: 't',
      payments: const ['paypal', 'transfer'],
    ).signed(kim);
    final listed = {
      ...signed,
      'verified': true,
      'rating': {'avg': 4.5, 'count': 2},
    };
    final l = CoachListing.read(listed)!;
    expect(l.payments, ['paypal', 'transfer']);
    expect((l.fjeliaVerified, l.rating, l.reviews), (true, 4.5, 2));
    // Signed without them, so still the coach's own.
    expect(CoachListing.verified(listed, kim.spki), isNotNull);
    expect(CoachListing.read(signed)!.fjeliaVerified, isFalse);
  });

  test('a review carries the agreement both signed', () {
    final ana = KeyPair.generate();
    final record = CoachLink.record(
      coach: kim.id,
      athlete: ana.id,
      now: DateTime.utc(2026, 9, 1),
    );
    final agreement = {
      'link': record,
      'athlete_sig': CoachLink.sign(ana, record),
      'coach_sig': CoachLink.sign(kim, record),
    };
    final r = signReview(
      ana,
      agreement: agreement,
      coach: kim.id,
      stars: 7,
      text: 'Clear plans, quick answers.',
    );
    final body = r['review'] as Map;
    expect(
      (body['stars'], body['athlete'], body['coach']),
      (5, ana.id, kim.id),
    );
    expect(body['link'], agreement);
    expect(r['sig'], isA<String>());
  });
}

CoachListing coach(
  String person,
  String name, {
  List<String> sports = const ['running'],
  List<String> languages = const ['de'],
  String region = '',
  bool online = true,
  bool taking = true,
  List<String> levels = const [],
  List<String> focus = const [],
  int? priceFrom,
  String gender = '',
}) => CoachListing(
  person: person,
  name: name,
  token: 't',
  sports: sports,
  languages: languages,
  region: region,
  online: online,
  taking: taking,
  levels: levels,
  focus: focus,
  priceFrom: priceFrom,
  gender: gender,
);
