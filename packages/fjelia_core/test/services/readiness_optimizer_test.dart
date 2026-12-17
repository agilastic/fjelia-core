import 'package:fjelia_core/models/plan_views.dart';
import 'package:fjelia_core/services/readiness.dart';
import 'package:fjelia_core/services/readiness_optimizer.dart';
import 'package:test/test.dart';

/// A planned session as the optimizer sees it.
class _S implements PlannedSessionView {
  _S(
    this.id,
    this.sessionDate,
    this.sport, {
    this.primaryZone = 2,
    this.plannedDurationMin = 45,
    this.title = 'Session',
  });
  @override
  final String id;
  @override
  final DateTime sessionDate;
  @override
  final String sport;
  @override
  final int primaryZone;
  @override
  final int plannedDurationMin;
  @override
  String get status => 'planned';
  @override
  final String title;
  @override
  dynamic noSuchMethod(Invocation i) => switch (i.memberName) {
    #stepsJson || #sessionDateOriginal || #adaptationTrigger => null,
    #plannedTrimp => 0,
    #sessionLevel => primaryZone,
    #sessionType => 'run',
    #phase => 'base',
    #indoor || #tspAdjusted => false,
    _ => null,
  };
}

/// 16 Dec 2026: a yellow day cut a 6 × 2 min fartlek by one repetition
/// (49 → 45 min). Now a key session moves to a day that suits it, or turns
/// easy; easy sessions stay; strength loses sets.
void main() {
  final today = DateTime(2026, 12, 17); // a Thursday
  DateTime d(int plus) => DateTime(2026, 12, 17 + plus);
  const yellow = ReadinessResult(level: ReadinessLevel.yellow, flagCount: 2);
  const red = ReadinessResult(level: ReadinessLevel.red, flagCount: 4);
  const green = ReadinessResult(level: ReadinessLevel.green, flagCount: 0);

  final fartlek = _S(
    'fartlek',
    today,
    'trail_running',
    primaryZone: 4,
    plannedDurationMin: 49,
    title: 'Trail Fartlek 6×2min',
  );
  final strength = _S('gym', today, 'strength_training', title: 'Full Body');

  test('green changes nothing', () {
    expect(
      optimizeReadinessDay(day: today, readiness: green, today: [fartlek]),
      isEmpty,
    );
  });

  test('yellow: the fartlek swaps with the next easy day, strength loses '
      'sets', () {
    final easySat = _S('easy', d(2), 'running', title: 'Easy Run');
    final steps = optimizeReadinessDay(
      day: today,
      readiness: yellow,
      today: [strength, fartlek],
      ahead: [
        _S('long', d(4), 'running', plannedDurationMin: 120), // Monday
        easySat,
      ],
    );
    final gym = steps.firstWhere((s) => s.session.id == 'gym');
    expect(gym.move, ReadinessMove.change);
    expect(gym.change!.duration, lessThan(45));
    final run = steps.firstWhere((s) => s.session.id == 'fartlek');
    expect(run.move, ReadinessMove.move);
    // Friday, the day after today, is free and suits it.
    expect(run.moveTo, d(1));
    expect(run.swapIn, isNull);
  });

  test('the day before a hard one, a rest day and a race week do not suit', () {
    final steps = optimizeReadinessDay(
      day: today,
      readiness: yellow,
      today: [fartlek],
      ahead: [
        _S('tempo', d(2), 'running', primaryZone: 4), // Saturday: hard
        _S('easySun', d(3), 'running', title: 'Easy Run'),
        _S('easyMon', d(4), 'running', title: 'Easy Run'),
      ],
      restWeekdays: {DateTime.friday},
    );
    final run = steps.single;
    // Friday is a rest day, Saturday hard, Sunday follows it; Monday suits,
    // and its easy run comes to today.
    expect(run.moveTo, d(4));
    expect(run.swapIn?.id, 'easyMon');
  });

  test('no day suits: the key session turns into an easy run, as long', () {
    final steps = optimizeReadinessDay(
      day: today,
      readiness: yellow,
      today: [fartlek],
      ahead: [
        for (var i = 1; i <= 6; i++) _S('k$i', d(i), 'running', primaryZone: 5),
      ],
    );
    final run = steps.single;
    expect(run.move, ReadinessMove.change);
    expect(run.change!.zone, 2);
    expect(run.change!.duration, 49);
    expect(run.change!.title, 'Easy Run (49 min)');
  });

  test('a race in the next two days keeps the key session from that day', () {
    final steps = optimizeReadinessDay(
      day: today,
      readiness: yellow,
      today: [fartlek],
      raceDays: [d(3)],
    );
    // Friday and Saturday lie within two days before Sunday's race, Sunday
    // is the race; Monday is the first that suits.
    expect(steps.single.moveTo, d(4));
  });

  test('an easy session on a yellow day stays as it is', () {
    expect(
      optimizeReadinessDay(
        day: today,
        readiness: yellow,
        today: [_S('easy', today, 'running', title: 'Easy Run')],
      ),
      isEmpty,
    );
  });

  test('red: the key session still moves; easy ones become recovery', () {
    final easy = _S('ride', today, 'cycling', plannedDurationMin: 60);
    final steps = optimizeReadinessDay(
      day: today,
      readiness: red,
      today: [fartlek, easy],
    );
    expect(
      steps.firstWhere((s) => s.session.id == 'fartlek').move,
      ReadinessMove.move,
    );
    final ride = steps.firstWhere((s) => s.session.id == 'ride');
    expect(ride.move, ReadinessMove.change);
    expect(ride.change!.zone, 1);
  });

  test('two key sessions do not land on the same day', () {
    final ride = _S('vo2', today, 'cycling', primaryZone: 5);
    final steps = optimizeReadinessDay(
      day: today,
      readiness: yellow,
      today: [fartlek, ride],
    );
    final days = {for (final s in steps) s.moveTo};
    expect(days, hasLength(2));
    expect(
      days.contains(d(1)) && days.contains(d(2)),
      isFalse,
      reason: 'not on neighbouring days either',
    );
  });

  test('key sessions: hard minutes or long; strength never', () {
    expect(isKeySession(fartlek), isTrue);
    expect(
      isKeySession(_S('l', today, 'running', plannedDurationMin: 110)),
      isTrue,
    );
    expect(isKeySession(_S('e', today, 'running')), isFalse);
    expect(isKeySession(_S('t', today, 'running', primaryZone: 3)), isTrue);
    expect(
      isKeySession(_S('s', today, 'strength_training', primaryZone: 5)),
      isFalse,
    );
  });
}
