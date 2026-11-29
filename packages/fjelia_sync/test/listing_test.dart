import 'dart:typed_data';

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
    business: 'Nordlicht Endurance',
    about: 'Marathon and 70.3.',
    price: '€80–120 a month',
    qualifications: 'DOSB Trainer B – Triathlon\nB.Sc. Sports Science',
    payments: const ['paypal', 'transfer'],
    photoSha256: CoachListing.photoHash(Uint8List.fromList([1, 2, 3])),
  );

  test('only the coach can make their profile, and nobody can change it', () {
    final signed = listing().signed(kim);
    final back = CoachListing.verified(signed, kim.spki)!;
    expect((back.name, back.business), ('Kim', 'Nordlicht Endurance'));
    expect(back.sports, ['running', 'triathlon']);
    expect(back.qualifications, contains('DOSB Trainer B'));
    expect(back.payments, ['paypal', 'transfer']);
    expect(back.photoSha256, listing().photoSha256);
    expect(back.invite.coach, kim.id);
    expect(CoachListing.verified(signed, eve.spki), isNull);
    final changed = {
      ...signed,
      'listing': {...(signed['listing'] as Map), 'price': 'free'},
    };
    expect(CoachListing.verified(changed, kim.spki), isNull);
    expect(() => listing().signed(eve), throwsArgumentError);
  });

  test('the badge comes from Fjelia, not from the coach', () {
    final signed = listing().signed(kim);
    expect(CoachListing.verified(signed, kim.spki)!.fjeliaVerified, isFalse);
    expect(
      CoachListing.verified({
        ...signed,
        'verified': true,
      }, kim.spki)!.fjeliaVerified,
      isTrue,
    );
  });

  test('a coach code: the same for a person, forgiving how it is typed', () {
    final code = coachCode(kim.id);
    expect(
      code,
      matches(RegExp(r'^[0-9A-HJKMNP-TV-Z]{4}-[0-9A-HJKMNP-TV-Z]{4}$')),
    );
    expect(coachCode(kim.id), code);
    expect(coachCode(eve.id), isNot(code));
    expect(listing().code, code);
    // The same as coach_code in the relay's test.
    expect(coachCode('4943b6e218f301771f4b88d0d6bc1817'), '7JFJ-CRMM');
    final typed = code.toLowerCase().replaceAll('-', ' ');
    expect(normalCoachCode(typed), code);
    expect(normalCoachCode('ABCD-EFGO'), 'ABCD-EFG0');
    expect(normalCoachCode('abcd-efgl'), 'ABCD-EFG1');
    expect(normalCoachCode('ABC'), isNull);
    expect(normalCoachCode('ABCD-EFGU'), isNull, reason: 'no U in the code');
  });
}
