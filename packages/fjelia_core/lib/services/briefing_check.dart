/// Whether today needs a briefing at all, and what it says when it does.
///
/// A briefing appears only when something stands out against the athlete's
/// own normal range (23 Dec 2026: a briefing that comments on every value
/// read 33 against 36 ms HRV as "functional overload"). Each marker is
/// compared with its own last 60 days, as WHOOP, Oura and Garmin do; a
/// marker with fewer than [briefingMinBaseline] values is not assessable
/// and never raises a briefing on its own.
///
/// What raises one:
/// - a single night outside the normal range ([briefingOffZ] spreads in the
///   unhealthy direction; [briefingClearlyOffZ] is clearly off);
/// - a trend: the 7-day mean [briefingTrendZ] spreads off the baseline,
///   while each day on its own may be normal;
/// - a combination: two markers [briefingComboZ] spreads off at once, one of
///   them primary;
/// - the illness pattern: skin temperature, resting heart rate and
///   breathing rate rising together;
/// - in the evening, the day against the plan: a session missed, or one done
///   much harder than planned. A swap of similar size (a run instead of a
///   ride) is normal.
///
/// The check decides; a model only phrases its [BriefingFacts] in four
/// lines, and the app writes the same four lines itself when it cannot.
/// Stress and blood pressure are secondary: they support another signal,
/// never raise a briefing alone. Pure computation.
library;

import 'dart:math' as math;

import '../models/health_views.dart';
import '../models/record_views.dart';

/// How many days back a marker's normal range reaches.
const briefingBaselineDays = 60;

/// The fewest earlier values a marker's normal range is built from.
const briefingMinBaseline = 14;

/// Spreads in the unhealthy direction from which one night is off.
const briefingOffZ = 1.5;

/// Spreads from which one night is clearly off.
const briefingClearlyOffZ = 2.5;

/// Spreads of the daily values the 7-day mean must be off for a trend.
const briefingTrendZ = 1.0;

/// Spreads each of two markers must be off for a combination.
const briefingComboZ = 1.25;

/// The periods a briefing is written for, as the app names them.
enum BriefingCheckPeriod { morning, lunch, afternoon, evening }

/// One marker against the athlete's own normal range.
class BriefingMarker {
  const BriefingMarker({
    required this.id,
    required this.secondary,
    this.value,
    this.mean,
    this.spread,
    this.baselineCount = 0,
    this.z,
    this.trendMean,
    this.trendZ,
    required this.status,
  });

  /// `hrv`, `rhr`, `sleep`, `resp`, `skinTemp`, `spo2`, `stress`, `systolic`.
  final String id;

  /// Stress and blood pressure: only support another signal.
  final bool secondary;

  /// Today's value (last night's for the night markers), null when missing.
  final double? value;

  /// The baseline's mean and spread (a standard deviation, with a floor so
  /// a very steady marker does not read every small change as off).
  final double? mean, spread;
  final int baselineCount;

  /// Spreads from the mean, positive in the unhealthy direction.
  final double? z;

  /// The last seven days' mean, and its spreads from the baseline.
  final double? trendMean, trendZ;

  /// `normal`, `off`, `clearlyOff`, `notAssessable` or `missing`.
  final String status;

  /// The normal range as shown: mean ± [briefingOffZ] spreads.
  double? get low => mean == null ? null : mean! - spread! * briefingOffZ;
  double? get high => mean == null ? null : mean! + spread! * briefingOffZ;

  bool get isOff => status == 'off' || status == 'clearlyOff';
  bool get trending => trendZ != null && trendZ! >= briefingTrendZ;

  /// The unit a marker is written with.
  String get unit => switch (id) {
    'hrv' => 'ms',
    'rhr' => 'bpm',
    'sleep' => 'h',
    'resp' => '/min',
    'skinTemp' => '°C',
    'spo2' => '%',
    'systolic' => 'mmHg',
    _ => '',
  };

  /// The decimals a marker is written with.
  int get digits => switch (id) {
    'sleep' || 'resp' || 'skinTemp' => 1,
    _ => 0,
  };

