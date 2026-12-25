import 'dart:convert';
import 'dart:isolate';

import 'package:drift/drift.dart';
import 'package:fjelia_core/services/activity_kind.dart';
import 'package:fjelia_core/services/vo2max_estimate.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_data/series_pack.dart';

export 'package:fjelia_core/services/vo2max_estimate.dart'
    show Vo2Sport, Vo2maxPoint;

/// Worked out on each device from its own copy of the sessions: plain SQL
/// tables, neither synced nor backed up. vo2_sessions keeps what a session's
/// samples gave, so a new resting or maximum heart rate needs no samples.
const _schema = [
  'CREATE TABLE IF NOT EXISTS vo2_sessions ('
      'activity_id TEXT PRIMARY KEY, algorithm INTEGER NOT NULL, '
      'size INTEGER NOT NULL, type TEXT NOT NULL, peak INTEGER, '
      'segments TEXT NOT NULL)',
  'CREATE TABLE IF NOT EXISTS vo2_track ('
      'sport TEXT NOT NULL, at_ms INTEGER NOT NULL, value REAL NOT NULL, '
      'spread REAL NOT NULL, sessions INTEGER NOT NULL, '
      'max_hr INTEGER NOT NULL, PRIMARY KEY (sport, at_ms))',
  // What the stored values were worked out from.
  'CREATE TABLE IF NOT EXISTS vo2_state (basis TEXT NOT NULL)',
];

/// One sport's VO2max as it counts now.
class Vo2maxNow {
  const Vo2maxNow({
    required this.value,
    required this.date,
    this.estimate,
    this.platform,
    this.maxHr,
  });

  /// Fjelia's own estimate once it is established, else the platform's.
  final double value;
  final DateTime date;

  /// Fjelia's estimate; null while [value] is the platform's.
  final Vo2maxPoint? estimate;

  /// What the watch's platform says, for comparison.
  final double? platform;

  /// The maximum heart rate the estimate rests on.
  final int? maxHr;
}

typedef Vo2maxBoth = ({Vo2maxNow? running, Vo2maxNow? cycling});

