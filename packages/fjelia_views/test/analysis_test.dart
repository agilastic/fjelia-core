import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_core/services/best_efforts.dart' show curveDurationLabel;
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  late AppDatabase db;
  final now = DateTime(2026, 11, 25, 9);
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  String watts(DateTime start, int seconds, int w) => jsonEncode([
    for (var i = 0; i <= seconds; i++)
      {'t': start.toUtc().millisecondsSinceEpoch + i * 1000, 'w': w},
  ]);

  Future<void> ride(String id, DateTime start, int w) => db
      .into(db.activityRecords)
      .insert(
        ActivityRecordsCompanion.insert(
          activityId: id,
          name: 'Ride',
          type: 'cycling',
          startDate: start,
          durationSeconds: 1800,
          avgWatts: Value(w.toDouble()),
          trainingLoad: const Value(40),
          metricsJson: Value(watts(start, 1800, w)),
        ),
      );

  test('an empty database gives an empty analysis', () async {
    final view = await loadAnalysis(db, now: now);
    expect(view.isEmpty, isTrue);
    expect(view.forecast, isEmpty);
    // Six months by week: the 27 weeks they touch.
    expect(view.zoneUnit, ZoneUnit.week);
    expect(view.zoneWeeks, hasLength(27));
    expect(view.easyShare, isNull);
    expect(view.powerCurve.isEmpty, isTrue);
  });

  test('history, forecast, power, zones and thresholds', () async {
    await ride('this', DateTime(2026, 11, 20, 8), 250);
    await ride('last', DateTime(2025, 6, 1, 8), 280);
    await ride('older', DateTime(2024, 6, 1, 8), 400); // before last year
    await db
        .into(db.trainingSessions)
        .insert(
          TrainingSessionsCompanion.insert(
            id: 's',
            planId: 'p',
            athleteId: 'self',
            sessionDate: DateTime(2026, 11, 27),
            sessionNumber: 1,
            weekNumber: 1,
            sport: 'running',
            sessionType: 'x',
            phase: 'base',
            primaryZone: 2,
            title: 'Run',
            plannedDurationMin: 60,
            plannedTrimp: 300,
            sessionLevel: 2,
          ),
        );
    await db
        .into(db.hrZoneSummaries)
        .insert(
          HrZoneSummariesCompanion.insert(
            activityId: 'this',
            definitionId: 1,
            algorithmVersion: 1,
            sport: 'cycling',
            startDate: DateTime(2026, 11, 20, 8),
            elapsedSeconds: 1800,
            coveredSeconds: 1800,
            zoneSecondsJson: '[600,600,300,200,100]',
            computedAt: now,
          ),
        );
    await db
        .into(db.thresholdRecords)
        .insert(
          ThresholdRecordsCompanion.insert(
            date: DateTime(2026, 10, 1),
            activityId: 'this',
            source: 'eftp',
            ftpWatts: const Value(265),
          ),
        );

    final view = await loadAnalysis(
      db,
      range: AnalysisRange.sixWeeks,
      now: now,
    );
    expect(view.form, hasLength(42));
    expect(view.form.last.date, DateTime(2026, 11, 25));
    // What the days' load is made of: only the period's activities.
    expect([for (final a in view.activities) a.id], ['this']);
    expect(view.forecast, hasLength(AnalysisView.forecastDays));
    final planned = view.forecast.firstWhere(
      (p) => p.date == DateTime(2026, 11, 27),
    );
    expect(planned.load, 300);
    // The six weeks' ride; nothing in the six weeks before.
    expect(view.powerCurve.current[1200], 250);
    expect(view.powerCurve.previous, isEmpty);
    expect(view.powerCurve.current.containsKey(3600), isFalse);
    // The phone's card: this year against last.
    final curve = await loadPowerCurve(db, now: now);
    expect(curve.current[1200], 250);
    expect(curve.previous[1200], 280);
    expect(
      [
        for (final d in [5, 180, 1200, 7200]) curveDurationLabel(d),
      ],
      ['5 s', '3 min', '20 min', '2 h'],
    );
    final week = view.zoneWeeks.firstWhere(
      (w) => w.start == DateTime(2026, 11, 16),
    );
    expect(week.total, 1800);
    expect(week.easyShare, closeTo(2 / 3, 0.001));
    expect(view.easyShare, closeTo(2 / 3, 0.001));
    // 1200 s easy, 300 moderate, 300 hard: no less moderate than hard.
    expect(week.shares!.moderate, closeTo(1 / 6, .001));
    expect(view.shares!.distribution, IntensityDistribution.pyramidal);
    expect(view.thresholds.single.ftpWatts, 265);
    // Every week of the six from the Monday before, the ride's with its
    // load; this week's only to today.
    expect(view.loadWeeks.first.start, DateTime(2026, 10, 12));
    expect(view.loadWeeks.last.start, DateTime(2026, 11, 23));
    expect(view.loadWeeks.last.days, 3);
    final rideWeek = view.loadWeeks.firstWhere(
      (w) => w.start == DateTime(2026, 11, 16),
    );
    expect(rideWeek.load, greaterThan(0));
    expect(rideWeek.ramp, greaterThan(0));

    // All of it: from the first day with load.
    final all = await loadAnalysis(db, range: AnalysisRange.all, now: now);
    expect(all.from, all.form.first.date);
    expect(all.form.first.date.isBefore(DateTime(2024, 6, 2)), isTrue);
    // A past period of the athlete's choosing: its days, no forecast.
    final q1 = await loadAnalysis(
      db,
      from: DateTime(2025, 1, 1),
      to: DateTime(2025, 3, 31),
      now: now,
    );
    expect(q1.custom, isTrue);
    expect(q1.form, hasLength(90));
    expect(q1.form.first.date, DateTime(2025, 1, 1));
    expect(q1.activities, isEmpty);
    expect(q1.form.last.date, DateTime(2025, 3, 31));
    expect(q1.forecast, isEmpty);
    // A period past today ends today, and goes on into the plan.
    final on = await loadAnalysis(
      db,
      from: DateTime(2026, 11, 1),
      to: DateTime(2027, 1, 1),
      now: now,
    );
    expect(on.to, DateTime(2026, 11, 25));
    expect(on.forecast, hasLength(AnalysisView.forecastDays));
    expect(view.records[StatsSport.ride]!.allTime.count, 3);
  });

  test('every view follows the period chosen: zones, power, records, '
      'thresholds, totals, years and the training calendar', () async {
    await ride('in', DateTime(2025, 6, 1, 8), 280);
    await ride('before', DateTime(2025, 2, 1, 8), 300);
    await ride('after', DateTime(2026, 11, 20, 8), 250);
    for (final (id, day) in [
      ('in', DateTime(2025, 6, 1, 8)),
      ('after', DateTime(2026, 11, 20, 8)),
    ]) {
      await db
          .into(db.hrZoneSummaries)
          .insert(
            HrZoneSummariesCompanion.insert(
              activityId: id,
              definitionId: 1,
              algorithmVersion: 1,
              sport: 'cycling',
              startDate: day,
              elapsedSeconds: 1800,
              coveredSeconds: 1800,
              zoneSecondsJson: '[600,600,300,200,100]',
              computedAt: now,
            ),
          );
    }
    for (final (day, ftp) in [
      (DateTime(2025, 1, 1), 250),
      (DateTime(2025, 5, 1), 260),
      (DateTime(2025, 9, 1), 270),
    ]) {
      await db
          .into(db.thresholdRecords)
          .insert(
            ThresholdRecordsCompanion.insert(
              date: day,
              activityId: 'in',
              source: 'eftp',
              ftpWatts: Value(ftp),
            ),
          );
    }
    final from = DateTime(2025, 4, 1), to = DateTime(2025, 7, 31);
    final v = await loadAnalysis(db, from: from, to: to, now: now);

    // Zones: the 18 weeks the four months touch.
    expect(v.zoneUnit, ZoneUnit.week);
    expect(v.zoneWeeks, hasLength(18));
    expect(v.zoneWeeks.first.start, DateTime(2025, 3, 31));
    // A year by week would be too many bars: by month.
    final year = await loadAnalysis(
      db,
      from: DateTime(2025),
      to: DateTime(2025, 12, 31),
      now: now,
    );
    expect(year.zoneUnit, ZoneUnit.month);
    expect(year.zoneWeeks, hasLength(12));
    expect(v.zoneWeeks.fold(0.0, (s, w) => s + w.total), 1800);
    // Power: the period's ride against the as long span before it.
    expect(v.powerCurve.current[1200], 280);
    expect(v.powerCurve.previous[1200], 300);
    // Records: the period's own best and totals, besides all time.
    final rides = v.records[StatsSport.ride]!;
    expect(rides.period!.count, 1);
    expect(rides.allTime.count, 3);
    // Thresholds: the one in force at the start and the change in it.
    expect([for (final t in v.thresholdsInPeriod) t.ftpWatts], [250, 260]);
    // Load: its weeks only.
    expect(v.loadWeeks.first.start, DateTime(2025, 3, 31));
    expect(v.loadWeeks.last.start, DateTime(2025, 7, 28));

    // Totals, years and calendar take the period too.
    final months = await loadTotals(
      db,
      by: TotalsBy.month,
      from: from,
      now: to,
    );
    expect(
      [for (final m in months) m.start],
      [for (var m = 7; m >= 3; m--) DateTime(2025, m)],
    );
    expect(months.fold(0, (s, m) => s + m.activities), 1);
    final years = await loadYearProgress(db, from: from, now: to);
    expect([for (final y in years) y.year], [2025]);
    final calendar = await loadTrainingCalendar(db, from: from, today: to);
    expect(calendar.days.first.day, DateTime(2025, 3, 31));
    expect(calendar.days.last.day, DateTime(2025, 8, 3));
    expect(calendar.activeDays, 1);
  });

  test('a ride taken as FTP twice is one row; the history shows changes '
      'only', () async {
    final day = DateTime(2026, 12, 6, 9);
    for (var i = 0; i < 3; i++) {
      await db.insertFtpSnapshot(250, 'ftp_mmp20', date: day);
    }
    await db.insertFtpSnapshot(241, 'ftp_mmp20', date: DateTime(2026, 12, 2));
    expect(await db.select(db.thresholdRecords).get(), hasLength(2));
    final points = changesOnly([
      for (final (d, w) in [(1, 241), (2, 250), (3, 250), (4, 241)])
        ThresholdPoint(
          date: DateTime(2026, 12, d),
          source: 'ftp_mmp20',
          ftpWatts: w,
        ),
      ThresholdPoint(
        date: DateTime(2026, 12, 4),
        source: 'max5',
        vo2PaceSec: 230,
      ),
    ]);
    expect(
      [for (final p in points) p.ftpWatts ?? p.vo2PaceSec],
      [241, 250, 241, 230],
    );
  });
}