  Map<String, Object?> toJson() => {
    'id': id,
    if (secondary) 'secondary': true,
    'value': _round(value, 2),
    'mean': _round(mean, 2),
    'spread': _round(spread, 2),
    'low': _round(low, 2),
    'high': _round(high, 2),
    'n': baselineCount,
    'z': _round(z, 2),
    'trendMean': _round(trendMean, 2),
    'trendZ': _round(trendZ, 2),
    'status': status,
  };
}

/// A planned or done session: sport and minutes, and its load.
class BriefingSession {
  const BriefingSession(this.sport, this.minutes, [this.load]);
  final String sport;
  final int minutes;
  final double? load;

  bool get isStrength => sport.contains('strength') || sport == 'training';

  @override
  String toString() => '$sport/$minutes';
}

/// The result of the check: every marker, every trigger, and the decision.
class BriefingCheck {
  const BriefingCheck({
    required this.at,
    required this.markers,
    required this.nightData,
    required this.combination,
    required this.illness,
    required this.doneToday,
    required this.openToday,
    required this.swaps,
    required this.missed,
    required this.harder,
    required this.tomorrow,
    this.restToday = false,
    this.restTomorrow = false,
    this.awayToday,
    this.awayTomorrow,
    this.sleepGapHours,
  });

  final DateTime at;
  final List<BriefingMarker> markers;

  /// Last night's data arrived: HRV or sleep dated today.
  final bool nightData;

  /// The ids of the markers that together make a combination; empty without.
  final List<String> combination;
  final bool illness;
  final List<BriefingSession> doneToday, openToday, tomorrow;

  /// A done session standing in for a planned one of similar size.
  final List<({BriefingSession done, BriefingSession planned})> swaps;

  /// Planned sessions nothing was done for (counts in the evening).
  final List<BriefingSession> missed;

  /// Today's done load much above the plan's.
  final bool harder;
  final bool restToday, restTomorrow;
  final String? awayToday, awayTomorrow;

  /// Last night's sleep against its need, in hours (negative: short).
  final double? sleepGapHours;

  BriefingMarker? marker(String id) =>
      markers.where((m) => m.id == id).firstOrNull;

  Iterable<BriefingMarker> get _primary => markers.where((m) => !m.secondary);

  /// What the body says: `illness`, `clearlyOff`, `off`, `combination`,
  /// `trend`, `normal`, or `noNightData`.
  String get bodyVerdict {
    if (illness) return 'illness';
    if (_primary.any((m) => m.status == 'clearlyOff')) return 'clearlyOff';
    if (_primary.any((m) => m.status == 'off')) return 'off';
    if (combination.isNotEmpty) return 'combination';
    if (_primary.any((m) => m.trending)) return 'trend';
    return nightData ? 'normal' : 'noNightData';
  }

  /// What the day against the plan says (evening): `missed`, `harder` or
  /// `asPlanned`.
  String get dayVerdict => missed.isNotEmpty
      ? 'missed'
      : harder
      ? 'harder'
      : 'asPlanned';

  static bool isEvening(BriefingCheckPeriod p) =>
      p == BriefingCheckPeriod.evening;

  /// Whether a briefing is shown for [period], and why: the verdict it is
  /// written for, or why there is none (`normal`, `noNightData`).
  ({bool show, String verdict}) decide(BriefingCheckPeriod period) {
    final body = bodyVerdict;
    if (isEvening(period)) {
      // The evening is about the day; the body only when it is serious.
      if (body == 'illness' || body == 'clearlyOff') {
        return (show: true, verdict: body);
      }
      if (dayVerdict != 'asPlanned') return (show: true, verdict: dayVerdict);
      return (show: false, verdict: body == 'noNightData' ? body : 'normal');
    }
    if (body == 'noNightData' || body == 'normal') {
      return (show: false, verdict: body);
    }
    return (show: true, verdict: body);
  }

  /// The markers behind the verdict, worst first, at most two.
  List<BriefingMarker> reasons() {
    final body = bodyVerdict;
    final List<BriefingMarker> picked;
    if (body == 'illness') {
      picked = [
        for (final id in const ['skinTemp', 'rhr', 'resp']) ?marker(id),
      ]..sort((a, b) => (b.z ?? 0).compareTo(a.z ?? 0));
    } else if (body == 'combination') {
      picked = [for (final id in combination) ?marker(id)]
        ..sort((a, b) => (b.z ?? 0).compareTo(a.z ?? 0));
    } else if (body == 'trend') {
      picked = [
        for (final m in _primary)
          if (m.trending) m,
      ]..sort((a, b) => (b.trendZ ?? 0).compareTo(a.trendZ ?? 0));
    } else {
      picked = [
        for (final m in _primary)
          if (m.isOff) m,
      ]..sort((a, b) => (b.z ?? 0).compareTo(a.z ?? 0));
    }
    return picked.take(2).toList();
  }

