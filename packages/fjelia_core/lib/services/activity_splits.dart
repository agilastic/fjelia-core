/// The time for each kilometre of an activity, from its samples.
library;

import '../models/garmin_data.dart' show ActivitySample;

/// One sample: [seconds] of recorded time (pauses left out) and [meters]
/// from the start.
typedef SplitPoint = ({
  double seconds,
  double meters,
  double? heartRate,
  double? elevation,
});

class ActivitySplit {
  const ActivitySplit({
    required this.index,
    required this.meters,
    required this.seconds,
    this.heartRate,
    this.climb,
  });

  /// From 0.
  final int index;

  /// The full length, less for the rest at the end.
  final double meters;
  final double seconds;
  final double? heartRate;

  /// The altitude gained over the split, negative downhill.
  final double? climb;

  double get secondsPerKm => seconds / meters * 1000;
}

/// The phone recording's samples; `timer` already leaves pauses out.
List<SplitPoint> splitPointsOfRecording(List<Map<String, num>> samples) => [
  for (final s in samples)
    if (s['timer'] != null && s['d'] != null)
      (
        seconds: s['timer']!.toDouble(),
        meters: s['d']!.toDouble(),
        heartRate: s['hr']?.toDouble(),
        elevation: s['ele']?.toDouble(),
      ),
];

/// A stored activity's samples, by their clock; a gap in which hardly any
/// ground was covered is a pause and does not count. Empty without times.
List<SplitPoint> splitPointsOfActivity(List<ActivitySample> samples) {
  final out = <SplitPoint>[];
  var seconds = 0.0;
  ActivitySample? last;
  for (final s in samples) {
    if (s.timestamp == null) continue;
    if (last != null) {
      final step = s.timestamp!.difference(last.timestamp!).inMilliseconds;
      if (step < 0) continue;
      final paused =
          step > 15000 && s.distanceMeters - last.distanceMeters < 10;
      if (!paused) seconds += step / 1000;
    }
    out.add((
      seconds: seconds,
      meters: s.distanceMeters,
      heartRate: s.heartRate,
      elevation: s.elevation,
    ));
    last = s;
  }
  return out;
}

/// [points] cut every [every] metres, the times at the marks between two
/// samples interpolated. The rest at the end is a split of its own from
/// [minRest] metres on.
List<ActivitySplit> activitySplits(
  List<SplitPoint> points, {
  double every = 1000,
  double minRest = 50,
}) {
  final out = <ActivitySplit>[];
  if (points.length < 2) return out;
  final origin = points.first;
  var startSeconds = origin.seconds, startMeters = origin.meters;
  var startElevation = origin.elevation;
  double? elevation = startElevation;
  var hrSum = 0.0, hrCount = 0;

  void close(double seconds, double meters) {
    out.add(
      ActivitySplit(
        index: out.length,
        meters: meters - startMeters,
        seconds: seconds - startSeconds,
        heartRate: hrCount == 0 ? null : hrSum / hrCount,
        climb: startElevation == null || elevation == null
            ? null
            : elevation! - startElevation!,
      ),
    );
    startSeconds = seconds;
    startMeters = meters;
    startElevation = elevation;
    hrSum = 0;
    hrCount = 0;
  }

  var previous = origin;
  for (final p in points.skip(1)) {
    // A distance entered by hand at the end, or a counter gone back.
    if (p.meters < previous.meters || p.seconds < previous.seconds) continue;
    while (p.meters - startMeters >= every) {
      final mark = startMeters + every;
      final step = p.meters - previous.meters;
      final part = step <= 0 ? 1.0 : (mark - previous.meters) / step;
      close(
        previous.seconds + (p.seconds - previous.seconds) * part.clamp(0, 1),
        mark,
      );
    }
    elevation = p.elevation ?? elevation;
    startElevation ??= elevation;
    if (p.heartRate case final hr? when hr > 0) {
      hrSum += hr;
      hrCount++;
    }
    previous = p;
  }
  if (previous.meters - startMeters >= minRest) {
    close(previous.seconds, previous.meters);
  }
  return out;
}
