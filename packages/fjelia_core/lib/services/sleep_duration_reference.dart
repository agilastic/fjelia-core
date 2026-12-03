import '../models/health_views.dart';
import '../models/scores.dart';

/// A retrospective comparison duration, not a physiological sleep-need model.
///
/// Policy: use the upper quartile of 28 prior nights after 14 observations,
/// rounded to 15 minutes. A conservative 8 h floor prevents habitual short
/// sleep from redefining sufficient sleep; the 10 h ceiling limits outliers.
/// These are product heuristics, not coefficients validated by Belenky 2003
/// (doi:10.1046/j.1365-2869.2003.00337.x). That study does not justify a linear
/// repayment formula or establish recovery from one longer night.
///
/// No exercise load, HR, HRV, accumulated deficit or nap subtraction is used.
class SleepDurationReference {
  const SleepDurationReference(this.duration, this.source, this.nights);

  final Duration duration;
  final SleepNeedSource source;
  final int nights;

  static const historyDays = 28;
  static const minimumNights = 14;

  static SleepDurationReference estimate({
    required DateTime date,
    Iterable<SleepNightView> history = const [],
    int? deviceNeedSeconds,
  }) {
    if (deviceNeedSeconds != null && deviceNeedSeconds > 0) {
      return SleepDurationReference(
        Duration(seconds: deviceNeedSeconds),
        SleepNeedSource.deviceEstimate,
        0,
      );
    }
    final end = DateTime(date.year, date.month, date.day);
    final start = DateTime(end.year, end.month, end.day - historyDays);
    final byDay = <DateTime, int>{};
    for (final night in history) {
      final d = DateTime(night.date.year, night.date.month, night.date.day);
      // Only primary-night-sized recordings; unknown/partial data are not zero sleep.
      final seconds = night.totalSleepSeconds;
      if (d.isBefore(start) ||
          !d.isBefore(end) ||
          seconds < 3 * 3600 ||
          seconds > 14 * 3600) {
        continue;
      }
      // Duplicated sources for a date never count as additional nights.
      if (seconds > (byDay[d] ?? 0)) byDay[d] = seconds;
    }
    final sorted = byDay.values.toList()..sort();
    if (sorted.length >= minimumNights) {
      // Nearest-rank upper quartile. One unusually long night cannot drive it.
      final seconds = sorted[(sorted.length * .75).ceil() - 1];
      if (seconds >= 8 * 3600) {
        final minutes = ((seconds / 60 / 15).round() * 15).clamp(480, 600);
        return SleepDurationReference(
          Duration(minutes: minutes),
          SleepNeedSource.historyReference,
          sorted.length,
        );
      }
    }
    return SleepDurationReference(
      const Duration(hours: 8),
      SleepNeedSource.defaultReference,
      sorted.length,
    );
  }
}