  /// The four lines' content for [period]; null when no briefing is shown.
  BriefingFacts? facts(BriefingCheckPeriod period) {
    final d = decide(period);
    if (!d.show) return null;
    final evening = isEvening(period);
    final body = bodyVerdict;
    // Body markers back the verdict when the body raised it.
    final bodyRaised = !evening || body == 'illness' || body == 'clearlyOff';
    final reasons = bodyRaised ? this.reasons() : const <BriefingMarker>[];
    final trend = bodyRaised && body == 'trend';
    return BriefingFacts(
      period: evening ? 'evening' : 'morning',
      verdict: d.verdict,
      markers: [
        for (final m in reasons)
          BriefingFactMarker(
            id: m.id,
            value: trend ? m.trendMean! : m.value!,
            low: m.low!,
            high: m.high!,
            usual: m.mean!,
            unit: m.unit,
            digits: m.digits,
            weekMean: trend,
          ),
      ],
      done: evening ? doneToday : const [],
      swaps: evening ? swaps : const [],
      missed: evening ? missed : const [],
      today: evening ? const [] : openToday,
      tomorrow: evening ? tomorrow : const [],
      restToday: !evening && restToday,
      restTomorrow: evening && restTomorrow,
      away: evening ? awayTomorrow : awayToday,
      tip: _tip(evening, d.verdict),
    );
  }

  /// The one tip: about recovery or sleep, never about training.
  String _tip(bool evening, String verdict) {
    if (verdict == 'illness') return 'illness';
    final gap = sleepGapHours;
    if (gap != null && gap <= -.5) {
      // Rounded to quarter hours, from 15 to 60 minutes.
      final minutes = ((-gap * 60 / 15).round() * 15).clamp(15, 60);
      return 'bedEarlier:$minutes';
    }
    if (evening) {
      return switch (verdict) {
        'harder' => 'refuel',
        'missed' => 'noCatchUp',
        _ => 'sleepRoutine',
      };
    }
    final ids = reasons().map((m) => m.id).toSet();
    if (ids.contains('resp') || ids.contains('spo2')) return 'listenToBody';
    if (ids.contains('sleep')) return 'bedEarlier:30';
    return 'calmDay';
  }

  Map<String, Object?> toJson() => {
    'at': at.toIso8601String(),
    'nightData': nightData,
    'body': bodyVerdict,
    'day': dayVerdict,
    'markers': [for (final m in markers) m.toJson()],
    'combination': combination,
    'illness': illness,
    'done': [for (final s in doneToday) '$s'],
    'open': [for (final s in openToday) '$s'],
    'swaps': [for (final s in swaps) '${s.done}>${s.planned}'],
    'missed': [for (final s in missed) '$s'],
    'harder': harder,
    'tomorrow': [for (final s in tomorrow) '$s'],
    if (restToday) 'restToday': true,
    if (restTomorrow) 'restTomorrow': true,
    'awayToday': ?awayToday,
    'awayTomorrow': ?awayTomorrow,
    'sleepGapH': _round(sleepGapHours, 2),
  };