/// Works the estimates out when something they rest on changed, and says
/// whether it did; for after a sync, never for showing them ([loadVo2max]
/// reads what is stored). Only sessions new or changed since have their
/// samples read, off the calling isolate and a few at a time. [ageEstimate]
/// is the age-predicted maximum heart rate, [weightKg] the weight without a
/// scale.
Future<bool> refreshVo2max(
  AppDatabase db, {
  int? ageEstimate,
  double? weightKg,
  DateTime? now,
}) async {
  for (final statement in _schema) {
    await db.customStatement(statement);
  }
  final clock = now ?? DateTime.now();
  final since = clock.subtract(const Duration(days: 730));
  final basis = await _basis(db, since, ageEstimate, weightKg);
  final before = await db
      .customSelect('SELECT basis FROM vo2_state')
      .getSingleOrNull();
  if (before?.read<String>('basis') == basis) return false;
  final known = {
    for (final r in await db.customSelect('SELECT * FROM vo2_sessions').get())
      r.read<String>('activity_id'): r,
  };
  final t = db.activityRecords;
  final sizes = {
    for (final r
        in await db
            .customSelect(
              'SELECT activity_id, octet_length(metrics_json) AS size '
              'FROM activity_records WHERE start_date >= ? '
              'AND metrics_json IS NOT NULL',
              variables: [Variable.withDateTime(since)],
              readsFrom: {t},
            )
            .get())
      r.read<String>('activity_id'): r.read<int>('size'),
  };
  final activities = [
    for (final a in await db.activitiesWithoutSeries(from: since))
      if (sizes.containsKey(a.activityId) &&
          const {
            ActivityKind.running,
            ActivityKind.cycling,
            ActivityKind.rowing,
          }.contains(activityKind(a.type)))
        a,
  ];
  final missing = [
    for (final a in activities)
      if (known[a.activityId] case final k
          when k == null ||
              k.read<int>('algorithm') != vo2SessionAlgorithm ||
              k.read<int>('size') != sizes[a.activityId] ||
              k.read<String>('type') != a.type)
        a,
  ];
  for (var i = 0; i < missing.length; i += 8) {
    final batch = <(String, String, String)>[];
    for (final a in missing.skip(i).take(8)) {
      final row = await db
          .customSelect(
            'SELECT metrics_json FROM activity_records WHERE activity_id = ?',
            variables: [Variable.withString(a.activityId)],
          )
          .getSingleOrNull();
      batch.add((
        a.activityId,
        a.type,
        row?.readNullable<String>('metrics_json') ?? '',
      ));
    }
    final read = await _read(batch);
    await db.transaction(() async {
      for (final (id, type, peak, segments) in read) {
        await db.customStatement(
          'INSERT OR REPLACE INTO vo2_sessions '
          '(activity_id, algorithm, size, type, peak, segments) '
          'VALUES (?, ?, ?, ?, ?, ?)',
          [id, vo2SessionAlgorithm, sizes[id], type, peak, segments],
        );
      }
    });
  }

  final stored = {
    for (final r
        in await db
            .customSelect(
              'SELECT activity_id, peak, segments FROM vo2_sessions',
            )
            .get())
      r.read<String>('activity_id'): r,
  };
  final sessions = [
    for (final a in activities)
      if (stored[a.activityId] case final r?)
        (
          activity: a,
          peak: r.readNullable<int>('peak'),
          segments: [
            for (final s in jsonDecode(r.read<String>('segments')) as List)
              (
                hr: ((s as List)[0] as num).toDouble(),
                load: (s[1] as num).toDouble(),
              ),
          ],
        ),
  ];
  Iterable<({DateTime day, int peak})> peaks(ActivityKind kind) => [
    for (final s in sessions)
      if (s.peak != null && activityKind(s.activity.type) == kind)
        (day: s.activity.startDate.toLocal(), peak: s.peak!),
  ];
  final max = sportMaxHeartRates(
    running: peaks(ActivityKind.running),
    cycling: peaks(ActivityKind.cycling),
    other: peaks(ActivityKind.rowing),
    ageEstimate: ageEstimate,
  );
  final tracks = <Vo2Sport, List<Vo2maxPoint>>{};
  if (max != null) {
    final rest = [
      for (final r
          in await (db.select(db.hrvRecords)
                ..where((r) => r.restingHeartRate.isNotNull())
                ..orderBy([(r) => OrderingTerm.asc(r.date)]))
              .get())
        if (r.restingHeartRate! >= 30 && r.restingHeartRate! <= 100)
          (r.date, r.restingHeartRate!.toDouble()),
    ];
    final weights = [
      for (final r
          in await (db.select(db.renphoRecords)
                ..where((r) => r.weight.isBiggerThanValue(30))
                ..orderBy([(r) => OrderingTerm.asc(r.measuredAt)]))
              .get())
        (r.measuredAt, r.weight!),
    ];
    for (final sport in Vo2Sport.values) {
      final values = <({DateTime at, double value, int segments})>[];
      for (final s in sessions) {
        if (_sportOf(s.activity.type) != sport) continue;
        final at = s.activity.startDate;
        final resting = _restingAt(rest, at);
        if (resting == null) continue;
        final v = sessionVo2max(
          s.segments,
          sport: sport,
          maxHr: sport == Vo2Sport.running ? max.running : max.cycling,
          restingHr: resting,
          weightKg: _nearest(weights, at) ?? weightKg,
        );
        if (v != null) {
          values.add((at: at, value: v.value, segments: v.segments));
        }
      }
      tracks[sport] = vo2maxTrack(values, maxHrMeasured: max.measured);
    }
  }
  await db.transaction(() async {
    await db.customStatement('DELETE FROM vo2_track');
    await db.customStatement('DELETE FROM vo2_state');
    await db.customStatement('INSERT INTO vo2_state VALUES (?)', [basis]);
    for (final MapEntry(key: sport, value: track) in tracks.entries) {
      for (final p in track) {
        await db.customStatement(
          'INSERT OR REPLACE INTO vo2_track VALUES (?, ?, ?, ?, ?, ?)',
          [
            sport.name,
            p.date.millisecondsSinceEpoch,
            p.value,
            p.spread,
            p.sessions,
            sport == Vo2Sport.running ? max!.running : max!.cycling,
          ],
        );
      }
    }
  });
  return true;
}

/// What the estimates rest on, in short: the sessions with the size of their
/// samples, the resting heart rates and the weights.
Future<String> _basis(
  AppDatabase db,
  DateTime since,
  int? ageEstimate,
  double? weightKg,
) async {
  final row = await db
      .customSelect(
        'SELECT '
        '(SELECT count(*) || \'/\' || total(octet_length(metrics_json)) '
        "|| '/' || total(length(type)) || '/' || total(start_date) "
        'FROM activity_records WHERE start_date >= ?1) AS sessions, '
        "(SELECT count(*) || '/' || total(resting_heart_rate) "
        'FROM hrv_records WHERE resting_heart_rate IS NOT NULL) AS rest, '
        "(SELECT count(*) || '/' || total(weight) FROM renpho_records) "
        'AS weights',
        variables: [Variable.withDateTime(since)],
      )
      .getSingle();
  return [
    vo2SessionAlgorithm,
    row.read<String>('sessions'),
    row.read<String>('rest'),
    row.read<String>('weights'),
    ageEstimate,
    weightKg,
  ].join('|');
}

/// Runs on open, uneven ground cost more than the equation says.
Vo2Sport? _sportOf(String type) => switch (activityKind(type)) {
  ActivityKind.running when !type.contains('trail') => Vo2Sport.running,
  ActivityKind.cycling => Vo2Sport.cycling,
  _ => null,
};

