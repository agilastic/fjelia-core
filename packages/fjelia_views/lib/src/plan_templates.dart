import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:fjelia_core/utils/days.dart';
import 'package:fjelia_data/database.dart';

import 'plan_edits.dart';

/// A block of weeks a coach keeps to plan again: its sessions by day from
/// the block's first day, for any athlete or group from any start.
class PlanTemplate {
  const PlanTemplate({
    required this.id,
    required this.name,
    required this.weeks,
    required this.sessions,
  });
  final String id, name;
  final int weeks;

  /// How many sessions it plans.
  final int sessions;
}

const _schema =
    'CREATE TABLE IF NOT EXISTS plan_templates ('
    'id TEXT PRIMARY KEY, '
    'name TEXT NOT NULL, '
    'weeks INTEGER NOT NULL, '
    'created_ms INTEGER NOT NULL, '
    'sessions TEXT NOT NULL)';

/// Plan templates, kept in the coach's own database (not an athlete's).
extension PlanTemplates on AppDatabase {
  Future<void> _install() => customStatement(_schema);

  /// Keeps the [weeks] weeks of [source]'s plan from [start] as [name].
  /// Returns its id, or null when those weeks plan nothing.
  Future<String?> savePlanTemplate(
    AppDatabase source, {
    required String name,
    required DateTime start,
    required int weeks,
  }) async {
    await _install();
    final first = dayOf(start);
    final end = DateTime(first.year, first.month, first.day + 7 * weeks);
    final rows =
        await (source.select(source.trainingSessions)
              ..where(
                (t) =>
                    t.athleteId.equals('self') &
                    t.sessionDate.isBiggerOrEqualValue(first) &
                    t.sessionDate.isSmallerThanValue(end) &
                    t.status.isIn(const ['planned', 'adapted', 'completed']),
              )
              ..orderBy([(t) => OrderingTerm(expression: t.sessionDate)]))
            .get();
    if (rows.isEmpty) return null;
    final id = 'tpl-${DateTime.now().microsecondsSinceEpoch}';
    await customStatement(
      'INSERT INTO plan_templates (id, name, weeks, created_ms, sessions) '
      'VALUES (?, ?, ?, ?, ?)',
      [
        id,
        name.trim(),
        weeks,
        DateTime.now().millisecondsSinceEpoch,
        jsonEncode([
          for (final s in rows)
            {'day': _daysBetween(first, s.sessionDate), 'session': s.toJson()},
        ]),
      ],
    );
    return id;
  }

  Future<List<PlanTemplate>> planTemplates() async {
    await _install();
    return [
      for (final r in await customSelect(
        'SELECT id, name, weeks, sessions FROM plan_templates ORDER BY name',
      ).get())
        PlanTemplate(
          id: r.read<String>('id'),
          name: r.read<String>('name'),
          weeks: r.read<int>('weeks'),
          sessions: (jsonDecode(r.read<String>('sessions')) as List).length,
        ),
    ];
  }

  Future<void> deletePlanTemplate(String id) async {
    await _install();
    await customStatement('DELETE FROM plan_templates WHERE id = ?', [id]);
  }

  /// Plans the template [id] into [target] from [start] (its first day
  /// lands there). Days that cannot take a session are left out, the rest
  /// still plan. Returns how many were planned.
  Future<int> applyPlanTemplate(
    String id,
    AppDatabase target, {
    required DateTime start,
  }) async {
    await _install();
    final row = await customSelect(
      'SELECT sessions FROM plan_templates WHERE id = ?',
      variables: [Variable(id)],
    ).getSingleOrNull();
    if (row == null) return 0;
    final first = dayOf(start);
    final edits = PlanEdits(target);
    var planned = 0;
    for (final e in jsonDecode(row.read<String>('sessions')) as List) {
      final session = TrainingSession.fromJson(
        (e['session'] as Map).cast<String, dynamic>(),
      );
      try {
        await edits.copyFrom(
          this,
          session,
          DateTime(first.year, first.month, first.day + (e['day'] as int)),
        );
        planned++;
      } on PlanEditRefused {
        // That day cannot take it (an absence, a race): the rest still plan.
      }
    }
    return planned;
  }
}

int _daysBetween(DateTime from, DateTime to) {
  final a = DateTime.utc(from.year, from.month, from.day);
  final t = to.toLocal();
  return DateTime.utc(t.year, t.month, t.day).difference(a).inDays;
}
