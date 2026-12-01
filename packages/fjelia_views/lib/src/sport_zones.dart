import 'package:drift/drift.dart';
import 'package:fjelia_core/services/plan_rules.dart'
    show planPaceZones, planPowerZones;
import 'package:fjelia_data/database.dart';

import '../coach/hr_zone_history.dart';

/// One zone: its number and its range in the sport's unit; the top zone's
/// high end is open (null).
typedef ZoneRange = ({int zone, double low, double? high});

/// What one sport is trained with: heart-rate zones (with where they come
/// from and since when), and for rides the power zones from FTP, for runs
/// the pace zones from the threshold pace. Each sport on its own, as
/// intervals.icu keeps them.
class SportZones {
  const SportZones({
    required this.sport,
    this.heartRate = const [],
    this.method,
    this.since,
    this.ownZones = false,
    this.ftp,
    this.power = const [],
    this.thresholdPaceSec,
    this.pace = const [],
  });

  /// running, cycling or swimming.
  final String sport;

  /// bpm.
  final List<ZoneRange> heartRate;

  /// A [ZoneMethod] value.
  final String? method;
  final DateTime? since;

  /// The sport has zones of its own, not ones derived from running.
  final bool ownZones;
  final int? ftp;

  /// Watts.
  final List<ZoneRange> power;

  /// Seconds per kilometre at the threshold.
  final int? thresholdPaceSec;

  /// Seconds per kilometre; lower is faster, so [ZoneRange.low] is the
  /// slower end.
  final List<ZoneRange> pace;
}

/// Zones by sport as they are on [at] (today when null).
Future<List<SportZones>> loadSportZones(AppDatabase db, {DateTime? at}) async {
  final when = at ?? DateTime.now();
  final book = await HrZoneHistory(db).book();
  final t = db.thresholdRecords;
  Future<ThresholdRecord?> latest(
    Expression<bool> Function($ThresholdRecordsTable) has,
  ) =>
      (db.select(t)
            ..where((r) => has(r) & r.date.isSmallerOrEqualValue(when))
            ..orderBy([(r) => OrderingTerm.desc(r.date)])
            ..limit(1))
          .getSingleOrNull();
  final ftp = (await latest((r) => r.ftpWatts.isNotNull()))?.ftpWatts;
  final pace = (await latest((r) => r.lt2PaceSec.isNotNull()))?.lt2PaceSec;
  List<ZoneRange> hr(List<int>? floors) => floors == null || floors.length < 5
      ? const []
      : [
          for (var z = 1; z <= 5; z++)
            (
              zone: z,
              low: floors[z - 1].toDouble(),
              high: z == 5 ? null : floors[z] - 1.0,
            ),
        ];
  SportZones of(String sport) {
    final d = book.definitionAt(sport, when);
    return SportZones(
      sport: sport,
      heartRate: hr(book.at(sport, when)),
      method: d?.method ?? (sport == 'running' ? null : ZoneMethod.derived),
      since: d?.effectiveFrom.toLocal(),
      ownZones: book.hasOwn(sport),
      ftp: sport == 'cycling' ? ftp : null,
      power: sport == 'cycling' && ftp != null && ftp > 0
          ? [
              for (final MapEntry(key: z, value: f) in planPowerZones.entries)
                (
                  zone: z,
                  low: (ftp * f.lo).roundToDouble(),
                  high: z == 5 ? null : (ftp * f.hi).roundToDouble(),
                ),
            ]
          : const [],
      thresholdPaceSec: sport == 'running' ? pace : null,
      pace: sport == 'running' && pace != null && pace > 0
          ? [
              // A fraction of threshold speed is the threshold pace over it.
              for (final MapEntry(key: z, value: f) in planPaceZones.entries)
                (
                  zone: z,
                  low: (pace / f.lo).roundToDouble(),
                  high: z == 5 ? null : (pace / f.hi).roundToDouble(),
                ),
            ]
          : const [],
    );
  }

  return [of('running'), of('cycling'), of('swimming')];
}
