import 'package:fjelia_core/models/health_views.dart';
import 'package:fjelia_core/services/briefing_check.dart';
import 'package:test/test.dart';

class _Hrv implements HrvDayView {
  _Hrv(
    this.date, {
    this.hrvLastNight,
    this.restingHeartRate,
    this.respirationRate,
    this.skinTempDelta,
    this.spo2,
    this.stressLevel,
  });
  @override
  final DateTime date;
  @override
  final double? hrvLastNight;
  @override
  final int? restingHeartRate;
  @override
  final double? respirationRate;
  @override
  final double? skinTempDelta;
  @override
  final double? spo2;
  @override
  final double? stressLevel;
  @override
  double? get bodyBattery => null;
  @override
  double? get computedEnergie => null;
  @override
  double? get hrvWeeklyAvg => null;
}

class _Sleep implements SleepNightView {
  _Sleep(this.date, this.hours, {this.needHours});
  @override
  final DateTime date;
  final double hours;
  final double? needHours;
  @override
  int get totalSleepSeconds => (hours * 3600).round();
  @override
  int? get sleepNeedSeconds =>
      needHours == null ? null : (needHours! * 3600).round();
  @override
  int get deepSleepSeconds => 0;
  @override
  int get remSleepSeconds => 0;
  @override
  double? get sleepScore => null;
  @override
  double? get avgOvernightHrv => null;
  @override
  DateTime? get sleepStart => null;
  @override
  DateTime? get sleepEnd => null;
}

final _now = DateTime(2026, 12, 23, 8);
DateTime _ago(int days) => DateTime(2026, 12, 23 - days);

/// 60 normal days: HRV 32–40, resting rate 44–47, breathing 14–15, skin
/// temperature ±0.1, SpO2 96–98; [today] replaces day 0, [week] days 1–6.
List<HrvDayView> _hrv({
  _Hrv Function(DateTime)? today,
  _Hrv Function(int, DateTime)? week,
}) => [
  for (var i = 0; i <= 60; i++)
    if (i == 0)
      (today ??
          (d) => _Hrv(
            d,
            hrvLastNight: 39,
            restingHeartRate: 47,
            respirationRate: 13.8,
            skinTempDelta: 0,
            spo2: 97,
            stressLevel: 28,
          ))(_ago(0))
    else if (i >= 1 && i <= 6 && week != null)
      week(i, _ago(i))
    else
      _Hrv(
        _ago(i),
        hrvLastNight: 33.0 + (i * 7 % 13),
        restingHeartRate: 44 + (i % 8),
        respirationRate: 13.2 + (i % 4) * .4,
        skinTempDelta: (i % 3 - 1) * .2,
        spo2: 96.0 + (i % 3),
        stressLevel: 25.0 + (i % 5) * 2,
      ),
];

List<SleepNightView> _sleep({double today = 7.3, double? need}) => [
  for (var i = 0; i <= 60; i++)
    _Sleep(
      _ago(i),
      i == 0 ? today : 6.5 + (i % 5) * .4,
      needHours: i == 0 ? need : null,
    ),
];

