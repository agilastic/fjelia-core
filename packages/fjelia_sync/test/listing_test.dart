import 'package:fjelia_sync/fjelia_sync.dart';
import 'package:fjelia_sync/src/identity/crypto.dart';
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
}