  /// Runs the check on the last [briefingBaselineDays] days. [hrv] are one
  /// device's nights (HRV differs between devices); [openToday] are today's
  /// planned sessions not yet done, [plannedLoadToday] the load of all of
  /// today's planned sessions, done ones too.
  static BriefingCheck run({
    required DateTime now,
    required List<HrvDayView> hrv,
    required List<SleepNightView> sleep,
    List<BpMeasurementView> bp = const [],
    List<BriefingSession> doneToday = const [],
    List<BriefingSession> openToday = const [],
    double plannedLoadToday = 0,
    List<BriefingSession> tomorrow = const [],
    bool restToday = false,
    bool restTomorrow = false,
    String? awayToday,
    String? awayTomorrow,
    int? trainingEndMinute,
  }) {
    final today = _day(now);
    final markers = <BriefingMarker>[];
    List<(DateTime, double)> series(Iterable<(DateTime, double?)> rows) => [
      for (final (d, v) in rows)
        if (v != null && v.isFinite) (_day(d), v),
    ];
    final sleepDone = [
      for (final s in sleep)
        if (s.totalSleepSeconds > 0 &&
            (s.sleepEnd == null || !s.sleepEnd!.isAfter(now)))
          s,
    ];
    markers
      ..add(
        _marker(
          'hrv',
          series([for (final r in hrv) (r.date, r.hrvLastNight)]),
          today,
          higherIsBetter: true,
          floor: (mean) => mean * .05,
        ),
      )
      ..add(
        _marker(
          'rhr',
          series([
            for (final r in hrv) (r.date, r.restingHeartRate?.toDouble()),
          ]),
          today,
          higherIsBetter: false,
          // Resting rate moves 2 to 3 bpm from day to day.
          floor: (_) => 2,
        ),
      )
      ..add(
        _marker(
          'sleep',
          series([
            for (final s in sleepDone) (s.date, s.totalSleepSeconds / 3600),
          ]),
          today,
          higherIsBetter: true,
          floor: (_) => .4,
          // A nap is not the night: the longest sleep of a day counts.
          longest: true,
        ),
      )
      ..add(
        _marker(
          'resp',
          series([for (final r in hrv) (r.date, r.respirationRate)]),
          today,
          higherIsBetter: false,
          floor: (_) => .4,
        ),
      )
      ..add(
        _marker(
          'skinTemp',
          series([for (final r in hrv) (r.date, r.skinTempDelta)]),
          today,
          higherIsBetter: false,
          floor: (_) => .15,
        ),
      )
      ..add(
        _marker(
          'spo2',
          series([for (final r in hrv) (r.date, r.spo2)]),
          today,
          higherIsBetter: true,
          floor: (_) => .8,
        ),
      )
      // The day's stress is complete only at its end: yesterday's counts.
      ..add(
        _marker(
          'stress',
          series([for (final r in hrv) (r.date, r.stressLevel)]),
          today.subtract(const Duration(days: 1)),
          higherIsBetter: false,
          floor: (_) => 5,
          secondary: true,
        ),
      )
      ..add(
        _marker(
          'systolic',
          _dailyMeans([
            for (final m in bp) (m.measuredAt, m.systolic.toDouble()),
          ]),
          today,
          higherIsBetter: false,
          floor: (_) => 4,
          secondary: true,
          // Readings of today or, before the first, of yesterday.
          lenient: true,
        ),
      );
    // Sleep far below its need is off whatever the range says.
    final lastSleep =
        ([
              for (final s in sleepDone)
                if (_day(s.date) == today) s,
            ]..sort(
              (a, b) => b.totalSleepSeconds.compareTo(a.totalSleepSeconds),
            ))
            .firstOrNull;
    final need = lastSleep?.sleepNeedSeconds;
    final gap = lastSleep == null || need == null || need <= 0
        ? null
        : (lastSleep.totalSleepSeconds - need) / 3600;
    if (gap != null && gap <= -1.5) {
      final i = markers.indexWhere((m) => m.id == 'sleep');
      final m = markers[i];
      if (!m.isOff && m.mean != null) {
        markers[i] = BriefingMarker(
          id: m.id,
          secondary: false,
          value: m.value,
          mean: m.mean,
          spread: m.spread,
          baselineCount: m.baselineCount,
          z: m.z,
          trendMean: m.trendMean,
          trendZ: m.trendZ,
          status: 'off',
        );
      }
    }
    // SpO2 is judged against a fixed floor too: below 92 % is clearly off,
    // and above 95 % nothing is off however steady it usually is.
    final si = markers.indexWhere((m) => m.id == 'spo2');
    final spo2 = markers[si];
    if (spo2.value != null) {
      final status = spo2.value! < 92
          ? 'clearlyOff'
          : spo2.value! >= 95 && spo2.isOff
          ? 'normal'
          : spo2.status;
      if (status != spo2.status) {
        markers[si] = BriefingMarker(
          id: spo2.id,
          secondary: false,
          value: spo2.value,
          // Without a range of its own the floor is the range.
          mean: spo2.mean ?? 97,
          spread: spo2.spread ?? 1.3,
          baselineCount: spo2.baselineCount,
          z: spo2.z,
          trendMean: spo2.trendMean,
          trendZ: spo2.trendZ,
          status: status,
        );
      }
    }
    double zOf(String id) =>
        markers.where((m) => m.id == id).firstOrNull?.z ??
        double.negativeInfinity;
    // Two markers a little off at once, one of them primary; those already
    // off on their own raise the briefing by themselves.
    final slightly = [
      for (final m in markers)
        if (m.status == 'normal' && (m.z ?? 0) >= briefingComboZ) m,
    ];
    final combination =
        slightly.length >= 2 && slightly.any((m) => !m.secondary)
        ? [for (final m in slightly) m.id]
        : <String>[];
    final skin = zOf('skinTemp'), rhr = zOf('rhr'), resp = zOf('resp');
    final illness =
        (skin >= 1 && rhr >= 1 && resp >= 1) ||
        (skin >= 1.5 && (rhr >= 1.5 || resp >= 1.5));
    // The day against the plan: a done session of similar length stands in
    // for a planned one of the same kind (endurance for endurance). Strength
    // that took longer was still done: rests and a clock left running make
    // its time say little.
    final unmatched = [...doneToday];
    final swaps = <({BriefingSession done, BriefingSession planned})>[];
    final missed = <BriefingSession>[];
    // A session still open counts as missed only once the day's training
    // time is over (20:00 without training windows).
    final over = now.hour * 60 + now.minute >= (trainingEndMinute ?? 20 * 60);
    for (final p in openToday) {
      final i = unmatched.indexWhere(
        (d) =>
            d.isStrength == p.isStrength &&
            p.minutes > 0 &&
            d.minutes >= p.minutes * .6 &&
            (p.isStrength || d.minutes <= p.minutes * 1.6),
      );
      if (i < 0) {
        if (over) missed.add(p);
      } else {
        swaps.add((done: unmatched.removeAt(i), planned: p));
      }
    }
    final doneLoad = doneToday.fold(0.0, (a, s) => a + (s.load ?? 0));
    final harder =
        doneLoad >= 60 &&
        doneLoad >= math.max(plannedLoadToday * 1.5, plannedLoadToday + 40);
    return BriefingCheck(
      at: now,
      markers: markers,
      nightData: [
        for (final id in const ['hrv', 'sleep', 'rhr'])
          markers.firstWhere((m) => m.id == id),
      ].any((m) => m.value != null),
      combination: combination,
      illness: illness,
      doneToday: doneToday,
      openToday: openToday,
      swaps: swaps,
      missed: missed,
      harder: harder,
      tomorrow: tomorrow,
      restToday: restToday,
      restTomorrow: restTomorrow,
      awayToday: awayToday,
      awayTomorrow: awayTomorrow,
      sleepGapHours: gap,
    );
  }