Future<List<(String, String, int?, String)>> _read(
  List<(String, String, String)> batch,
) => Isolate.run(() {
  return [
    for (final (id, type, packed) in batch)
      if (readVo2Session(
            packed.isEmpty ? null : unpackSeries(packed),
            sport: _sportOf(type),
            level: type.contains('treadmill'),
          )
          case final s)
        (
          id,
          type,
          s.peak,
          jsonEncode([
            for (final x in s.segments)
              [
                double.parse(x.hr.toStringAsFixed(1)),
                double.parse(x.load.toStringAsFixed(1)),
              ],
          ]),
        ),
  ];
});

/// The median resting heart rate of the three weeks before [at]; without
/// enough nights then, of the ten nearest.
double? _restingAt(List<(DateTime, double)> nights, DateTime at) {
  final from = at.subtract(const Duration(days: 21));
  var values = [
    for (final (d, v) in nights)
      if (!d.isBefore(from) && !d.isAfter(at)) v,
  ];
  if (values.length < 3) {
    if (nights.length < 3) return null;
    final near = [...nights]
      ..sort(
        (a, b) =>
            a.$1.difference(at).abs().compareTo(b.$1.difference(at).abs()),
      );
    values = [for (final (_, v) in near.take(10)) v];
  }
  values.sort();
  return values[values.length ~/ 2];
}

double? _nearest(List<(DateTime, double)> values, DateTime at) {
  if (values.isEmpty) return null;
  return values
      .reduce(
        (a, b) =>
            a.$1.difference(at).abs() <= b.$1.difference(at).abs() ? a : b,
      )
      .$2;
}

Future<bool> _worked(AppDatabase db) async =>
    (await db
            .customSelect(
              "SELECT 1 FROM sqlite_master WHERE name = 'vo2_track'",
            )
            .get())
        .isNotEmpty;

/// Fjelia's estimate after each session, oldest first, as far as it is
/// established.
Future<List<Vo2maxPoint>> vo2maxHistory(
  AppDatabase db,
  Vo2Sport sport, {
  DateTime? from,
  DateTime? before,
}) async {
  if (!await _worked(db)) return const [];
  return [
    for (final r
        in await db
            .customSelect(
              'SELECT * FROM vo2_track WHERE sport = ? AND at_ms >= ? AND at_ms < ? '
              'AND sessions >= ? ORDER BY at_ms',
              variables: [
                Variable.withString(sport.name),
                Variable.withInt(from?.millisecondsSinceEpoch ?? 0),
                Variable.withInt(before?.millisecondsSinceEpoch ?? 1 << 52),
                Variable.withInt(vo2maxMinSessions),
              ],
            )
            .get())
      Vo2maxPoint(
        date: DateTime.fromMillisecondsSinceEpoch(r.read<int>('at_ms')),
        value: r.read<double>('value'),
        spread: r.read<double>('spread'),
        sessions: r.read<int>('sessions'),
      ),
  ];
}

/// The VO2max that counts on [day] (today), per sport: the one place the
/// app, the coach and the computer take it from.
Future<Vo2maxBoth> loadVo2max(AppDatabase db, {DateTime? day}) async {
  final d = day ?? DateTime.now();
  final end = DateTime(d.year, d.month, d.day + 1);
  final worked = await _worked(db);
  Future<Vo2maxNow?> one(Vo2Sport sport) async {
    final w = db.wellnessRecords;
    final column = sport == Vo2Sport.running ? w.vo2max : w.vo2maxCycling;
    final row =
        await (db.selectOnly(w)
              ..addColumns([column, w.date])
              ..where(
                column.isBiggerThanValue(0) & w.date.isSmallerThanValue(end),
              )
              ..orderBy([OrderingTerm.desc(w.date)])
              ..limit(1))
            .getSingleOrNull();
    final platform = row?.read(column);
    final own = !worked
        ? null
        : await db
              .customSelect(
                'SELECT * FROM vo2_track WHERE sport = ? AND at_ms >= ? '
                'AND at_ms < ? ORDER BY at_ms DESC LIMIT 1',
                variables: [
                  Variable.withString(sport.name),
                  Variable.withInt(
                    end.subtract(vo2maxValidFor).millisecondsSinceEpoch,
                  ),
                  Variable.withInt(end.millisecondsSinceEpoch),
                ],
              )
              .getSingleOrNull();
    if (own != null && own.read<int>('sessions') >= vo2maxMinSessions) {
      final p = Vo2maxPoint(
        date: DateTime.fromMillisecondsSinceEpoch(own.read<int>('at_ms')),
        value: own.read<double>('value'),
        spread: own.read<double>('spread'),
        sessions: own.read<int>('sessions'),
      );
      return Vo2maxNow(
        value: p.value,
        date: p.date,
        estimate: p,
        platform: platform,
        maxHr: own.read<int>('max_hr'),
      );
    }
    if (platform == null) return null;
    return Vo2maxNow(
      value: platform,
      date: row!.read(w.date)!,
      platform: platform,
    );
  }

  return (
    running: await one(Vo2Sport.running),
    cycling: await one(Vo2Sport.cycling),
  );
}
