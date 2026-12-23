import 'dart:math' as math;

import '../models/sleep_orientation.dart';
import '../models/scores.dart' show SleepNeedSource;
import 'sleep_duration_reference.dart';
export '../models/sleep_orientation.dart';

/// Exact exponential transitions for the normalized S component. No process C,
/// physiological clearance rate, strain bonus or accumulated-debt bonus is fitted.
abstract final class SleepPressure {
  static const wakeHours = 18.2, sleepHours = 4.2;

  static double advance(double state, double hours, SleepWakeState kind) {
    if (!state.isFinite ||
        state < 0 ||
        state > 1 ||
        !hours.isFinite ||
        hours < 0 ||
        kind == SleepWakeState.unknown) {
      throw ArgumentError('Invalid sleep-pressure transition');
    }
    if (hours == 0) return state;
    return kind == SleepWakeState.asleep
        ? state * math.exp(-hours / sleepHours)
        : 1 - (1 - state) * math.exp(-hours / wakeHours);
  }

  static double referenceWake(double baseHours) {
    if (!baseHours.isFinite || baseHours < 7 || baseHours > 10) {
      throw ArgumentError('Reference must be between 7 and 10 hours');
    }
    final a = math.exp(-(24 - baseHours) / wakeHours);
    final b = math.exp(-baseHours / sleepHours);
    return b * (1 - a) / (1 - a * b);
  }

  static double rawHours(double state, double target) {
    if (!state.isFinite ||
        state < 0 ||
        state > 1 ||
        !target.isFinite ||
        target <= 0 ||
        target > 1) {
      throw ArgumentError('Invalid sleep-pressure comparison');
    }
    return state == 0 ? 0 : math.max(0, sleepHours * math.log(state / target));
  }
}

class _Piece {
  const _Piece(this.start, this.end, this.state, this.low, this.high);
  final DateTime start, end;
  final SleepWakeState state;
  final double low, high;
}

/// Sweep endpoints once: equal labels overlap harmlessly; contradictory labels
/// are unknown, independent of input order or source priority.
class SleepPressureTrace {
  SleepPressureTrace(Iterable<SleepWakeSpan> spans, this.start, this.end) {
    if (!end.isAfter(start)) {
      throw ArgumentError('Empty or reversed pressure trace');
    }
    final events = <int, List<int>>{};
    final first = start.microsecondsSinceEpoch,
        last = end.microsecondsSinceEpoch;
    events[first] = [0, 0];
    events[last] = [0, 0];
    for (final s in spans) {
      if (!s.end.isAfter(s.start) || s.state == SleepWakeState.unknown) {
        continue;
      }
      final a = math.max(first, s.start.microsecondsSinceEpoch);
      final b = math.min(last, s.end.microsecondsSinceEpoch);
      if (b <= a) continue;
      final index = s.state == SleepWakeState.asleep ? 0 : 1;
      (events[a] ??= [0, 0])[index]++;
      (events[b] ??= [0, 0])[index]--;
    }
    final times = events.keys.toList()..sort();
    var low = 0.0, high = 1.0, asleep = 0, awake = 0;
    for (var i = 0; i + 1 < times.length; i++) {
      final e = events[times[i]]!;
      asleep += e[0];
      awake += e[1];
      final kind = asleep > 0 && awake == 0
          ? SleepWakeState.asleep
          : awake > 0 && asleep == 0
          ? SleepWakeState.awake
          : SleepWakeState.unknown;
      if (asleep > 0 && awake > 0) hasConflict = true;
      final a = DateTime.fromMicrosecondsSinceEpoch(times[i], isUtc: true);
      final b = DateTime.fromMicrosecondsSinceEpoch(times[i + 1], isUtc: true);
      _pieces.add(_Piece(a, b, kind, low, high));
      final hours =
          b.difference(a).inMicroseconds / Duration.microsecondsPerHour;
      low = SleepPressure.advance(
        low,
        hours,
        kind == SleepWakeState.unknown ? SleepWakeState.asleep : kind,
      );
      high = SleepPressure.advance(
        high,
        hours,
        kind == SleepWakeState.unknown ? SleepWakeState.awake : kind,
      );
    }
  }
  final DateTime start, end;
  final _pieces = <_Piece>[];
  bool hasConflict = false;

