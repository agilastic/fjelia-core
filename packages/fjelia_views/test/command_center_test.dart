import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  late AppDatabase db;
  final now = DateTime(2026, 11, 25, 9);
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> session(String id, DateTime day, String status) => db
      .into(db.trainingSessions)
      .insert(
        TrainingSessionsCompanion.insert(
          id: id,
          planId: 'p',
          athleteId: 'self',
          sessionDate: day,
          sessionNumber: 1,
          weekNumber: 1,
          sport: 'running',
          sessionType: 'easy',
          phase: 'base',
          primaryZone: 2,
          title: 'Run $id',
          plannedDurationMin: 50,
          plannedTrimp: 50,
          sessionLevel: 2,
          status: Value(status),
        ),
      );

  Set<AttentionKind> kinds(CommandRow r) => {
    for (final a in r.attention) a.kind,
  };

  test('each flag says why', () async {
    await session('a', DateTime(2026, 11, 20), 'planned');
    await session('b', DateTime(2026, 11, 22), 'planned');
    final row = await loadCommandRow(
      db,
      person: 'p1',
      name: 'Mia',
      waiting: 2,
      lastSync: DateTime(2026, 11, 21),
      now: now,
    );
    expect(kinds(row), {
      AttentionKind.missedSessions,
      AttentionKind.quiet,
      AttentionKind.notSynced,
      AttentionKind.waiting,
    });
    final missed = row.attention.firstWhere(
      (a) => a.kind == AttentionKind.missedSessions,
    );
    expect(missed.sessions, ['Run a', 'Run b']);
    expect(
      row.attention.firstWhere((a) => a.kind == AttentionKind.notSynced).days,
      4,
    );
    expect(row.compliance7, 0);
    expect(row.noData, isFalse);
  });

  test('nothing shared yet is no data, not fine', () async {
    final row = await loadCommandRow(null, person: 'p2', name: 'Ben', now: now);
    expect(row.noData, isTrue);
    expect(row.compliance7, isNull);
    expect(row.trend, LoadTrend.unknown);
    expect(kinds(row), {AttentionKind.notSynced});
  });

  test('the coach sets the thresholds and turns flags off', () async {
    await session('a', DateTime(2026, 11, 20), 'planned');
    await session('b', DateTime(2026, 11, 22), 'planned');
    final rules = CommandRules.fromJson(
      const CommandRules(
        missedSessions: 3,
        off: {AttentionKind.quiet},
      ).toJson(),
    );
    final row = await loadCommandRow(
      db,
      person: 'p1',
      name: 'Mia',
      lastSync: now,
      rules: rules,
      now: now,
    );
    expect(kinds(row), isEmpty);
  });

  test('load trend compares the last full week with the three before', () {
    RosterWeek w(double load) => RosterWeek(
      start: DateTime(2026),
      plannedLoad: 0,
      doneLoad: load,
      plannedMinutes: 0,
      doneMinutes: 0,
      plannedSessions: 0,
      completedSessions: 0,
    );
    expect(
      loadTrendOf([w(100), w(100), w(100), w(130), w(0)]),
      LoadTrend.rising,
    );
    expect(
      loadTrendOf([w(100), w(100), w(100), w(105), w(0)]),
      LoadTrend.stable,
    );
    expect(
      loadTrendOf([w(100), w(100), w(100), w(60), w(0)]),
      LoadTrend.falling,
    );
    expect(loadTrendOf([w(0), w(0), w(0), w(0), w(0)]), LoadTrend.unknown);
  });

  test('no data stays last whichever way it is sorted', () async {
    CommandRow row(String name, double? c) => CommandRow(
      person: name,
      name: name,
      summary: null,
      compliance7: c,
      compliance28: null,
      trend: LoadTrend.unknown,
      waiting: 0,
      lastSync: null,
      attention: const [],
    );
    final rows = [row('A', 50), row('B', null), row('C', 90)];
    String names(List<CommandRow> r) => r.map((e) => e.name).join();
    expect(names(sortCommand(rows, CommandSort.compliance)), 'ACB');
    expect(
      names(sortCommand(rows, CommandSort.compliance, descending: true)),
      'CAB',
    );
    expect(names(sortCommand(rows, CommandSort.name, descending: true)), 'CBA');
    expect(commandMatches(rows.first, ' a '), isTrue);
    expect(commandMatches(rows.first, 'x'), isFalse);
  });
}