void main() {
  test('a day like the 23 Dec one (HRV a little low, resting rate a little up) is normal: no briefing', () {
    final c = BriefingCheck.run(
      now: _now,
      hrv: _hrv(
        today: (d) => _Hrv(
          d,
          hrvLastNight: 36,
          restingHeartRate: 48,
          respirationRate: 14.1,
          skinTempDelta: .1,
          spo2: 97,
        ),
      ),
      sleep: _sleep(today: 6.9, need: 7.8),
    );
    expect(c.combination, isEmpty, reason: '${c.toJson()}');
    expect(c.bodyVerdict, 'normal');
    expect(c.decide(BriefingCheckPeriod.morning).show, isFalse);
    expect(c.facts(BriefingCheckPeriod.morning), isNull);
  });

  test('a clearly low HRV raises a morning briefing with its normal range', () {
    final c = BriefingCheck.run(
      now: _now,
      hrv: _hrv(
        today: (d) => _Hrv(d, hrvLastNight: 26, restingHeartRate: 47, spo2: 97),
      ),
      sleep: _sleep(),
    );
    expect(c.marker('hrv')!.status, 'clearlyOff');
    final f = c.facts(BriefingCheckPeriod.morning)!;
    expect(f.verdict, 'clearlyOff');
    expect(f.markers.single.id, 'hrv');
    expect(f.markers.single.low, lessThan(f.markers.single.high));
    final back = BriefingFacts.parse(f.toLine())!;
    expect(back.verdict, 'clearlyOff');
    expect(back.markers.single.valueText, '26');
  });

  test('without last night no morning briefing', () {
    final c = BriefingCheck.run(
      now: _now,
      hrv: _hrv().skip(1).toList(),
      sleep: _sleep().skip(1).toList(),
    );
    expect(c.decide(BriefingCheckPeriod.morning).verdict, 'noNightData');
    expect(c.decide(BriefingCheckPeriod.morning).show, isFalse);
  });

  test('a new marker with few values is not assessable', () {
    final c = BriefingCheck.run(
      now: _now,
      hrv: [
        for (var i = 0; i < 6; i++)
          _Hrv(_ago(i), hrvLastNight: i == 0 ? 10 : 40),
      ],
      sleep: const [],
    );
    expect(c.marker('hrv')!.status, 'notAssessable');
    expect(c.decide(BriefingCheckPeriod.morning).show, isFalse);
  });

  test('a week drifting down is a trend while today is in range', () {
    final c = BriefingCheck.run(
      now: _now,
      hrv: _hrv(
        today: (d) => _Hrv(d, hrvLastNight: 34.5, restingHeartRate: 47),
        week: (i, d) => _Hrv(d, hrvLastNight: 34.5, restingHeartRate: 47),
      ),
      sleep: _sleep(),
    );
    expect(c.marker('hrv')!.status, 'normal');
    expect(c.bodyVerdict, 'trend');
    final f = c.facts(BriefingCheckPeriod.morning)!;
    expect(f.markers.single.weekMean, isTrue);
  });

  test('skin temperature, resting rate and breathing up together: illness', () {
    final c = BriefingCheck.run(
      now: _now,
      hrv: _hrv(
        today: (d) => _Hrv(
          d,
          hrvLastNight: 38,
          restingHeartRate: 50,
          respirationRate: 14.4,
          skinTempDelta: .35,
        ),
      ),
      sleep: _sleep(),
    );
    expect(c.illness, isTrue);
    expect(c.facts(BriefingCheckPeriod.evening)!.verdict, 'illness');
    expect(c.facts(BriefingCheckPeriod.morning)!.tip, 'illness');
  });

  test('evening: a run instead of the planned ride is a swap, not missed', () {
    final c = BriefingCheck.run(
      now: DateTime(2026, 12, 23, 20, 27),
      hrv: _hrv(),
      sleep: _sleep(),
      doneToday: const [BriefingSession('running', 41, 40)],
      openToday: const [BriefingSession('cycling', 33, 36)],
      plannedLoadToday: 36,
      tomorrow: const [BriefingSession('strength', 45, 50)],
    );
    expect(c.swaps.single.done.sport, 'running');
    expect(c.missed, isEmpty);
    expect(c.decide(BriefingCheckPeriod.evening).show, isFalse);
  });

  test(
    'evening: strength that took far longer than planned was still done',
    () {
      BriefingCheck after(int minutes) => BriefingCheck.run(
        now: DateTime(2026, 12, 23, 21),
        hrv: _hrv(),
        sleep: _sleep(),
        doneToday: [BriefingSession('strength', minutes, 40)],
        openToday: const [BriefingSession('strength', 35, 35)],
        plannedLoadToday: 35,
      );
      expect(after(118).missed, isEmpty);
      expect(after(10).missed, hasLength(1));
    },
  );

  test('evening: a session not done counts only after the training time', () {
    BriefingCheck at(int hour) => BriefingCheck.run(
      now: DateTime(2026, 12, 23, hour),
      hrv: _hrv(),
      sleep: _sleep(),
      openToday: const [BriefingSession('strength', 45, 50)],
      plannedLoadToday: 50,
      trainingEndMinute: 21 * 60,
    );
    expect(at(19).decide(BriefingCheckPeriod.evening).show, isFalse);
    final f = at(21).facts(BriefingCheckPeriod.evening)!;
    expect(f.verdict, 'missed');
    expect(f.missed.single.minutes, 45);
    expect(f.tip, 'noCatchUp');
  });

  test('evening: much more load than planned', () {
    final c = BriefingCheck.run(
      now: DateTime(2026, 12, 23, 20),
      hrv: _hrv(),
      sleep: _sleep(today: 6.5, need: 7.8),
      doneToday: const [BriefingSession('running', 95, 140)],
      plannedLoadToday: 40,
      tomorrow: const [BriefingSession('strength', 45, 50)],
    );
    final f = c.facts(BriefingCheckPeriod.evening)!;
    expect(f.verdict, 'harder');
    expect(f.tip, 'bedEarlier:60');
    expect(f.tomorrow.single.sport, 'strength');
  });

  test('two markers slightly off together make a combination', () {
    final c = BriefingCheck.run(
      now: _now,
      hrv: _hrv(
        today: (d) => _Hrv(
          d,
          hrvLastNight: 34,
          restingHeartRate: 47,
          respirationRate: 14.4,
        ),
      ),
      sleep: _sleep(),
    );
    expect(c.marker('hrv')!.status, 'normal');
    expect(c.marker('resp')!.status, 'normal');
    expect(c.combination, containsAll(['hrv', 'resp']));
    expect(c.bodyVerdict, 'combination');
  });

  test('stress alone never raises a briefing', () {
    final c = BriefingCheck.run(
      now: _now,
      hrv: _hrv(
        week: (i, d) => _Hrv(
          d,
          hrvLastNight: 39,
          restingHeartRate: 47,
          stressLevel: i == 1 ? 80 : 30,
        ),
      ),
      sleep: _sleep(),
    );
    expect(c.marker('stress')!.isOff, isTrue);
    expect(c.decide(BriefingCheckPeriod.morning).show, isFalse);
  });
}
