/// What a coach changed in this athlete's plan, so the athlete sees it
/// instead of finding the calendar different. Kept on this device only
/// (not synced): read from the coach's changes before they apply.
library;

import 'package:drift/drift.dart';
import 'package:fjelia_core/services/sync/sync_change.dart';

import 'database.dart';

enum PlanNewsKind { added, moved, changed, removed }

/// One change to one session: [from] its day before (moved, removed),
/// [to] its day after (added, moved, changed).
class PlanNews {
  const PlanNews({
    required this.id,
    required this.coach,
    required this.at,
    required this.kind,
    required this.title,
    this.from,
    this.to,
  });

  final int id;

  /// The coach's person id.
  final String coach;
  final DateTime at;
  final PlanNewsKind kind;
  final String title;
  final DateTime? from, to;
}

const _schema =
    'CREATE TABLE IF NOT EXISTS coach_plan_news ('
    'id INTEGER PRIMARY KEY AUTOINCREMENT, '
    'coach TEXT NOT NULL, '
    'session_id TEXT NOT NULL, '
    'at_ms INTEGER NOT NULL, '
    'kind TEXT NOT NULL, '
    'title TEXT NOT NULL, '
    'from_s INTEGER, '
    'to_s INTEGER, '
    'seen INTEGER NOT NULL DEFAULT 0)';

/// A session day as the change log carries it: drift's seconds, or text.
DateTime? _day(Object? v) => switch (v) {
  final int s => DateTime.fromMillisecondsSinceEpoch(s * 1000),
  final String t => DateTime.tryParse(t),
  _ => null,
};

DateTime? _dayOnly(DateTime? d) =>
    d == null ? null : DateTime(d.year, d.month, d.day);

extension PlanNewsStore on AppDatabase {
  Future<void> installPlanNews() => customStatement(_schema);

  /// Notes what [changes] from [coach] are about to do to the plan's
  /// sessions; call before they apply. A newer note on the same session
  /// replaces an unseen older one. Returns how many it noted.
  Future<int> notePlanChanges(
    String coach,
    Iterable<SyncChange> changes, {
    DateTime? now,
  }) async {
    await installPlanNews();
    final at = (now ?? DateTime.now()).millisecondsSinceEpoch;
    var noted = 0;
    for (final c in changes) {
      if (c.table != 'training_sessions' || c.key.isEmpty) continue;
      final id = '${c.key.first}';
      final before = await customSelect(
        'SELECT session_date, title, status, planned_duration_min, '
        'session_type FROM training_sessions WHERE id = ?',
        variables: [Variable(id)],
      ).getSingleOrNull();
      final after = c.row;
      final was = before == null
          ? null
          : _dayOnly(_day(before.data['session_date']));
      final will = _dayOnly(_day(after?['session_date']));
      final title =
          (after?['title'] as String?) ??
          (before?.data['title'] as String?) ??
          '';
      final skipped = after?['status'] == 'skipped';
      final PlanNewsKind? kind;
      if (c.op == SyncOp.delete || skipped) {
        kind = before == null || before.data['status'] == 'skipped'
            ? null
            : PlanNewsKind.removed;
      } else if (before == null) {
        kind = PlanNewsKind.added;
      } else if (was != will) {
        kind = PlanNewsKind.moved;
      } else if (before.data['title'] != after?['title'] ||
          before.data['planned_duration_min'] !=
              after?['planned_duration_min'] ||
          before.data['session_type'] != after?['session_type']) {
        kind = PlanNewsKind.changed;
      } else {
        kind = null; // the same session again, or only its state
      }
      if (kind == null || title.isEmpty) continue;
      await transaction(() async {
        await customStatement(
          'DELETE FROM coach_plan_news WHERE session_id = ? AND seen = 0',
          [id],
        );
        await customStatement(
          'INSERT INTO coach_plan_news '
          '(coach, session_id, at_ms, kind, title, from_s, to_s) '
          'VALUES (?, ?, ?, ?, ?, ?, ?)',
          [
            coach,
            id,
            at,
            kind!.name,
            title,
            if (kind == PlanNewsKind.added) null else _seconds(was),
            if (kind == PlanNewsKind.removed) null else _seconds(will),
          ],
        );
      });
      noted++;
    }
    return noted;
  }

  /// What coaches changed that the athlete has not seen, oldest first.
  Future<List<PlanNews>> unseenPlanNews() async {
    await installPlanNews();
    final rows = await customSelect(
      'SELECT * FROM coach_plan_news WHERE seen = 0 ORDER BY at_ms, id',
    ).get();
    return [
      for (final r in rows)
        PlanNews(
          id: r.read<int>('id'),
          coach: r.read<String>('coach'),
          at: DateTime.fromMillisecondsSinceEpoch(r.read<int>('at_ms')),
          kind: PlanNewsKind.values.byName(r.read<String>('kind')),
          title: r.read<String>('title'),
          from: _fromSeconds(r.readNullable<int>('from_s')),
          to: _fromSeconds(r.readNullable<int>('to_s')),
        ),
    ];
  }

  /// The athlete has seen what [coach] changed (every coach: null).
  Future<void> markPlanNewsSeen({String? coach}) async {
    await installPlanNews();
    await customStatement(
      coach == null
          ? 'UPDATE coach_plan_news SET seen = 1'
          : 'UPDATE coach_plan_news SET seen = 1 WHERE coach = ?',
      [?coach],
    );
  }
}

int? _seconds(DateTime? d) =>
    d == null ? null : d.millisecondsSinceEpoch ~/ 1000;

DateTime? _fromSeconds(int? s) =>
    s == null ? null : DateTime.fromMillisecondsSinceEpoch(s * 1000);