  /// One marker: [day]'s value against the days before it.
  static BriefingMarker _marker(
    String id,
    List<(DateTime, double)> series,
    DateTime day, {
    required bool higherIsBetter,
    required double Function(double mean) floor,
    bool secondary = false,
    bool lenient = false,
    bool longest = false,
  }) {
    final byDay = <DateTime, double>{};
    // One value a day: the first row, or the largest with [longest].
    for (final (d, v) in series) {
      final had = byDay[d];
      if (had == null || (longest && v > had)) byDay[d] = v;
    }
    var at = day;
    var value = byDay[day];
    if (value == null && lenient) {
      at = day.subtract(const Duration(days: 1));
      value = byDay[at];
    }
    List<double> between(int fromDaysAgo, int toDaysAgo) => [
      for (final e in byDay.entries)
        if (at.difference(e.key).inDays >= fromDaysAgo &&
            at.difference(e.key).inDays <= toDaysAgo)
          e.value,
    ];
    final baseline = between(1, briefingBaselineDays);
    final sign = higherIsBetter ? -1.0 : 1.0;
    if (baseline.length < briefingMinBaseline) {
      return BriefingMarker(
        id: id,
        secondary: secondary,
        value: value,
        baselineCount: baseline.length,
        status: value == null ? 'missing' : 'notAssessable',
      );
    }
    final (mean, sd) = _meanSd(baseline);
    final spread = math.max(sd, floor(mean));
    final z = value == null ? null : sign * (value - mean) / spread;
    // The trend: this week's mean against the weeks before it.
    final week = between(0, 6);
    final before = between(7, briefingBaselineDays);
    double? trendMean, trendZ;
    if (week.length >= 5 && before.length >= briefingMinBaseline) {
      final (m7, _) = _meanSd(week);
      final (mb, sdb) = _meanSd(before);
      trendMean = m7;
      trendZ = sign * (m7 - mb) / math.max(sdb, floor(mb));
    }
    final status = value == null
        ? 'missing'
        : z! >= briefingClearlyOffZ
        ? 'clearlyOff'
        : z >= briefingOffZ
        ? 'off'
        : 'normal';
    return BriefingMarker(
      id: id,
      secondary: secondary,
      value: value,
      mean: mean,
      spread: spread,
      baselineCount: baseline.length,
      z: z,
      trendMean: trendMean,
      trendZ: trendZ,
      status: status,
    );
  }

