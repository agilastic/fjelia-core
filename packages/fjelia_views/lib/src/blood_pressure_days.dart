/// Blood pressure readings of a day as one summary, the same on the phone
/// and the computer: hourly segments, day and night (22–6), averages.
library;

import 'dart:math' as math;

import 'package:fjelia_data/database.dart' show BpMeasurement;
import 'package:fjelia_service_api/fjelia_service_api.dart'
    show BpSegment, DailyBpSummary;

/// Aggregates raw readings into hourly segments and a daily summary.
DailyBpSummary? buildBpSummaryFromRecords(
  DateTime date,
  List<BpMeasurement> readings,
) {
  readings = readings.where((r) => r.systolic > r.diastolic).toList();
  if (readings.isEmpty) return null;
  final byHour = <int, List<BpMeasurement>>{};
  for (final m in readings) {
    byHour.putIfAbsent(m.measuredAt.toLocal().hour, () => []).add(m);
  }
  final segments = byHour.entries.map((e) {
    final list = e.value;
    final sys = list.map((m) => m.systolic);
    final heartRates = list
        .map((m) => m.heartRate)
        .where((hr) => hr > 0)
        .toList();
    final first = list.first.measuredAt.toLocal();
    final night = e.key < 6 || e.key >= 22;
    return BpSegment(
      time: DateTime(first.year, first.month, first.day, e.key),
      systolic: (sys.reduce((a, b) => a + b) / list.length).round(),
      diastolic:
          (list.map((m) => m.diastolic).reduce((a, b) => a + b) / list.length)
              .round(),
      heartRate: heartRates.isEmpty
          ? 0
          : (heartRates.reduce((a, b) => a + b) / heartRates.length).round(),
      maxSystolic: sys.reduce(math.max),
      minSystolic: sys.reduce(math.min),
      count: list.length,
      dayNightTag: night ? 'NIGHT' : 'DAY',
    );
  }).toList()..sort((a, b) => a.time.compareTo(b.time));

  final n = readings.length;
  double avg(int Function(BpMeasurement) f) =>
      readings.map(f).reduce((a, b) => a + b) / n;
  final availableHeartRates = readings
      .map((m) => m.heartRate)
      .where((hr) => hr > 0)
      .toList();
  final sys = readings.map((m) => m.systolic);
  final dia = readings.map((m) => m.diastolic);
  final normal = readings
      .where((m) => m.systolic < 130 && m.diastolic < 85)
      .length;
  return DailyBpSummary(
    date: date,
    avgSystolic: avg((m) => m.systolic),
    avgDiastolic: avg((m) => m.diastolic),
    avgHeartRate: availableHeartRates.isEmpty
        ? 0
        : availableHeartRates.reduce((a, b) => a + b) /
              availableHeartRates.length,
    maxSystolic: sys.reduce(math.max),
    minSystolic: sys.reduce(math.min),
    maxDiastolic: dia.reduce(math.max),
    minDiastolic: dia.reduce(math.min),
    count: n,
    normalBpPercent: normal / n * 100,
    segments: segments,
  );
}
