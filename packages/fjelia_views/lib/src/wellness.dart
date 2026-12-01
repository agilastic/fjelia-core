import 'package:drift/drift.dart';
import 'package:fjelia_data/database.dart';

import 'health.dart' show DailySeries, HealthMetric;

/// The watch's night readings beyond HRV and resting heart rate, over
/// [days] days: stress, blood oxygen, breathing rate and skin temperature
/// against the usual, as intervals.icu's wellness charts show them.
class WellnessMetrics {
  const WellnessMetrics({
    required this.stress,
    required this.spo2,
    required this.respiration,
    required this.skinTemp,
  });

  /// 0–100.
  final HealthMetric stress;

  /// Percent.
  final HealthMetric spo2;

  /// Breaths per minute.
  final HealthMetric respiration;

  /// °C above or below the usual; may be negative.
  final HealthMetric skinTemp;
}

Future<WellnessMetrics> loadWellnessMetrics(
  AppDatabase db, {
  int days = 90,
  DateTime? now,
}) async {
  final t = now ?? DateTime.now();
  final from = DateTime(t.year, t.month, t.day - days + 1);
  final rows =
      await (db.select(db.hrvRecords)
            ..where((r) => r.date.isBiggerOrEqualValue(from))
            ..orderBy([(r) => OrderingTerm(expression: r.date)]))
          .get();
  DailySeries series(double? Function(HrvRecord) f, {bool signed = false}) {
    final byDay = <DateTime, double>{};
    for (final r in rows) {
      final v = f(r);
      if (v == null || !v.isFinite || (!signed && v <= 0)) continue;
      final d = r.date.toLocal();
      byDay[DateTime(d.year, d.month, d.day)] = v;
    }
    return [for (final k in byDay.keys.toList()..sort()) (k, byDay[k]!)];
  }

  return WellnessMetrics(
    stress: HealthMetric(series((r) => r.stressLevel)),
    spo2: HealthMetric(series((r) => r.spo2)),
    respiration: HealthMetric(series((r) => r.respirationRate)),
    skinTemp: HealthMetric(series((r) => r.skinTempDelta, signed: true)),
  );
}