  static List<(DateTime, double)> _dailyMeans(List<(DateTime, double)> rows) {
    final sums = <DateTime, (double, int)>{};
    for (final (d, v) in rows) {
      final k = _day(d);
      final (s, n) = sums[k] ?? (0.0, 0);
      sums[k] = (s + v, n + 1);
    }
    return [for (final e in sums.entries) (e.key, e.value.$1 / e.value.$2)];
  }

  static (double, double) _meanSd(List<double> v) {
    final mean = v.reduce((a, b) => a + b) / v.length;
    if (v.length < 2) return (mean, 0);
    final variance =
        v.fold(0.0, (a, x) => a + (x - mean) * (x - mean)) / (v.length - 1);
    return (mean, math.sqrt(variance));
  }
}

/// A marker as the briefing writes it: value against the normal range.
class BriefingFactMarker {
  const BriefingFactMarker({
    required this.id,
    required this.value,
    required this.low,
    required this.high,
    required this.usual,
    required this.unit,
    required this.digits,
    this.weekMean = false,
  });

  final String id;

  /// [low] to [high] is the normal range; [usual] its middle, the athlete's
  /// mean.
  final double value, low, high, usual;
  final String unit;
  final int digits;

  /// [value] is the last seven days' mean (a trend), not one night.
  final bool weekMean;

  String _n(double v) {
    final s = v.toStringAsFixed(digits);
    return s == '-0' || s == '-0.0' ? s.substring(1) : s;
  }

  String get valueText =>
      id == 'skinTemp' && value > 0 ? '+${_n(value)}' : _n(value);
  String get lowText => id == 'skinTemp' && low > 0 ? '+${_n(low)}' : _n(low);
  String get highText =>
      id == 'skinTemp' && high > 0 ? '+${_n(high)}' : _n(high);
  String get usualText =>
      id == 'skinTemp' && usual > 0 ? '+${_n(usual)}' : _n(usual);

  String toItem() =>
      '$id=$valueText@$lowText~$highText~$usualText${weekMean ? '@week' : ''}';

  static BriefingFactMarker? parse(String item) {
    final eq = item.indexOf('=');
    if (eq < 0) return null;
    final id = item.substring(0, eq);
    final parts = item.substring(eq + 1).split('@');
    if (parts.length < 2) return null;
    final range = parts[1].split('~');
    final value = double.tryParse(parts[0]);
    final low = range.isEmpty ? null : double.tryParse(range.first);
    final high = range.length < 2 ? null : double.tryParse(range[1]);
    final usual = range.length < 3 ? null : double.tryParse(range[2]);
    if (value == null || low == null || high == null || usual == null) {
      return null;
    }
    final m = BriefingMarker(id: id, secondary: false, status: 'normal');
    final decimals = parts[0].contains('.')
        ? parts[0].length - parts[0].indexOf('.') - 1
        : 0;
    return BriefingFactMarker(
      id: id,
      value: value,
      low: low,
      high: high,
      usual: usual,
      unit: m.unit,
      digits: decimals,
      weekMean: parts.length > 2 && parts[2] == 'week',
    );
  }
}

