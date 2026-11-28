import 'dart:convert';

import 'package:fjelia_core/services/sync/sync_change.dart';
import 'package:fjelia_core/services/sync/sync_tables.dart';
import 'package:fjelia_sync/src/identity/crypto.dart';
import 'package:fjelia_sync/src/identity/link.dart';
import 'package:test/test.dart';

void main() {
  final coach = KeyPair.generate(), athlete = KeyPair.generate();
  final stranger = KeyPair.generate();

  Map<String, Object?> agreed({
    Set<SyncCategory> scopes = defaultLinkScopes,
    DateTime? now,
  }) {
    final r = CoachLink.record(
      coach: coach.id,
      athlete: athlete.id,
      scopes: scopes,
      now: now,
    );
    return {
      'link': r,
      'coach_sig': CoachLink.sign(coach, r),
      'athlete_sig': CoachLink.sign(athlete, r),
    };
  }

  CoachLink? check(Map<String, Object?> signed) => CoachLink.verified(
    jsonDecode(jsonEncode(signed)) as Map<String, dynamic>,
    coachKey: coach.spki,
    athleteKey: athlete.spki,
  );

  SyncChange change(SyncCategory c) => SyncChange(
    seq: 1,
    table: 't',
    key: const ['k'],
    op: SyncOp.upsert,
    category: c,
    athleteId: 'a',
    changedAt: DateTime.utc(2026),
  );

  test('a link counts with both signatures, shares plan and activities', () {
    final link = check(agreed())!;
    expect(link.coach, coach.id);
    expect(link.athlete, athlete.id);
    expect(link.active, isTrue);
    expect(link.scopes, defaultLinkScopes);
    expect(link.other(coach.id), athlete.id);
    expect(mayReceive(change(SyncCategory.plan), link), isTrue);
    expect(mayReceive(change(SyncCategory.activities), link), isTrue);
    expect(mayReceive(change(SyncCategory.health), link), isFalse);
    expect(mayReceive(change(SyncCategory.ecg), link), isFalse);
  });

  test('one signature, a stranger\'s, or a changed record is refused', () {
    final good = agreed();
    expect(check({...good, 'coach_sig': null}), isNull);
    expect(
      check({
        ...good,
        'athlete_sig': CoachLink.sign(
          stranger,
          good['link']! as Map<String, Object?>,
        ),
      }),
      isNull,
    );
    final widened = {
      ...good['link']! as Map,
      'scopes': ['plan', 'activities', 'health'],
    };
    expect(check({...good, 'link': widened}), isNull);
    // The keys must be those of the people the record names.
    expect(
      CoachLink.verified(
        jsonDecode(jsonEncode(good)) as Map<String, dynamic>,
        coachKey: stranger.spki,
        athleteKey: athlete.spki,
      ),
      isNull,
    );
  });

  test('the athlete changes what is shared, newer versions only', () {
    final link = check(agreed())!;
    final more = link.signSharing(athlete, {
      SyncCategory.plan,
      SyncCategory.activities,
      SyncCategory.health,
    });
    final next = link.takingSharing(roundTrip(more), athlete.spki)!;
    expect(next.scopes, contains(SyncCategory.health));
    expect(next.sharingVersion, 1);
    expect(next.id, link.id);
    expect(mayReceive(change(SyncCategory.health), next), isTrue);

    final less = next.signSharing(athlete, {SyncCategory.plan});
    final last = next.takingSharing(roundTrip(less), athlete.spki)!;
    expect(last.scopes, {SyncCategory.plan});
    expect(mayReceive(change(SyncCategory.health), last), isFalse);

    // An old version does not bring health back.
    expect(last.takingSharing(roundTrip(more), athlete.spki), isNull);
    // The coach cannot widen it.
    expect(
      () => link.signSharing(coach, {...shareableScopes}),
      throwsArgumentError,
    );
    final forged = {
      'sharing': more['sharing'],
      'sig': CoachLink.sign(coach, more['sharing']! as Map<String, Object?>),
    };
    expect(link.takingSharing(roundTrip(forged), athlete.spki), isNull);
  });

  test('either side ends it; nothing passes after, and it stays ended', () {
    final link = check(agreed())!;
    for (final by in [coach, athlete]) {
      final ended = link.takingEnd(
        roundTrip(link.signEnd(by)),
        coachKey: coach.spki,
        athleteKey: athlete.spki,
      )!;
      expect(ended.active, isFalse);
      expect(mayReceive(change(SyncCategory.plan), ended), isFalse);
      final share = link.signSharing(athlete, {...shareableScopes});
      expect(ended.takingSharing(roundTrip(share), athlete.spki), isNull);
    }
    expect(() => link.signEnd(stranger), throwsArgumentError);
    final fake = link.signEnd(coach);
    (fake['end']! as Map)['by'] = athlete.id;
    expect(
      link.takingEnd(
        roundTrip(fake),
        coachKey: coach.spki,
        athleteKey: athlete.spki,
      ),
      isNull,
    );
  });

  test('kept as signed records, a link comes back as it was', () {
    final link = check(agreed())!;
    final shared = link.takingSharing(
      roundTrip(link.signSharing(athlete, {SyncCategory.activities})),
      athlete.spki,
    )!;
    final ended = shared.takingEnd(
      roundTrip(shared.signEnd(athlete)),
      coachKey: coach.spki,
      athleteKey: athlete.spki,
    )!;
    final back = CoachLink.restore(
      agreement: roundTrip(ended.agreement),
      sharing: roundTrip(ended.sharing!),
      end: roundTrip(ended.end!),
      coachKey: coach.spki,
      athleteKey: athlete.spki,
    )!;
    expect(back.scopes, {SyncCategory.activities});
    expect(back.sharingVersion, 1);
    expect(back.active, isFalse);
    expect(back.ended, ended.ended);
  });

  test('a new link after an ended one has a new id', () {
    final first = check(agreed(now: DateTime.utc(2026, 1, 1)))!;
    final second = check(agreed(now: DateTime.utc(2026, 6, 1)))!;
    expect(first.id, isNot(second.id));
    final end = first.signEnd(coach);
    expect(
      second.takingEnd(
        roundTrip(end),
        coachKey: coach.spki,
        athleteKey: athlete.spki,
      ),
      isNull,
    );
  });

  test('the coach\'s own category is never shared', () {
    final r = CoachLink.record(
      coach: coach.id,
      athlete: athlete.id,
      scopes: {...SyncCategory.values},
    );
    expect(r['scopes'], isNot(contains('coach')));
  });

  test('an invitation travels as a link and gives both the same code', () {
    final invite = LinkInvite.create(coach: coach.id, name: 'Coach Sam');
    final web = invite.toUri();
    expect(web.toString(), startsWith('https://www.fjelia.com/link/#'));
    // The coach and the token stay in the browser: nothing after '#'
    // reaches the web server.
    expect(web.query, isEmpty);
    final read = LinkInvite.parse(web.toString())!;
    expect(LinkInvite.parse(invite.appUri().toString())!.token, invite.token);
    expect(read.coach, coach.id);
    expect(read.name, 'Coach Sam');
    expect(read.code(athlete.id), invite.code(athlete.id));
    expect(read.code(athlete.id), matches(RegExp(r'^\d{6}$')));
    expect(read.code(stranger.id), isNot(read.code(athlete.id)));
    expect(LinkInvite.parse('fjelia://pair?v=1'), isNull);
    expect(
      LinkInvite.parse('fjelia://link?v=2&c=${coach.id}&n=x&t=${invite.token}'),
      isNull,
    );
    expect(
      LinkInvite.parse('fjelia://link?v=1&c=nothex&n=x&t=${invite.token}'),
      isNull,
    );
  });
}

Map<String, dynamic> roundTrip(Map<String, Object?> m) =>
    jsonDecode(jsonEncode(m)) as Map<String, dynamic>;
