import 'package:fjelia_core/services/compliance.dart';
import 'package:fjelia_core/services/readiness.dart' show ReadinessLevel;
import 'package:fjelia_core/services/training_form.dart' show FormStatus;
import 'package:fjelia_core/utils/days.dart';
import 'package:fjelia_data/database.dart';

import 'activities.dart';
import 'insights.dart';
import 'roster.dart';

/// Why an athlete needs the coach, each with what it rests on, so the
/// Command Center can say why and not only that.
enum AttentionKind {
  /// Sessions missed in the last seven days ([Attention.sessions]).
  missedSessions,

  /// Today's morning check says recover.
  redReadiness,

  /// Form is deep in fatigue.
  veryFatigued,

  /// Nothing recorded for [Attention.days] days.
  quiet,

  /// Nothing came from the athlete's devices for [Attention.days] days.
  notSynced,

  /// A race in [Attention.days] days ([Attention.race]).
  raceSoon,

  /// [Attention.count] messages or comments wait for an answer.
  waiting,
  lowHrv,
  highRestingHr,
  shortSleep,
  fastRamp,
}

class Attention {
  const Attention(
    this.kind, {
    this.sessions = const [],
    this.days,
    this.race,
    this.count,
  });
  final AttentionKind kind;
  final List<String> sessions;
  final int? days, count;
  final String? race;
}

/// When a flag is raised: a coach's own thresholds, kept on their Mac.
class CommandRules {
  const CommandRules({
    this.missedSessions = 2,
    this.quietDays = 4,
    this.notSyncedDays = 3,
    this.raceDays = 7,
    this.off = const {},
  });

  /// Missed sessions in seven days that raise a flag.
  final int missedSessions;
  final int quietDays, notSyncedDays, raceDays;

  /// Flags the coach does not want.
  final Set<AttentionKind> off;

  bool on(AttentionKind k) => !off.contains(k);

  Map<String, Object> toJson() => {
    'missed': missedSessions,
    'quiet': quietDays,
    'sync': notSyncedDays,
    'race': raceDays,
    'off': [for (final k in off) k.name],
  };

  static CommandRules fromJson(Map<String, dynamic> j) {
    int n(String k, int d) => j[k] is int && j[k] > 0 ? j[k] as int : d;
    return CommandRules(
      missedSessions: n('missed', 2),
      quietDays: n('quiet', 4),
      notSyncedDays: n('sync', 3),
      raceDays: n('race', 7),
      off: {
        for (final name in (j['off'] as List?) ?? const [])
          ?AttentionKind.values.where((k) => k.name == name).firstOrNull,
      },
    );
  }
}

/// Done load of the last full week against the three before it.
enum LoadTrend { rising, stable, falling, unknown }

/// One athlete in the Command Center. [summary] is null when nothing of
/// theirs is on this computer yet: shown as "no data", never as fine.
class CommandRow {
  const CommandRow({
    required this.person,
    required this.name,
    required this.summary,
    required this.compliance7,
    required this.compliance28,
    required this.trend,
    required this.waiting,
    required this.lastSync,
    required this.attention,
    this.weeks = const [],
    this.recent = const [],
    this.messageAt,
  });

  final String person, name;
  final AthleteSummary? summary;

  /// Sessions done of those planned, percent; null without a plan.
  final double? compliance7, compliance28;
  final LoadTrend trend;

  /// Messages and comments from this athlete not read yet.
  final int waiting;
  final DateTime? lastSync;
  final List<Attention> attention;
  final List<RosterWeek> weeks;
  final List<ActivityItem> recent;
  final DateTime? messageAt;

  bool get noData => summary == null;
  ReadinessLevel? get readiness => summary?.readiness;

  /// Days to the next race, null without one.
  int? get raceIn => summary?.nextGoal?.daysToGo;
}

/// Expensive per-athlete reads. Reuse these across message, sort and rule
/// changes. The five weeks for the trend are a subset of the load table.
class CommandData {
  const CommandData(this.summary, this.weeks, this.recent);
  final AthleteSummary summary;
  final List<RosterWeek> weeks;
  final List<ActivityItem> recent;
}