/// What a briefing says, decided by [BriefingCheck]: four lines of verdict,
/// reason, plan and tip.
///
/// Line form: `[BriefFacts:Period:evening,Verdict:missed,Markers:hrv=28@31~41,
/// Done:running/41,Swaps:running/41>cycling/33,Missed:strength/45,
/// Today:none,Tomorrow:strength/45,Tip:bedEarlier:30]`.
class BriefingFacts {
  const BriefingFacts({
    required this.period,
    required this.verdict,
    this.markers = const [],
    this.done = const [],
    this.swaps = const [],
    this.missed = const [],
    this.today = const [],
    this.tomorrow = const [],
    this.restToday = false,
    this.restTomorrow = false,
    this.away,
    required this.tip,
  });

  /// `morning` (also lunch and afternoon) or `evening`.
  final String period;

  /// `illness`, `clearlyOff`, `off`, `combination`, `trend`, `missed` or
  /// `harder`.
  final String verdict;
  final List<BriefingFactMarker> markers;
  final List<BriefingSession> done, missed, today, tomorrow;
  final List<({BriefingSession done, BriefingSession planned})> swaps;
  final bool restToday, restTomorrow;

  /// An absence on the plan line's day: today's in the morning, tomorrow's
  /// in the evening.
  final String? away;

  /// `illness`, `bedEarlier:<minutes>`, `refuel`, `noCatchUp`,
  /// `sleepRoutine`, `listenToBody` or `calmDay`.
  final String tip;

  bool get evening => period == 'evening';

  /// Values outside the range are shown against it; values a little off
  /// (a combination, a trend, the illness pattern) against their usual, as
  /// they may still lie inside the range.
  bool get showsRange => verdict == 'off' || verdict == 'clearlyOff';

  static String _list(Iterable<Object> v) =>
      v.isEmpty ? 'none' : v.map((e) => '$e').join('|');

  String toLine() =>
      '[BriefFacts:Period:$period,Verdict:$verdict,'
      'Markers:${_list(markers.map((m) => m.toItem()))},'
      'Done:${_list(done)},'
      'Swaps:${_list(swaps.map((s) => '${s.done}>${s.planned}'))},'
      'Missed:${_list(missed)},Today:${_list(today)},'
      'Tomorrow:${_list(tomorrow)}'
      '${restToday ? ',RestToday:yes' : ''}'
      '${restTomorrow ? ',RestTomorrow:yes' : ''}'
      '${away == null ? '' : ',Away:$away'},Tip:$tip]';

  static BriefingFacts? parse(String text) {
    final m = RegExp(r'\[BriefFacts:([^\]]*)\]').firstMatch(text);
    if (m == null) return null;
    final f = <String, String>{};
    for (final part in m[1]!.split(',')) {
      final i = part.indexOf(':');
      if (i > 0) f[part.substring(0, i)] = part.substring(i + 1);
    }
    List<String> list(String? v) =>
        v == null || v == 'none' ? const [] : v.split('|');
    BriefingSession? session(String item) {
      final p = item.split('/');
      final minutes = p.length == 2 ? int.tryParse(p[1]) : null;
      return minutes == null ? null : BriefingSession(p[0], minutes);
    }

    final period = f['Period'], verdict = f['Verdict'], tip = f['Tip'];
    if (period == null || verdict == null || tip == null) return null;
    return BriefingFacts(
      period: period,
      verdict: verdict,
      markers: [
        for (final i in list(f['Markers'])) ?BriefingFactMarker.parse(i),
      ],
      done: [for (final i in list(f['Done'])) ?session(i)],
      swaps: [
        for (final i in list(f['Swaps']))
          if (i.split('>') case [final d, final p]
              when session(d) != null && session(p) != null)
            (done: session(d)!, planned: session(p)!),
      ],
      missed: [for (final i in list(f['Missed'])) ?session(i)],
      today: [for (final i in list(f['Today'])) ?session(i)],
      tomorrow: [for (final i in list(f['Tomorrow'])) ?session(i)],
      restToday: f['RestToday'] == 'yes',
      restTomorrow: f['RestTomorrow'] == 'yes',
      away: f['Away'],
      tip: tip,
    );
  }

  /// The hash input: what the briefing says, without live figures, so a
  /// value moving inside the same verdict does not rewrite it.
  String get substance =>
      '$period|$verdict|${markers.map((m) => m.id).join('/')}|'
      '${_list(done)}|${_list(missed)}|${_list(today)}|${_list(tomorrow)}|'
      '$restToday|$restTomorrow|$away|$tip';