  ({double low, double high}) at(DateTime time) {
    if (time.isBefore(start) || time.isAfter(end)) {
      throw ArgumentError('Time outside pressure trace');
    }
    for (final p in _pieces.reversed) {
      if (!time.isBefore(p.start)) {
        final h =
            time.difference(p.start).inMicroseconds /
            Duration.microsecondsPerHour;
        return (
          low: SleepPressure.advance(
            p.low,
            h,
            p.state == SleepWakeState.unknown ? SleepWakeState.asleep : p.state,
          ),
          high: SleepPressure.advance(
            p.high,
            h,
            p.state == SleepWakeState.unknown ? SleepWakeState.awake : p.state,
          ),
        );
      }
    }
    return (low: 0, high: 1);
  }

  double coverage(DateTime from, DateTime to) {
    if (!to.isAfter(from)) return 0;
    var known = 0;
    for (final p in _pieces) {
      if (p.state == SleepWakeState.unknown) continue;
      final a = from.isAfter(p.start) ? from : p.start;
      final b = to.isBefore(p.end) ? to : p.end;
      if (b.isAfter(a)) known += b.difference(a).inMicroseconds;
    }
    return (known / to.difference(from).inMicroseconds).clamp(0, 1);
  }
}

abstract final class SleepOrientationModel {
  static DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);
  static bool _known(String? source) =>
      source != null &&
      source.isNotEmpty &&
      !const {'unknown', 'mixed'}.contains(source.trim().toLowerCase());
  static double _median(List<double> values) {
    final a = [...values]..sort();
    final m = a.length ~/ 2;
    return a.length.isOdd ? a[m] : (a[m - 1] + a[m]) / 2;
  }

  static double? _z(
    double? value,
    Iterable<double?> prior,
    double floor, {
    bool log = false,
  }) {
    if (value == null || !value.isFinite || (log && value <= 0)) return null;
    final a = [
      for (final x in prior)
        if (x != null && x.isFinite && (!log || x > 0)) log ? math.log(x) : x,
    ];
    if (a.length < 14) return null;
    final median = _median(a);
    final mad = _median([for (final x in a) (x - median).abs()]);
    return ((log ? math.log(value) : value) - median) /
        math.max(1.4826 * mad, floor);
  }

  static SleepOrientation evaluate({
    required DateTime date,
    required DateTime? bedtime,
    required Iterable<SleepModelNight> nights,
    Iterable<SleepWakeSpan> awakeEvidence = const [],
    String? sleepSource,
    String? timelineSource,
    String? deviceSource,
  }) {
    final day = _day(date);
    // Future outcomes and the evaluated night never enter the baseline or fit.
    final byDay = <DateTime, SleepModelNight>{};
    final completed = <SleepModelNight>[];
    for (final n in nights) {
      final key = _day(n.date);
      if (!key.isBefore(day) ||
          key.isBefore(DateTime(day.year, day.month, day.day - 84)) ||
          (bedtime != null &&
              n.sleepEnd != null &&
              n.sleepEnd!.isAfter(bedtime))) {
        continue;
      }
      completed.add(n);
      if ((byDay[key]?.totalSleepSeconds ?? -1) < n.totalSleepSeconds) {
        byDay[key] = n;
      }
    }
    final history = byDay.values.toList()
      ..sort((a, b) => a.date.compareTo(b.date));
    // How long the athlete sleeps, from every device: sleep length hardly
    // depends on the device, and a new one must not start the reference
    // again from 8 h (23 Dec 2026: a band worn for 11 nights after a watch's
    // 23). The pressure fit below stays with one device's timeline.
    Iterable<SleepModelNight> before(DateTime d) =>
        history.where((n) => _day(n.date).isBefore(_day(d)));
    SleepDurationReference baseFor(DateTime d) =>
        SleepDurationReference.estimate(date: d, history: before(d));
    final reference = baseFor(day);
    final base = reference.duration;
    final baseH = base.inMinutes / 60;
    var target = SleepPressure.referenceWake(8);
    final issues = <SleepOrientationIssue>{};
    if (reference.nights < 14) issues.add(SleepOrientationIssue.sparseHistory);
    final recent7 = history
        .where(
          (n) =>
              !_day(
                n.date,
              ).isBefore(DateTime(day.year, day.month, day.day - 7)) &&
              n.totalSleepSeconds > 0,
        )
        .toList();
    final short = recent7
        .where(
          (n) =>
              n.totalSleepSeconds / 3600 <
              baseFor(n.date).duration.inMinutes / 60 - .5,
        )
        .length;
    if (short >= 3) issues.add(SleepOrientationIssue.repeatedShortNights);

    final spans = <SleepWakeSpan>[
      for (final n in completed)
        ...n.spans.where((s) => bedtime != null && !s.end.isAfter(bedtime)),
      ...awakeEvidence.where((s) => bedtime != null && !s.end.isAfter(bedtime)),
    ];
    final traceStart = bedtime == null
        ? null
        : DateTime(day.year, day.month, day.day - 84);
    final trace = bedtime == null || !bedtime.isAfter(traceStart!)
        ? null
        : SleepPressureTrace(spans, traceStart, bedtime);
    if (trace?.hasConflict ?? false) {
      issues.add(SleepOrientationIssue.conflictingIntervals);
    }
    final eligible = <({DateTime date, double pressure})>[];
    String? lastSource;
    if (trace != null) {
      for (final n in history) {
        final start = n.sleepStart, end = n.sleepEnd, p = n.physiology;
        if (start == null ||
            end == null ||
            !end.isAfter(start) ||
            start.isBefore(trace.start) ||
            end.isAfter(trace.end) ||
            p == null) {
          continue;
        }
        final phaseSource = n.timelineSource ?? n.source;
        if (lastSource != null && phaseSource != lastSource) {
          eligible.clear();
          target = SleepPressure.referenceWake(
            baseFor(n.date).duration.inMinutes / 60,
          );
          issues.add(SleepOrientationIssue.sourceChanged);
        }
        lastSource = phaseSource;
        if (_known(timelineSource ?? sleepSource) &&
            phaseSource != (timelineSource ?? sleepSource)) {
          continue;
        }
        if (!_known(phaseSource)) {
          issues.add(SleepOrientationIssue.unknownSleepSource);
          continue;
        }
        if (_known(sleepSource) && n.source != sleepSource) continue;
        if (!_known(p.source) || !_known(p.hrvSource ?? p.source)) {
          issues.add(SleepOrientationIssue.unknownPhysiologySource);
          continue;
        }
        final cutoff = DateTime(n.date.year, n.date.month, n.date.day - 28);
        final previous = history
            .where(
              (h) =>
                  _day(h.date).isBefore(_day(n.date)) &&
                  !_day(h.date).isBefore(cutoff),
            )
            .toList();
        final hrvPrior = previous.where(
          (h) =>
              (h.physiology?.hrvSource ?? h.physiology?.source) ==
              (p.hrvSource ?? p.source),
        );
        final same = previous.where((h) => h.physiology?.source == p.source);
        final zh = _z(
          p.hrv,
          hrvPrior.map((h) => h.physiology?.hrv),
          .05,
          log: true,
        );
        final zr = _z(
          p.restingHr != null && p.restingHr! > 0 ? p.restingHr : null,
          same.map(
            (h) => (h.physiology?.restingHr ?? 0) > 0
                ? h.physiology?.restingHr
                : null,
          ),
          2,
        );
        if (zh == null || zr == null || zh < -.5 || zr > .5) continue;
        var usable = true;
        for (final (value, prior, epsilon, limit, logarithm, upperOnly) in [
          (
            _known(p.respirationSource ?? p.source) && (p.respiration ?? 0) > 0
                ? p.respiration
                : null,
            previous
                .where(
                  (h) =>
                      (h.physiology?.respirationSource ??
                          h.physiology?.source) ==
                      (p.respirationSource ?? p.source),
                )
                .map(
                  (h) => (h.physiology?.respiration ?? 0) > 0
                      ? h.physiology?.respiration
                      : null,
                ),
            .5,
            2.0,
            false,
            false,
          ),
          (
            _known(p.temperatureSource ?? p.source) ? p.temperature : null,
            previous
                .where(
                  (h) =>
                      (h.physiology?.temperatureSource ??
                          h.physiology?.source) ==
                      (p.temperatureSource ?? p.source),
                )
                .map((h) => h.physiology?.temperature),
            .15,
            2.0,
            false,
            false,
          ),
          (
            _known(p.stressSource ?? p.source) ? p.stress : null,
            previous
                .where(
                  (h) =>
                      (h.physiology?.stressSource ?? h.physiology?.source) ==
                      (p.stressSource ?? p.source),
                )
                .map((h) => h.physiology?.stress),
            1.0,
            1.5,
            false,
            true,
          ),
          (
            p.trainingLoad,
            previous.map((h) => h.physiology?.trainingLoad),
            .1,
            1.5,
            true,
            true,
          ),
        ]) {
          final z = _z(
            value == null
                ? null
                : logarithm
                ? value + 1
                : value,
            prior.map(
              (v) => v == null
                  ? null
                  : logarithm
                  ? v + 1
                  : v,
            ),
            epsilon,
            log: logarithm,
          );
          if (z == null) {
            issues.add(SleepOrientationIssue.missingOptionalMetrics);
            continue;
          }
          if (upperOnly ? z > limit : z.abs() > limit) usable = false;
        }
        final state = trace.at(end);
        // An absolutely small interval near zero may still imply hours of
        // uncertainty. Never calibrate a target from that apparent precision.
        final equivalentHours = state.low <= 0
            ? double.infinity
            : SleepPressure.sleepHours * math.log(state.high / state.low);
        if (!usable ||
            equivalentHours > .75 ||
            state.high - state.low > .02 ||
            trace.coverage(start, end) < .9 ||
            n.totalSleepSeconds < 3 * 3600 ||
            n.totalSleepSeconds > 14 * 3600) {
          continue;
        }
        eligible.add((
          date: _day(n.date),
          pressure: (state.low + state.high) / 2,
        ));
        final calCutoff = DateTime(n.date.year, n.date.month, n.date.day - 27);
        final window = eligible
            .where((e) => !e.date.isBefore(calCutoff))
            .toList();
        if (window.length >= 10) {
          final nextDay = DateTime(n.date.year, n.date.month, n.date.day + 1);
          final ref = SleepPressure.referenceWake(
            baseFor(nextDay).duration.inMinutes / 60,
          );
          final candidate = math.min(
            ref,
            _median([for (final e in window) e.pressure]),
          );
          target = math.min(ref, .9 * target + .1 * candidate);
        }
      }
    }
    final calibration = eligible
        .where(
          (e) => !e.date.isBefore(DateTime(day.year, day.month, day.day - 28)),
        )
        .length;
    final refTarget = SleepPressure.referenceWake(baseH);
    if (calibration < 10) {
      target = refTarget;
      issues.add(SleepOrientationIssue.uncalibrated);
    }
    target = math.min(target, refTarget).clamp(1e-9, 1);
    var low = 0.0, high = 1.0, coverage = 0.0;
    if (trace != null) {
      final state = trace.at(bedtime!);
      low = state.low;
      high = state.high;
      coverage = trace.coverage(
        bedtime.subtract(const Duration(hours: 24)),
        bedtime,
      );
    } else {
      issues.add(SleepOrientationIssue.missingBedtime);
    }
    final rawLow = SleepPressure.rawHours(low, target);
    final rawHigh = SleepPressure.rawHours(high, target);
    final certain =
        trace != null &&
        coverage >= .9 &&
        high - low <= .05 &&
        rawHigh - rawLow <= .75;
    if (!certain) issues.add(SleepOrientationIssue.uncertainTimeline);
    final modelled = certain && reference.nights >= 14;
    double bounded(double h) => h.clamp(baseH, math.min(baseH + 1, 10));
    Duration rounded(double h) => Duration(minutes: (h * 4).round() * 15);
    final raw = SleepPressure.rawHours((low + high) / 2, target);
    if (modelled &&
        (raw < baseH - 1e-6 || raw > math.min(baseH + 1, 10) + 1e-6)) {
      issues.add(SleepOrientationIssue.outputLimited);
    }
    return SleepOrientation(
      date: day,
      evaluatedAt: bedtime,
      base: base,
      duration: modelled ? rounded(bounded(raw)) : base,
      lower: modelled ? rounded(bounded(rawLow)) : base,
      upper: modelled ? rounded(bounded(rawHigh)) : base,
      modelled: modelled,
      historicalBaseline: reference.source == SleepNeedSource.historyReference,
      historyNights: reference.nights,
      calibrationNights: calibration,
      observedNights7: recent7.length,
      shortNights7: short,
      coverage: coverage,
      target: target,
      pressureLow: low,
      pressureHigh: high,
      deviceSource: deviceSource,
      issues: Set.unmodifiable(issues),
    );
  }
}
