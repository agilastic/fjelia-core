// How training load is spread over the weeks: how fast fitness rises (ramp
// rate), how alike the days are (Foster's monotony) and the strain they add
// up to, and how the time divides between easy, moderate and hard
// (polarisation). The same on the phone and the computer. Pure computation.
import 'dart:math' as math;

import 'execution_scoring.dart' show ExecutionScoring;
import 'training_form.dart' show FormPoint;
import '../utils/week.dart' show weekStartOf;

// --- Ramp rate --------------------------------------------------------------

/// How fast fitness is being added, by its change in a week.
enum RampState {
  /// Falling by more than 3 a week.
  losing,

  /// Within 3 either way.
  steady,

  /// Rising by 3 to 8 a week: building.
  building,

  /// Rising by more than 8 a week: more than most bodies take for long.
  aggressive;

  /// Where building begins, a week; falling is as far below zero.
  static const buildingFrom = 3.0;

  /// Where rising fast begins, a week.
  static const aggressiveFrom = 8.0;

  static RampState of(double ramp) => ramp > aggressiveFrom
      ? aggressive
      : ramp > buildingFrom
      ? building
      : ramp < -buildingFrom
      ? losing
      : steady;
}

/// Fitness now against a week ago, and this week's load (the last 7 days)
/// against the 7 before, from [form] (one point a day, today last); null
/// with fewer than two days.
({double ramp, double week, double weekBefore})? recentLoadTrend(
  List<FormPoint> form,
) {
  if (form.length < 2) return null;
  final n = form.length;
  double sum(int from, int to) => form
      .sublist(from.clamp(0, n), to.clamp(0, n))
      .fold(0.0, (s, p) => s + p.load);
  return (
    ramp: form[n - 1].ctl - form[(n - 8).clamp(0, n - 1)].ctl,
    week: sum(n - 7, n),
    weekBefore: sum(n - 14, n - 7),
  );
}

// --- Monotony and strain ------------------------------------------------------

/// Foster's monotony above this marks a week whose days are too alike: hard
/// days not hard enough or easy days not easy enough.
const highMonotony = 2.0;

/// One calendar week of load.
class LoadWeek {
  const LoadWeek({
    required this.start,
    required this.days,
    required this.load,
    required this.ramp,
    this.monotony,
  });

  /// Its first day.
  final DateTime start;

  /// The days of it with a point (7, fewer for the current week).
  final int days;

  /// The load of its days together.
  final double load;

  /// Fitness at its last day against 7 days before: points a week.
  final double ramp;

  /// The mean daily load over its standard deviation (Foster 1998); null
  /// without load or when every day was the same.
  final double? monotony;

  /// Load times monotony: what the week asked of the body.
  double? get strain => monotony == null ? null : load * monotony!;

  RampState get rampState => RampState.of(ramp);
  bool get monotonous => (monotony ?? 0) > highMonotony;
}

/// The weeks of [form] (one point a day, oldest first), from the week of
/// [from] on, rest days included as zero; the week of the last point may be
/// short.
List<LoadWeek> loadWeeks(
  List<FormPoint> form, {
  DateTime? from,
  bool mondayFirst = true,
}) {
  if (form.isEmpty) return const [];
  DateTime key(DateTime d) => DateTime(d.year, d.month, d.day);
  final byDay = {for (final p in form) key(p.date): p};
  final first = weekStartOf(
    from == null || key(from).isBefore(key(form.first.date))
        ? key(form.first.date)
        : key(from),
    mondayFirst: mondayFirst,
  );
  final last = key(form.last.date);
  final weeks = <LoadWeek>[];
  for (
    var start = first;
    !start.isAfter(last);
    start = DateTime(start.year, start.month, start.day + 7)
  ) {
    final points = [
      for (var i = 0; i < 7; i++)
        ?byDay[DateTime(start.year, start.month, start.day + i)],
    ];
    if (points.isEmpty) continue;
    final loads = [for (final p in points) p.load];
    final total = loads.fold(0.0, (a, b) => a + b);
    final mean = total / loads.length;
    final sd = math.sqrt(
      loads.fold(0.0, (s, l) => s + (l - mean) * (l - mean)) / loads.length,
    );
    final end = points.last;
    final before =
        byDay[DateTime(end.date.year, end.date.month, end.date.day - 7)] ??
        form.first;
    weeks.add(
      LoadWeek(
        start: start,
        days: points.length,
        load: total,
        ramp: end.ctl - before.ctl,
        monotony: total <= 0 || sd < 1e-9 ? null : mean / sd,
      ),
    );
  }
  return weeks;
}

// --- Polarisation -------------------------------------------------------------

/// How training time is spread over easy, moderate and hard (Treff et al.
/// 2019).
enum IntensityDistribution {
  /// Mostly easy, then hard, least in between, polarisation index above 2.
  polarised,

  /// Most easy, less moderate, least hard.
  pyramidal,

  /// Moderate the most.
  threshold,

  /// Hard the most.
  highIntensity,

  /// Mostly easy and some hard, but too little hard for polarised.
  mixed,
}

/// Easy, moderate and hard as shares of the time, the polarisation index
/// and what kind of distribution that is.
class IntensityShares {
  const IntensityShares({
    required this.easy,
    required this.moderate,
    required this.hard,
    required this.distribution,
    this.index,
  });

  /// Shares 0–1: zones 1 and 2, zone 3, zones 4 and up.
  final double easy, moderate, hard;

  /// Treff's polarisation index, log10(easy / moderate × hard × 100); null
  /// without moderate or hard time.
  final double? index;
  final IntensityDistribution distribution;
}

/// [zoneSeconds] (zones 1 to 5, or 6) on the three-zone model; null with
/// less than five minutes.
IntensityShares? intensityShares(List<double> zoneSeconds) {
  final total = zoneSeconds.fold(0.0, (a, b) => a + b);
  if (total < 300 || zoneSeconds.length < 4) return null;
  final easy = (zoneSeconds[0] + zoneSeconds[1]) / total;
  final moderate = zoneSeconds[2] / total;
  final hard = zoneSeconds.skip(3).fold(0.0, (a, b) => a + b) / total;
  final index = ExecutionScoring.polarizationIndex(zoneSeconds);
  final distribution = moderate >= easy && moderate >= hard
      ? IntensityDistribution.threshold
      : hard >= easy
      ? IntensityDistribution.highIntensity
      : hard > moderate && (index ?? 0) > 2
      ? IntensityDistribution.polarised
      : moderate >= hard
      ? IntensityDistribution.pyramidal
      : IntensityDistribution.mixed;
  return IntensityShares(
    easy: easy,
    moderate: moderate,
    hard: hard,
    index: index,
    distribution: distribution,
  );
}
