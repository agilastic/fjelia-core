import 'health_views.dart';

enum SleepWakeState { asleep, awake, unknown }

/// A classified interval, never inferred from an absence of sleep records.
class SleepWakeSpan {
  const SleepWakeSpan(this.start, this.end, this.state);
  final DateTime start, end;
  final SleepWakeState state;
}

class SleepPhysiology {
  const SleepPhysiology({
    this.hrv,
    this.restingHr,
    this.respiration,
    this.temperature,
    this.stress,
    this.trainingLoad,
    this.source,
    this.hrvSource,
    this.respirationSource,
    this.temperatureSource,
    this.stressSource,
  });
  final double? hrv, restingHr, respiration, temperature, stress, trainingLoad;
  final String? source,
      hrvSource,
      respirationSource,
      temperatureSource,
      stressSource;
}

/// One completed night with independently sourced classification and physiology.
class SleepModelNight implements SleepNightView {
  const SleepModelNight({
    required this.date,
    required this.totalSleepSeconds,
    this.sleepStart,
    this.sleepEnd,
    this.source,
    this.timelineSource,
    this.physiology,
    this.spans = const [],
  });
  @override
  final DateTime date;
  @override
  final int totalSleepSeconds;
  @override
  final DateTime? sleepStart, sleepEnd;
  final String? source, timelineSource;
  final SleepPhysiology? physiology;
  final List<SleepWakeSpan> spans;
  @override
  int get deepSleepSeconds => 0;
  @override
  int get remSleepSeconds => 0;
  @override
  double? get sleepScore => null;
  @override
  int? get sleepNeedSeconds => null;
  @override
  double? get avgOvernightHrv => physiology?.hrv;
}

enum SleepOrientationIssue {
  missingBedtime,
  sparseHistory,
  uncertainTimeline,
  uncalibrated,
  unknownPhysiologySource,
  unknownSleepSource,
  sourceChanged,
  conflictingIntervals,
  missingOptionalMetrics,
  repeatedShortNights,
  outputLimited,
}

/// Experimental model output. Ranges are scenario bounds, not confidence intervals.
class SleepOrientation {
  const SleepOrientation({
    required this.date,
    required this.evaluatedAt,
    required this.base,
    required this.duration,
    required this.lower,
    required this.upper,
    required this.modelled,
    required this.historyNights,
    required this.calibrationNights,
    required this.observedNights7,
    required this.shortNights7,
    required this.coverage,
    required this.target,
    required this.pressureLow,
    required this.pressureHigh,
    required this.issues,
    this.deviceSource,
    this.historicalBaseline = false,
  });
  static const version = 'homeostatic-v1';
  final DateTime date;
  final DateTime? evaluatedAt;
  final String? deviceSource;
  final Duration base, duration, lower, upper;
  final bool modelled, historicalBaseline;
  final int historyNights, calibrationNights, observedNights7, shortNights7;
  final double coverage, target, pressureLow, pressureHigh;
  final Set<SleepOrientationIssue> issues;

  Map<String, Object?> toJson() => {
    'version': version,
    'date': date.toIso8601String(),
    'deviceSource': deviceSource,
    'evaluatedAt': evaluatedAt?.toIso8601String(),
    'baseMinutes': base.inMinutes,
    'minutes': duration.inMinutes,
    'lowerMinutes': lower.inMinutes,
    'upperMinutes': upper.inMinutes,
    'modelled': modelled,
    'historicalBaseline': historicalBaseline,
    'historyNights': historyNights,
    'calibrationNights': calibrationNights,
    'observedNights7': observedNights7,
    'shortNights7': shortNights7,
    'coverage': coverage,
    'target': target,
    'pressureLow': pressureLow,
    'pressureHigh': pressureHigh,
    'issues': [for (final i in issues) i.name],
  };
}
