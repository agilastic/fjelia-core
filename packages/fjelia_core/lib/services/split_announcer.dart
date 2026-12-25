/// When a running recording has a kilometre time to read aloud.
library;

import '../models/indoor_recording.dart';
import 'activity_splits.dart';

/// A mark just reached: the [split] before it, the whole [seconds] and
/// [meters] up to it.
typedef SplitAnnouncement = ({
  ActivitySplit split,
  double seconds,
  double meters,
});

/// Every kilometre, on a ride every five: more often is only noise there.
int spokenSplitMeters(String activityType) =>
    activityType.contains('cycling') ? 5000 : 1000;

class SplitAnnouncer {
  String? _id;
  int _marks = 0;

  /// The mark reached since the last call. A recording seen for the first
  /// time on its way (restored) says nothing of what lies behind it, and of
  /// several marks at once only the last is told.
  SplitAnnouncement? observe(IndoorCapture capture) {
    final every = spokenSplitMeters(capture.activityType);
    // From the samples, not the distance now: that runs up to a second ahead
    // of them, and the split would be the one before.
    final meters = (capture.samples.lastOrNull?['d'] ?? 0).toDouble();
    final marks = meters ~/ every;
    if (capture.id != _id) {
      _id = capture.id;
      _marks = marks;
      return null;
    }
    if (marks <= _marks) return null;
    _marks = marks;
    final points = splitPointsOfRecording(capture.samples);
    final splits = activitySplits(
      points,
      every: every.toDouble(),
      minRest: double.infinity,
    );
    if (splits.isEmpty) return null;
    return (
      split: splits.last,
      seconds: splits.fold(
        // The clock ran before the first fix gave a distance.
        points.first.seconds,
        (sum, s) => sum + s.seconds,
      ),
      meters: splits.fold(0, (sum, s) => sum + s.meters),
    );
  }
}