Future<CommandData> loadCommandData(
  AppDatabase db,
  String name, {
  DateTime? now,
  bool health = true,
  bool activities = true,
}) async {
  final today = dayOf(now ?? DateTime.now());
  return CommandData(
    await loadAthleteSummary(
      db,
      name,
      now: today,
      includeHealth: health,
      includeTraining: activities,
    ),
    await loadPlannedVsDone(db, now: today),
    await readActivityItems(
      db,
      since: DateTime(today.year, today.month, today.day - 6),
      before: DateTime(today.year, today.month, today.day + 1),
    ),
  );
}

/// The athlete's row, from their database on this computer ([db]; null
/// when they share nothing yet), how many of their messages wait
/// ([waiting]) and when anything last came from them ([lastSync]).
Future<CommandRow> loadCommandRow(
  AppDatabase? db, {
  required String person,
  required String name,
  int waiting = 0,
  DateTime? lastSync,
  CommandRules rules = const CommandRules(),
  DateTime? now,
}) async => commandRowFor(
  db == null ? null : await loadCommandData(db, name, now: now),
  person: person,
  name: name,
  waiting: waiting,
  lastSync: lastSync,
  rules: rules,
  now: now,
);

CommandRow commandRowFor(
  CommandData? data, {
  required String person,
  required String name,
  int waiting = 0,
  DateTime? lastSync,
  DateTime? messageAt,
  CommandRules rules = const CommandRules(),
  DateTime? now,
  bool activities = true,
  bool plan = true,
  bool health = true,
}) {
  final today = dayOf(now ?? DateTime.now());
  final attention = <Attention>[];
  void flag(AttentionKind k, Attention a) {
    if (rules.on(k)) attention.add(a);
  }

  if (waiting > 0) {
    flag(
      AttentionKind.waiting,
      Attention(AttentionKind.waiting, count: waiting),
    );
  }
  final synced = lastSync == null
      ? null
      : today.difference(dayOf(lastSync)).inDays;
  if (synced == null || synced >= rules.notSyncedDays) {
    flag(
      AttentionKind.notSynced,
      Attention(AttentionKind.notSynced, days: synced),
    );
  }
  if (data == null) {
    return CommandRow(
      person: person,
      name: name,
      summary: null,
      messageAt: messageAt,
      compliance7: null,
      compliance28: null,
      trend: LoadTrend.unknown,
      waiting: waiting,
      lastSync: lastSync,
      attention: attention,
    );
  }

  final raw = data.summary;
  final s = activities && plan && health
      ? raw
      : AthleteSummary(
          name: name,
          past: plan && activities ? raw.past : const [],
          ahead: plan && activities ? raw.ahead : const [],
          form: activities ? raw.form : 0,
          formStatus: activities ? raw.formStatus : FormStatus.noHistory,
          alerts: const {},
          health: health ? raw.health : null,
          training: activities ? raw.training : null,
          readiness: health ? raw.readiness : null,
          lastActivity: activities ? raw.lastActivity : null,
          nextGoal: plan ? raw.nextGoal : null,
        );
  final weeks = data.weeks
      .skip(data.weeks.length > 5 ? data.weeks.length - 5 : 0)
      .toList();
  final missed = [for (final d in s.past) ...d.missed];
  if (plan && activities && missed.length >= rules.missedSessions) {
    flag(
      AttentionKind.missedSessions,
      Attention(AttentionKind.missedSessions, sessions: missed),
    );
  }
  if (health && raw.alerts.contains(AthleteAlert.redReadiness)) {
    flag(
      AttentionKind.redReadiness,
      const Attention(AttentionKind.redReadiness),
    );
  }
  if (activities && raw.alerts.contains(AthleteAlert.veryFatigued)) {
    flag(
      AttentionKind.veryFatigued,
      const Attention(AttentionKind.veryFatigued),
    );
  }
  for (final (alert, kind) in [
    if (health) ...[
      (AthleteAlert.lowHrv, AttentionKind.lowHrv),
      (AthleteAlert.highRestingHr, AttentionKind.highRestingHr),
      (AthleteAlert.shortSleep, AttentionKind.shortSleep),
    ],
    if (activities) (AthleteAlert.fastRamp, AttentionKind.fastRamp),
  ]) {
    if (raw.alerts.contains(alert)) flag(kind, Attention(kind));
  }
  final quiet = s.lastActivity == null
      ? null
      : today.difference(dayOf(s.lastActivity!)).inDays;
  if (activities && (quiet == null || quiet >= rules.quietDays)) {
    flag(AttentionKind.quiet, Attention(AttentionKind.quiet, days: quiet));
  }
  final goal = s.nextGoal;
  if (plan &&
      goal != null &&
      goal.daysToGo >= 0 &&
      goal.daysToGo <= rules.raceDays) {
    flag(
      AttentionKind.raceSoon,
      Attention(AttentionKind.raceSoon, days: goal.daysToGo, race: goal.name),
    );
  }

  return CommandRow(
    person: person,
    name: name,
    summary: s,
    weeks: plan && activities ? data.weeks : const [],
    recent: activities ? data.recent : const [],
    messageAt: messageAt,
    compliance7: !plan || !activities
        ? null
        : _done(s.past.expand((d) => d.compliance)),
    // The four weeks before this one, and this one so far.
    compliance28: !plan || !activities
        ? null
        : _ratio(
            weeks.skip(1).fold(0, (n, w) => n + w.completedSessions),
            weeks.skip(1).fold(0, (n, w) => n + w.plannedSessions),
          ),
    trend: activities ? loadTrendOf(weeks) : LoadTrend.unknown,
    waiting: waiting,
    lastSync: lastSync,
    attention: attention,
  );
}