  static const _markerEnglish = {
    'hrv': 'sleep HRV',
    'rhr': 'resting heart rate',
    'sleep': 'sleep duration',
    'resp': 'breathing rate at night',
    'skinTemp': 'skin temperature (deviation)',
    'spo2': 'blood oxygen at night',
    'stress': "yesterday's stress",
    'systolic': 'systolic blood pressure',
  };

  static String _sport(BriefingSession s) =>
      s.isStrength ? 'strength' : s.sport.replaceAll('_', ' ');

  static String _session(BriefingSession s) => '${_sport(s)} ${s.minutes} min';

  static String _away(String kind) => switch (kind) {
    'illness' => 'unwell',
    'injury' => 'injured',
    'vacation' => 'on holiday',
    _ => 'in the off-season',
  };

  /// The facts in English for a model: everything it may say, nothing else.
  String toModelText() {
    final verdictText = switch (verdict) {
      'illness' => 'skin temperature, resting heart rate and breathing rate are up together, a pattern that often comes before a cold; no diagnosis',
      'clearlyOff' => 'a value is clearly outside the personal normal range',
      'off' => 'a value is outside the personal normal range',
      'combination' => 'two values are slightly off at the same time, which together is worth noting',
      'trend' => 'over the last seven days a value has drifted away from the personal normal range, while single days look normal',
      'missed' => "today's planned session was not done",
      'harder' => 'today was clearly harder than planned',
      _ => verdict,
    };
    final lines = <String>[
      'Line 1 (verdict): $verdictText.',
      if (markers.isNotEmpty)
        'Line 2 (why): ${markers.map((m) => '${_markerEnglish[m.id] ?? m.id} ${m.weekMean ? '7-day mean ' : ''}${m.valueText} ${m.unit} (${showsRange ? 'normal ${m.lowText}-${m.highText}' : 'usually ${m.usualText}'} ${m.unit})').join('; ')}.'
      else if (verdict == 'missed')
        'Line 2 (why): planned but not done: ${missed.map(_session).join(' and ')}.'
      else if (verdict == 'harder')
        'Line 2 (why): done today: ${done.map(_session).join(' and ')}.',
      'Line 3 (plan, as context only): ${_planEnglish()}.',
      'Line 4 (tip): ${_tipEnglish()}.',
    ];
    return lines.join('\n');
  }

  String _planEnglish() {
    if (evening) {
      final parts = <String>[
        if (swaps.isNotEmpty)
          'today ${swaps.map((s) => '${_session(s.done)} instead of ${_session(s.planned)}').join(' and ')}'
        else if (done.isNotEmpty)
          'today done: ${done.map(_session).join(' and ')}',
        if (away != null)
          'tomorrow the athlete is ${_away(away!)}, no training'
        else if (tomorrow.isNotEmpty)
          'tomorrow: ${tomorrow.map(_session).join(' and ')}'
        else if (restTomorrow)
          'tomorrow is a planned rest day'
        else
          'nothing planned tomorrow',
      ];
      return parts.join('; ');
    }
    if (away != null)
      return 'today the athlete is ${_away(away!)}, no training';
    if (today.isNotEmpty) return 'today: ${today.map(_session).join(' and ')}';
    if (restToday) return 'today is a planned rest day';
    return 'nothing more planned today';
  }

  String _tipEnglish() {
    if (tip.startsWith('bedEarlier:')) {
      return 'go to bed about ${tip.substring(11)} minutes earlier tonight';
    }
    return switch (tip) {
      'illness' => 'rest well, drink enough and watch for symptoms such as a sore throat or fever',
      'refuel' =>
        'eat carbohydrates and protein in the next hours and sleep enough',
      'noCatchUp' => 'no need to make up the session',
      'sleepRoutine' => 'go to bed at your usual time',
      'listenToBody' => 'pay attention to how you feel today',
      _ => 'plan breaks today and eat and drink enough',
    };
  }
}

DateTime _day(DateTime d) {
  final l = d.toLocal();
  return DateTime(l.year, l.month, l.day);
}

double? _round(double? v, int digits) {
  if (v == null || !v.isFinite) return null;
  final f = math.pow(10, digits);
  return (v * f).round() / f;
}
