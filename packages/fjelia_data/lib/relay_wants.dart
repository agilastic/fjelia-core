/// Recordings a coach asked for: kept on the coach's device until the ask
/// goes out, and on the athlete's until the recording went back.
library;

import 'package:drift/drift.dart';

import 'database.dart';

const _schema = [
  'CREATE TABLE IF NOT EXISTS relay_wants_out ('
      'athlete TEXT NOT NULL, activity_id TEXT NOT NULL, '
      'PRIMARY KEY (athlete, activity_id))',
  'CREATE TABLE IF NOT EXISTS relay_wants_in ('
      'person TEXT NOT NULL, activity_id TEXT NOT NULL, '
      'PRIMARY KEY (person, activity_id))',
];

extension RelayWants on AppDatabase {
  Future<void> _install() async {
    for (final sql in _schema) {
      await customStatement(sql);
    }
  }

  /// The coach wants [athlete]'s whole recording of [activityId]: it goes
  /// out with the next relay run.
  Future<void> wantRecording(String athlete, String activityId) async {
    await _install();
    await customStatement(
      'INSERT OR IGNORE INTO relay_wants_out VALUES (?, ?)',
      [athlete, activityId],
    );
  }

  /// Asks waiting to go out, by athlete.
  Future<Map<String, List<String>>> wantsOut() async {
    await _install();
    final out = <String, List<String>>{};
    for (final r in await customSelect('SELECT * FROM relay_wants_out').get()) {
      (out[r.read<String>('athlete')] ??= []).add(
        r.read<String>('activity_id'),
      );
    }
    return out;
  }

  Future<void> wantsSent(String athlete, Iterable<String> ids) async {
    await _install();
    for (final id in ids) {
      await customStatement(
        'DELETE FROM relay_wants_out WHERE athlete = ? AND activity_id = ?',
        [athlete, id],
      );
    }
  }

  /// [person] (a coach) asked for these recordings of this athlete.
  Future<void> wantedBy(String person, Iterable<String> ids) async {
    await _install();
    for (final id in ids) {
      await customStatement(
        'INSERT OR IGNORE INTO relay_wants_in VALUES (?, ?)',
        [person, id],
      );
    }
  }

  /// Recordings [person] asked for that have not gone back yet.
  Future<List<String>> wantsIn(String person) async {
    await _install();
    return [
      for (final r in await customSelect(
        'SELECT activity_id FROM relay_wants_in WHERE person = ?',
        variables: [Variable(person)],
      ).get())
        r.read<String>('activity_id'),
    ];
  }

  Future<void> wantsAnswered(String person, Iterable<String> ids) async {
    await _install();
    for (final id in ids) {
      await customStatement(
        'DELETE FROM relay_wants_in WHERE person = ? AND activity_id = ?',
        [person, id],
      );
    }
  }
}