double? _ratio(int done, int planned) =>
    planned == 0 ? null : (done / planned * 100).clamp(0, 100).toDouble();

/// Planned sessions whose day is over, and how many of them were done.
double? _done(Iterable<Compliance> days) {
  var planned = 0, done = 0;
  for (final c in days) {
    switch (c) {
      case Compliance.onTarget || Compliance.partly || Compliance.offPlan:
        planned++;
        done++;
      case Compliance.missed:
        planned++;
      case Compliance.unplanned || Compliance.upcoming:
        break;
    }
  }
  return _ratio(done, planned);
}

/// The last full week's done load against the mean of the three before;
/// [weeks] oldest first, this (unfinished) week last. Within 15 % is
/// stable.
LoadTrend loadTrendOf(List<RosterWeek> weeks) {
  if (weeks.length < 5) return LoadTrend.unknown;
  final last = weeks[weeks.length - 2].doneLoad;
  final before = weeks.sublist(weeks.length - 5, weeks.length - 2);
  final mean = before.fold(0.0, (n, w) => n + w.doneLoad) / before.length;
  if (mean <= 0) return last > 0 ? LoadTrend.rising : LoadTrend.unknown;
  final change = last / mean - 1;
  return change > .15
      ? LoadTrend.rising
      : change < -.15
      ? LoadTrend.falling
      : LoadTrend.stable;
}

enum CommandSort {
  attention,
  name,
  compliance,
  trend,
  recovery,
  race,
  waiting,
  lastSync,
}

/// [rows] in the order of [by]; athletes without the value always last,
/// in either direction, so "no data" never looks best or worst.
List<CommandRow> sortCommand(
  Iterable<CommandRow> rows,
  CommandSort by, {
  bool descending = false,
}) {
  num? key(CommandRow r) => switch (by) {
    CommandSort.attention => r.attention.length,
    CommandSort.name => null,
    CommandSort.compliance => r.compliance7,
    CommandSort.trend => r.trend == LoadTrend.unknown ? null : r.trend.index,
    CommandSort.recovery => r.readiness?.index,
    CommandSort.race => r.raceIn != null && r.raceIn! >= 0 ? r.raceIn : null,
    CommandSort.waiting => r.waiting,
    CommandSort.lastSync => r.lastSync?.millisecondsSinceEpoch,
  };
  final list = rows.toList();
  list.sort((a, b) {
    if (by == CommandSort.name) {
      final c = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      return descending ? -c : c;
    }
    final x = key(a), y = key(b);
    if (x == null || y == null) {
      if (x == y) return a.name.compareTo(b.name);
      return x == null ? 1 : -1;
    }
    final c = descending ? y.compareTo(x) : x.compareTo(y);
    return c != 0 ? c : a.name.compareTo(b.name);
  });
  return list;
}

/// Who needs the coach first: most flags, then the oldest sync.
List<CommandRow> byAttention(Iterable<CommandRow> rows) =>
    sortCommand(rows, CommandSort.attention, descending: true);

/// Whether [row] matches [query] (name or nickname, any part, any case).
bool commandMatches(CommandRow row, String query) {
  final q = query.trim().toLowerCase();
  return q.isEmpty || row.name.toLowerCase().contains(q);
}
