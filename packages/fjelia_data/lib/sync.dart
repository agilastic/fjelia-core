/// The change log that lets an athlete's devices sync.
///
/// Triggers on every synced table (see `fjelia_core`'s `syncTables`) record
/// the newest change of each record in `sync_changes`. A peer asks for
/// everything after the last `seq` it has; the first sync starts at 0, which
/// returns every record because opening the log once records them all.
///
/// The log's tables are plain SQL, not Drift tables: they belong to the
/// device, so backups neither carry nor restore them. A restore rewrites the
/// data tables through the triggers, which is exactly the change peers need.
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart';
import 'package:fjelia_core/services/sync/sync_change.dart';
import 'package:fjelia_core/services/sync/sync_tables.dart';

import 'database.dart';
import 'sync_debug.dart';

/// SQL for a random version 4 UUID, evaluated per row.
const uuidSql =
    "lower(hex(randomblob(4)))||'-'||lower(hex(randomblob(2)))||'-4'||"
    "substr(lower(hex(randomblob(2))),2)||'-'||"
    "substr('89ab',abs(random())%4+1,1)||"
    "substr(lower(hex(randomblob(2))),2)||'-'||lower(hex(randomblob(6)))";

const _nowMs = "CAST((julianday('now') - 2440587.5) * 86400000 AS INTEGER)";

const _schema = [
  // seq grows with every change; REPLACE on (record_table, record_key)
  // moves a record to the end instead of keeping its history.
  'CREATE TABLE IF NOT EXISTS sync_changes ('
      'seq INTEGER PRIMARY KEY AUTOINCREMENT, '
      'record_table TEXT NOT NULL, record_key TEXT NOT NULL, '
      'op TEXT NOT NULL, category TEXT NOT NULL, athlete_id TEXT NOT NULL, '
      'origin_device TEXT, changed_at_ms INTEGER NOT NULL, '
      'UNIQUE (record_table, record_key))',
  'CREATE TABLE IF NOT EXISTS sync_row_ids ('
      'record_table TEXT NOT NULL, row_id INTEGER NOT NULL, '
      'sync_id TEXT NOT NULL, PRIMARY KEY (record_table, row_id), '
      'UNIQUE (record_table, sync_id))',
  // One row. `applying` silences the triggers while received changes are
  // written; it lives in the same transaction, so a crash cannot leave it on.
  'CREATE TABLE IF NOT EXISTS sync_state ('
      'id INTEGER PRIMARY KEY CHECK (id = 1), athlete_id TEXT NOT NULL, '
      'log_epoch TEXT NOT NULL, applying INTEGER NOT NULL DEFAULT 0)',
  // Paired devices: whose certificate to trust and how far each one's log
  // has been received.
  // Content sent only on request that this device asked for, by kind
  // (`ecg`: a recording id). Kept here, never synced.
  'CREATE TABLE IF NOT EXISTS sync_wanted ('
      'kind TEXT NOT NULL, id TEXT NOT NULL, asked_at_ms INTEGER NOT NULL, '
      'PRIMARY KEY (kind, id))',
  'CREATE TABLE IF NOT EXISTS sync_peers ('
      'device_id TEXT PRIMARY KEY, name TEXT NOT NULL, '
      'certificate_sha256 TEXT NOT NULL, paired_at_ms INTEGER NOT NULL, '
      'categories TEXT NOT NULL, peer_log_epoch TEXT, '
      'received_seq INTEGER NOT NULL DEFAULT 0)',
  // Coach ↔ athlete links by person id, kept as the signed records
  // (fjelia_sync `CoachLink`) and checked again when read; the columns
  // beside them are for finding them.
  'CREATE TABLE IF NOT EXISTS sync_links ('
      'link_id TEXT PRIMARY KEY, coach TEXT NOT NULL, athlete TEXT NOT NULL, '
      'since TEXT NOT NULL, scopes TEXT NOT NULL, ended TEXT, '
      'agreement TEXT NOT NULL, sharing TEXT, end_record TEXT)',
  // Invitations this device made for a link from afar, and the first
  // answer each got: the athlete's signed proposal and device list, until
  // the coach accepts or declines it.
  'CREATE TABLE IF NOT EXISTS sync_invites ('
      'token TEXT PRIMARY KEY, made_ms INTEGER NOT NULL, athlete TEXT, '
      'name TEXT, proposal TEXT, list TEXT, answered_ms INTEGER, '
      'done INTEGER NOT NULL DEFAULT 0)',
  // Link records waiting to go through the relay to the people named.
  'CREATE TABLE IF NOT EXISTS sync_link_outbox ('
      'id INTEGER PRIMARY KEY AUTOINCREMENT, people TEXT NOT NULL, '
      'payload TEXT NOT NULL)',
  // How far this database's log went to each linked person through the
  // relay, and when something last came from them that way.
  'CREATE TABLE IF NOT EXISTS sync_relay_cursors ('
      'person TEXT PRIMARY KEY, epoch TEXT, seq INTEGER NOT NULL DEFAULT 0, '
      'sent_ms INTEGER, received_ms INTEGER)',
  // Briefly a trigger did what _queueWatchCleanup does; it stood in the way
  // of migrations that rebuild workout_deliveries.
  'DROP TRIGGER IF EXISTS trg_synced_session_deleted_cleanup',
];

/// Columns added to the log's tables after they first shipped.
const _addedColumns = [
  ('sync_peers', 'secret_sha256', 'TEXT'),
  ('sync_peers', 'address', 'TEXT'),
  ('sync_peers', 'role', "TEXT NOT NULL DEFAULT 'self'"),
  ('sync_peers', 'last_synced_ms', 'INTEGER'),
  ('sync_peers', 'pro_pass', 'TEXT'),
  ('sync_peers', 'person_id', 'TEXT'),
  ('sync_peers', 'sent_epoch', 'TEXT'),
  ('sync_peers', 'sent_seq', 'INTEGER'),
];

/// Whose device a peer is: the athlete's own, or (on a coach's computer)
/// an athlete the coach looks after.
enum PeerRole { self, athlete }

/// A device paired with this one.
class SyncPeer {
  const SyncPeer({
    required this.deviceId,
    required this.name,
    required this.fingerprint,
    required this.pairedAt,
    required this.categories,
    this.secretHash,
    this.address,
    this.peerLogEpoch,
    this.receivedSeq = 0,
    this.role = PeerRole.self,
    this.lastSynced,
    this.proPass,
    this.person,
  });

  final PeerRole role;

  /// The person whose device this is, once the two have met
  /// (fjelia_sync `PersonSide`).
  final String? person;

  /// The FjeliaPro pass the peer last handed over, unchecked: check it with
  /// `verifyProPass` (fjelia_sync) before relying on it.
  final String? proPass;

  /// When a sync with it last finished.
  final DateTime? lastSynced;

  final String deviceId;
  final String name;

  /// SHA-256 of the peer's certificate, lowercase hex.
  final String fingerprint;
  final DateTime pairedAt;

  /// What the peer may receive from this device.
  final Set<SyncCategory> categories;

  /// SHA-256 of the secret this device issued to the peer, which the peer
  /// presents with every request. Null on the side that holds the secret.
  final String? secretHash;

  /// Where the peer was last reached, `host:port`.
  final String? address;

  /// The peer's log epoch and the last `seq` of it this device has.
  final String? peerLogEpoch;
  final int receivedSeq;
}

/// A coach ↔ athlete link as kept: the signed records as JSON text, and
/// what they say, for finding links without checking every signature. Only
/// fjelia_sync's `CoachLink` makes these and trusts them, after checking.
class StoredLink {
  const StoredLink({
    required this.id,
    required this.coach,
    required this.athlete,
    required this.since,
    required this.scopes,
    required this.agreement,
    this.ended,
    this.sharing,
    this.end,
  });

  final String id;

  /// Person ids.
  final String coach, athlete;
  final String since;
  final Set<SyncCategory> scopes;
  final String? ended;
  final String agreement;
  final String? sharing, end;

  bool get active => ended == null;
}

/// An invitation this device made, with its answer once one came.
class StoredInvite {
  const StoredInvite({
    required this.token,
    required this.made,
    this.athlete,
    this.name,
    this.proposal,
    this.list,
    this.answered,
    this.done = false,
  });

  final String token;
  final DateTime made;

  /// The person who answered, the name they gave, their signed proposal and
  /// device list (JSON text).
  final String? athlete, name, proposal, list;
  final DateTime? answered;

  /// Accepted or declined.
  final bool done;
}

/// The identity of [t]'s row, as SQL over the row alias [r] (NEW, OLD or the
/// table itself).
String _keySql(SyncTable t, String r) => t.hasSyncId
    ? "json_array((SELECT sync_id FROM sync_row_ids "
          "WHERE record_table = '${t.name}' AND row_id = $r.${t.rowId}))"
    : 'json_array(${[for (final c in t.key) '$r.$c'].join(', ')})';

/// Records [op] of the row [r] of [t] in the log, unless changes are being
/// applied. The record's earlier entry is deleted first: inside a trigger
/// an `OR REPLACE` gives way to the conflict rule of the statement that
/// fired it, such as an upsert's.
String _logSql(SyncTable t, String r, SyncOp op, {String where = ''}) =>
    "DELETE FROM sync_changes WHERE record_table = '${t.name}' "
    'AND record_key = ${_keySql(t, r)} '
    'AND (SELECT applying FROM sync_state) = 0$where; '
    'INSERT INTO sync_changes (record_table, record_key, op, '
    'category, athlete_id, origin_device, changed_at_ms) '
    "SELECT '${t.name}', ${_keySql(t, r)}, '${op.name}', "
    "'${t.category.name}', athlete_id, NULL, $_nowMs FROM sync_state "
    'WHERE applying = 0$where';

String _mapIdSql(SyncTable t, String r) =>
    'INSERT INTO sync_row_ids (record_table, row_id, sync_id) '
    "SELECT '${t.name}', $r.${t.rowId}, $uuidSql FROM sync_state "
    'WHERE applying = 0 AND NOT EXISTS (SELECT 1 FROM sync_row_ids '
    "WHERE record_table = '${t.name}' AND row_id = $r.${t.rowId})";

/// The triggers of [t] by name.
Map<String, String> _triggers(SyncTable t) {
  final n = t.name;
  final keyChanged = ' AND ${_keySql(t, 'OLD')} IS NOT ${_keySql(t, 'NEW')}';
  return {
    'sync_${n}_insert':
        'CREATE TRIGGER sync_${n}_insert AFTER INSERT ON $n BEGIN '
        '${t.hasSyncId ? '${_mapIdSql(t, 'NEW')}; ' : ''}'
        '${_logSql(t, 'NEW', SyncOp.upsert)}; END',
    'sync_${n}_update':
        'CREATE TRIGGER sync_${n}_update AFTER UPDATE ON $n BEGIN '
        '${t.hasSyncId ? '${_mapIdSql(t, 'NEW')}; ' : ''}'
        '${_logSql(t, 'OLD', SyncOp.delete, where: keyChanged)}; '
        '${_logSql(t, 'NEW', SyncOp.upsert)}; END',
    'sync_${n}_delete':
        'CREATE TRIGGER sync_${n}_delete AFTER DELETE ON $n BEGIN '
        '${_logSql(t, 'OLD', SyncOp.delete)}; '
        '${t.hasSyncId ? "DELETE FROM sync_row_ids WHERE record_table = '$n' "
                  'AND row_id = OLD.${t.rowId} AND '
                  '(SELECT applying FROM sync_state) = 0; ' : ''}'
        'END',
  };
}

extension SyncStore on AppDatabase {
  /// Creates the log and brings its triggers up to date. On the first open
  /// it also gives this database's data an athlete id and records every
  /// existing row, so a new peer receives everything. Safe to repeat.
  Future<void> installSync() async {
    for (final sql in _schema) {
      await customStatement(sql);
    }
    for (final (table, column, type) in _addedColumns) {
      final has = await customSelect(
        'SELECT 1 FROM pragma_table_info(?) WHERE name = ?',
        variables: [Variable(table), Variable(column)],
      ).getSingleOrNull();
      if (has == null) {
        await customStatement('ALTER TABLE $table ADD COLUMN $column $type');
      }
    }
    final existing = {
      for (final r in await customSelect(
        "SELECT name, sql FROM sqlite_master WHERE type = 'trigger' "
        "AND name LIKE 'sync\\_%' ESCAPE '\\'",
      ).get())
        r.read<String>('name'): r.read<String>('sql'),
    };
    final wanted = {for (final t in syncTables) ..._triggers(t)};
    for (final name in existing.keys) {
      if (existing[name] != wanted[name]) {
        await customStatement('DROP TRIGGER $name');
      }
    }
    for (final MapEntry(:key, :value) in wanted.entries) {
      if (existing[key] != value) await customStatement(value);
    }
    final started = await customSelect(
      'SELECT 1 FROM sync_state',
    ).getSingleOrNull();
    if (started == null) {
      await transaction(() async {
        await customStatement(
          'INSERT INTO sync_state (id, athlete_id, log_epoch) '
          'VALUES (1, $uuidSql, $uuidSql)',
        );
        for (final t in syncTables) {
          if (t.hasSyncId) {
            await customStatement(
              'INSERT OR IGNORE INTO sync_row_ids '
              "SELECT '${t.name}', ${t.rowId}, $uuidSql FROM ${t.name}",
            );
          }
          await customStatement(
            'INSERT OR IGNORE INTO sync_changes (record_table, record_key, '
            'op, category, athlete_id, origin_device, changed_at_ms) '
            "SELECT '${t.name}', ${_keySql(t, t.name)}, 'upsert', "
            "'${t.category.name}', (SELECT athlete_id FROM sync_state), "
            'NULL, $_nowMs FROM ${t.name}',
          );
        }
      });
    }
  }

  /// The athlete whose data this database holds.
  Future<String> syncAthleteId() async => (await customSelect(
    'SELECT athlete_id FROM sync_state',
  ).getSingle()).read<String>('athlete_id');

  /// Identifies this log. A peer that kept a `seq` from another epoch starts
  /// again at 0.
  Future<String> syncLogEpoch() async => (await customSelect(
    'SELECT log_epoch FROM sync_state',
  ).getSingle()).read<String>('log_epoch');

  /// The newest `seq` in the log, 0 when it is empty.
  Future<int> syncHeadSeq() async => (await customSelect(
    'SELECT COALESCE(MAX(seq), 0) AS s FROM sync_changes',
  ).getSingle()).read<int>('s');

  /// Paired devices, oldest pairing first.
  Future<List<SyncPeer>> syncPeers() async => [
    for (final r in await customSelect(
      'SELECT * FROM sync_peers ORDER BY paired_at_ms',
    ).get())
      _peer(r),
  ];

  Future<SyncPeer?> syncPeer(String deviceId) async {
    final r = await customSelect(
      'SELECT * FROM sync_peers WHERE device_id = ?',
      variables: [Variable(deviceId)],
    ).getSingleOrNull();
    return r == null ? null : _peer(r);
  }

  /// Adds [peer], or replaces an earlier pairing with the same device, which
  /// then starts again from the beginning of its log.
  Future<void> saveSyncPeer(SyncPeer peer) => customStatement(
    'INSERT OR REPLACE INTO sync_peers (device_id, name, certificate_sha256, '
    'paired_at_ms, categories, peer_log_epoch, received_seq, secret_sha256, '
    'address, role, person_id) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
    [
      peer.deviceId,
      peer.name,
      peer.fingerprint,
      peer.pairedAt.millisecondsSinceEpoch,
      peer.categories.map((c) => c.name).join(','),
      peer.peerLogEpoch,
      peer.receivedSeq,
      peer.secretHash,
      peer.address,
      peer.role.name,
      peer.person,
    ],
  );

  Future<void> setSyncPeerPerson(String deviceId, String person) =>
      customStatement(
        'UPDATE sync_peers SET person_id = ? WHERE device_id = ?',
        [person, deviceId],
      );

  /// Records that the peer's log [epoch] has been received up to [seq].
  Future<void> setSyncPeerCursor(String deviceId, String epoch, int seq) =>
      customStatement(
        'UPDATE sync_peers SET peer_log_epoch = ?, received_seq = ? '
        'WHERE device_id = ?',
        [epoch, seq, deviceId],
      );

  /// Records that this log, in [epoch], went to the peer up to [seq]: what
  /// [forgetDeliveredDeletions] waits for.
  Future<void> setSyncPeerSent(String deviceId, String epoch, int seq) =>
      customStatement(
        'UPDATE sync_peers SET sent_epoch = ?, sent_seq = ? '
        'WHERE device_id = ?',
        [epoch, seq, deviceId],
      );

  /// Forgets the deletions in the log that every device this one sends to
  /// has: each paired device nearby and each person through the relay.
  /// One not heard of for [quiet] does not hold them back: should it come
  /// back, deletions from before then are missing there. Returns how many
  /// went.
  Future<int> forgetDeliveredDeletions({
    Duration quiet = const Duration(days: 90),
    DateTime? now,
  }) async {
    final epoch = await syncLogEpoch();
    final since = (now ?? DateTime.now())
        .subtract(quiet)
        .millisecondsSinceEpoch;
    final reached = [
      for (final r in await customSelect(
        'SELECT sent_epoch, sent_seq FROM sync_peers '
        'WHERE COALESCE(last_synced_ms, paired_at_ms) >= ?',
        variables: [Variable.withInt(since)],
      ).get())
        r.readNullable<String>('sent_epoch') == epoch
            ? r.readNullable<int>('sent_seq') ?? 0
            : 0,
      for (final r in await customSelect(
        'SELECT epoch, seq FROM sync_relay_cursors WHERE sent_ms >= ?',
        variables: [Variable.withInt(since)],
      ).get())
        r.readNullable<String>('epoch') == epoch ? r.read<int>('seq') : 0,
    ];
    if (reached.isEmpty) return 0;
    final upTo = reached.reduce((a, b) => a < b ? a : b);
    if (upTo <= 0) return 0;
    return customUpdate(
      "DELETE FROM sync_changes WHERE op = 'delete' AND seq <= ?",
      variables: [Variable.withInt(upTo)],
      updateKind: UpdateKind.delete,
    );
  }

  Future<void> setSyncPeerAddress(String deviceId, String address) =>
      customStatement('UPDATE sync_peers SET address = ? WHERE device_id = ?', [
        address,
        deviceId,
      ]);

  Future<void> setSyncPeerProPass(String deviceId, String? pass) =>
      customStatement(
        'UPDATE sync_peers SET pro_pass = ? WHERE device_id = ?',
        [pass, deviceId],
      );

  Future<void> setSyncPeerSynced(String deviceId, DateTime at) =>
      customStatement(
        'UPDATE sync_peers SET last_synced_ms = ? WHERE device_id = ?',
        [at.millisecondsSinceEpoch, deviceId],
      );

  /// How many changes after [afterSeq] a peer would get, as for
  /// [syncChangesSince].
  ///
  /// [withDeletes] false leaves deletions out: a device that has nothing
  /// from this one yet has nothing to delete.
  Future<int> syncPendingCount(
    int afterSeq, {
    Set<SyncCategory> categories = const {...SyncCategory.values},
    String? exceptOrigin,
    Set<String> exceptOrigins = const {},
    bool withDeletes = true,
  }) async {
    final tables = [
      for (final t in syncTables)
        if (categories.contains(t.category) && !t.onRequest) "'${t.name}'",
    ];
    if (tables.isEmpty) return 0;
    final except = {?exceptOrigin, ...exceptOrigins}.toList();
    return (await customSelect(
      'SELECT COUNT(*) AS n FROM sync_changes WHERE seq > ? '
      'AND record_table IN (${tables.join(', ')})'
      "${withDeletes ? '' : " AND op != 'delete'"}"
      '${except.isEmpty ? '' : ' AND (origin_device IS NULL OR origin_device NOT IN (${List.filled(except.length, '?').join(', ')}))'}',
      variables: [
        Variable.withInt(afterSeq),
        for (final o in except) Variable.withString(o),
      ],
    ).getSingle()).read<int>('n');
  }

  /// The current state of the records of [table] whose first key column is
  /// one of [firsts], such as the waveform chunks of some ECG recordings:
  /// content sent only when asked for.
  Future<List<SyncChange>> syncChangesFor(String table, List<Object> firsts) =>
      transaction(() async {
        final t = syncTableNamed(table);
        if (t == null || t.hasSyncId || firsts.isEmpty) return const [];
        final marks = List.filled(firsts.length, '?').join(', ');
        final rows = await customSelect(
          'SELECT * FROM sync_changes WHERE record_table = ? '
          "AND json_extract(record_key, '\$[0]') IN ($marks) ORDER BY seq",
          variables: [Variable(table), for (final f in firsts) Variable(f)],
        ).get();
        return [
          for (final r in rows)
            SyncChange(
              seq: r.read<int>('seq'),
              table: table,
              key: List<Object?>.from(
                jsonDecode(r.read<String>('record_key')) as List,
              ),
              op: SyncOp.values.byName(r.read<String>('op')),
              category: t.category,
              athleteId: r.read<String>('athlete_id'),
              changedAt: DateTime.fromMillisecondsSinceEpoch(
                r.read<int>('changed_at_ms'),
              ),
              originDevice: r.readNullable<String>('origin_device'),
              row: r.read<String>('op') == SyncOp.upsert.name
                  ? await _outgoingRow(
                      t,
                      jsonDecode(r.read<String>('record_key')) as List,
                    )
                  : null,
            ),
        ];
      });

  /// The keys of the records of [table] that [fromDevice] changed after
  /// log position [afterSeq], such as the sessions a sync just brought.
  Future<List<List<Object?>>> syncKeysFrom(
    String table,
    String fromDevice, {
    required int afterSeq,
  }) async => [
    for (final r in await customSelect(
      'SELECT record_key FROM sync_changes WHERE record_table = ? '
      'AND origin_device = ? AND seq > ? ORDER BY seq',
      variables: [
        Variable(table),
        Variable(fromDevice),
        Variable.withInt(afterSeq),
      ],
    ).get())
      List<Object?>.from(jsonDecode(r.read<String>('record_key')) as List),
  ];

  /// Asks the peers for the waveform of ECG recording [recordingId]; it
  /// comes with the next sync from the phone that has it.
  Future<void> wantEcgWaveform(String recordingId) => customStatement(
    'INSERT OR IGNORE INTO sync_wanted (kind, id, asked_at_ms) '
    "VALUES ('ecg', ?, $_nowMs)",
    [recordingId],
  );

  /// Whether the waveform of [recordingId] was asked for.
  Future<bool> ecgWaveformWanted(String recordingId) async =>
      await customSelect(
        "SELECT 1 FROM sync_wanted WHERE kind = 'ecg' AND id = ?",
        variables: [Variable(recordingId)],
      ).getSingleOrNull() !=
      null;

  /// What to ask a peer for: requested content this device does not have
  /// yet, by kind, as `GET /v1/wanted` returns it.
  Future<Map<String, List<String>>> syncWanted() async => {
    'ecg': [
      for (final r in await customSelect(
        "SELECT w.id FROM sync_wanted w WHERE w.kind = 'ecg' AND NOT EXISTS "
        '(SELECT 1 FROM ecg_sample_chunks c WHERE c.recording_id = w.id) '
        'ORDER BY w.asked_at_ms',
      ).get())
        r.read<String>('id'),
    ],
  };

  Future<void> removeSyncPeer(String deviceId) =>
      customStatement('DELETE FROM sync_peers WHERE device_id = ?', [deviceId]);

  SyncPeer _peer(QueryRow r) => SyncPeer(
    deviceId: r.read<String>('device_id'),
    name: r.read<String>('name'),
    fingerprint: r.read<String>('certificate_sha256'),
    pairedAt: DateTime.fromMillisecondsSinceEpoch(r.read<int>('paired_at_ms')),
    categories: {
      for (final c in r.read<String>('categories').split(','))
        ?SyncCategory.values.asNameMap()[c],
    },
    secretHash: r.readNullable<String>('secret_sha256'),
    address: r.readNullable<String>('address'),
    peerLogEpoch: r.readNullable<String>('peer_log_epoch'),
    receivedSeq: r.read<int>('received_seq'),
    role:
        PeerRole.values.asNameMap()[r.readNullable<String>('role')] ??
        PeerRole.self,
    lastSynced: switch (r.readNullable<int>('last_synced_ms')) {
      null => null,
      final ms => DateTime.fromMillisecondsSinceEpoch(ms),
    },
    proPass: r.readNullable<String>('pro_pass'),
    person: r.readNullable<String>('person_id'),
  );

  /// Links this device's person is in, the newest first.
  Future<List<StoredLink>> syncLinks({String? person}) async => [
    for (final r in await customSelect(
      'SELECT * FROM sync_links '
      '${person == null ? '' : 'WHERE coach = ?1 OR athlete = ?1 '}'
      'ORDER BY since DESC',
      variables: [if (person != null) Variable(person)],
    ).get())
      _link(r),
  ];

  Future<StoredLink?> syncLink(String id) async {
    final r = await customSelect(
      'SELECT * FROM sync_links WHERE link_id = ?',
      variables: [Variable(id)],
    ).getSingleOrNull();
    return r == null ? null : _link(r);
  }

  /// Keeps [link] as it is now; a later sharing or end replaces the row.
  Future<void> saveSyncLink(StoredLink link) => customStatement(
    'INSERT OR REPLACE INTO sync_links (link_id, coach, athlete, since, '
    'scopes, ended, agreement, sharing, end_record) '
    'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
    [
      link.id,
      link.coach,
      link.athlete,
      link.since,
      link.scopes.map((c) => c.name).join(','),
      link.ended,
      link.agreement,
      link.sharing,
      link.end,
    ],
  );

  /// What [peer] may receive from this device, and what this device takes
  /// from it: when the peer is a linked person's device, the newest link
  /// decides (nothing once it ended); otherwise the pairing's categories.
  Future<Set<SyncCategory>> syncScopesOf(SyncPeer peer) async {
    final person = peer.person;
    if (person == null) return peer.categories;
    final links = await syncLinks(person: person);
    if (links.isEmpty) return peer.categories;
    // An ended link with a newer `since` must not shadow an active link for
    // the same person/device pairing. Only inactive-all -> no shared scope.
    final active = links.where((l) => l.active).toList();
    if (active.isEmpty) {
      // Own-phone nearby sync should not lose training data because an
      // unrelated ended coach link shares this person id; fall back to the
      // pairing's categories for PeerRole.self.
      if (peer.role == PeerRole.self) return peer.categories;
      return const {};
    }
    return active.first.scopes;
  }

  Future<void> saveSyncInvite(String token, DateTime made) => customStatement(
    'INSERT OR IGNORE INTO sync_invites (token, made_ms) VALUES (?, ?)',
    [token, made.millisecondsSinceEpoch],
  );

  Future<StoredInvite?> syncInvite(String token) async {
    final r = await customSelect(
      'SELECT * FROM sync_invites WHERE token = ?',
      variables: [Variable(token)],
    ).getSingleOrNull();
    return r == null ? null : _invite(r);
  }

  /// Invitations not accepted or declined yet, the newest first.
  Future<List<StoredInvite>> openSyncInvites() async => [
    for (final r in await customSelect(
      'SELECT * FROM sync_invites WHERE done = 0 ORDER BY made_ms DESC',
    ).get())
      _invite(r),
  ];

  /// Keeps the first answer to the invitation [token]; false when it had
  /// one already or is not open.
  Future<bool> answerSyncInvite(
    String token, {
    required String athlete,
    required String name,
    required String proposal,
    required String list,
    DateTime? at,
  }) async {
    final changed = await customUpdate(
      'UPDATE sync_invites SET athlete = ?, name = ?, proposal = ?, list = ?, '
      'answered_ms = ? WHERE token = ? AND done = 0 AND answered_ms IS NULL',
      variables: [
        Variable(athlete),
        Variable(name),
        Variable(proposal),
        Variable(list),
        Variable((at ?? DateTime.now()).millisecondsSinceEpoch),
        Variable(token),
      ],
      updates: const {},
    );
    return changed == 1;
  }

  Future<void> closeSyncInvite(String token) => customStatement(
    'UPDATE sync_invites SET done = 1 WHERE token = ?',
    [token],
  );

  StoredInvite _invite(QueryRow r) => StoredInvite(
    token: r.read<String>('token'),
    made: DateTime.fromMillisecondsSinceEpoch(r.read<int>('made_ms')),
    athlete: r.readNullable<String>('athlete'),
    name: r.readNullable<String>('name'),
    proposal: r.readNullable<String>('proposal'),
    list: r.readNullable<String>('list'),
    answered: switch (r.readNullable<int>('answered_ms')) {
      null => null,
      final ms => DateTime.fromMillisecondsSinceEpoch(ms),
    },
    done: r.read<int>('done') == 1,
  );

  /// Queues [payload] (JSON text) for the relay to [people].
  Future<void> queueLinkRecord(Set<String> people, String payload) =>
      customStatement(
        'INSERT INTO sync_link_outbox (people, payload) VALUES (?, ?)',
        [
          ([...people]..sort()).join(','),
          payload,
        ],
      );

  /// What waits for the relay, oldest first.
  Future<List<({int id, Set<String> people, String payload})>>
  linkOutbox() async => [
    for (final r in await customSelect(
      'SELECT * FROM sync_link_outbox ORDER BY id',
    ).get())
      (
        id: r.read<int>('id'),
        people: r.read<String>('people').split(',').toSet(),
        payload: r.read<String>('payload'),
      ),
  ];

  Future<void> linkRecordSent(int id) =>
      customStatement('DELETE FROM sync_link_outbox WHERE id = ?', [id]);

  /// How far this log went to [person] through the relay: the `seq` in
  /// the log's current epoch, 0 when it never went or the log started
  /// again.
  Future<int> relayCursor(String person) async {
    final r = await customSelect(
      'SELECT epoch, seq FROM sync_relay_cursors WHERE person = ?',
      variables: [Variable(person)],
    ).getSingleOrNull();
    if (r == null) return 0;
    return r.readNullable<String>('epoch') == await syncLogEpoch()
        ? r.read<int>('seq')
        : 0;
  }

  Future<void> setRelayCursor(
    String person,
    int seq, {
    DateTime? at,
  }) async => customStatement(
    'INSERT INTO sync_relay_cursors (person, epoch, seq, sent_ms) '
    'VALUES (?, ?, ?, ?) ON CONFLICT(person) DO UPDATE SET '
    'epoch = excluded.epoch, seq = excluded.seq, sent_ms = excluded.sent_ms',
    [
      person,
      await syncLogEpoch(),
      seq,
      (at ?? DateTime.now()).millisecondsSinceEpoch,
    ],
  );

  /// Something came from [person] through the relay.
  /// Whether this log, in its current epoch, has a relay cursor for
  /// [person] at all.
  Future<bool> hasRelayCursor(String person) async =>
      (await customSelect(
        'SELECT epoch FROM sync_relay_cursors WHERE person = ?',
        variables: [Variable(person)],
      ).getSingleOrNull())?.readNullable<String>('epoch') ==
      await syncLogEpoch();

  /// Moves [person]'s relay cursor on to [seq] when that is further: what
  /// nearby sync already gave this person's own other device need not go
  /// through the relay as well.
  Future<void> raiseRelayCursor(String person, int seq) async {
    if (seq > await relayCursor(person)) await setRelayCursor(person, seq);
  }

  /// Whether this database holds the record [table] [keyText] as changed at
  /// [changedAt] or later: a change already taken, or an older one.
  Future<bool> holdsSyncChange(
    String table,
    String keyText,
    DateTime changedAt,
  ) async {
    final r = await customSelect(
      'SELECT changed_at_ms FROM sync_changes '
      'WHERE record_table = ? AND record_key = json(?)',
      variables: [Variable(table), Variable(keyText)],
    ).getSingleOrNull();
    return r != null &&
        r.read<int>('changed_at_ms') >= changedAt.millisecondsSinceEpoch;
  }

  Future<void> setRelayReceived(String person, {DateTime? at}) =>
      customStatement(
        'INSERT INTO sync_relay_cursors (person, received_ms) VALUES (?, ?) '
        'ON CONFLICT(person) DO UPDATE SET received_ms = excluded.received_ms',
        [person, (at ?? DateTime.now()).millisecondsSinceEpoch],
      );

  /// When this database last sent to and took from [person] through the
  /// relay.
  Future<({DateTime? sent, DateTime? received})> relayTimes(
    String person,
  ) async {
    final r = await customSelect(
      'SELECT sent_ms, received_ms FROM sync_relay_cursors WHERE person = ?',
      variables: [Variable(person)],
    ).getSingleOrNull();
    DateTime? at(String c) => switch (r?.readNullable<int>(c)) {
      null => null,
      final ms => DateTime.fromMillisecondsSinceEpoch(ms),
    };
    return (sent: at('sent_ms'), received: at('received_ms'));
  }

  /// Forgets a link, once the queues and data of it are gone too.
  Future<void> removeSyncLink(String id) =>
      customStatement('DELETE FROM sync_links WHERE link_id = ?', [id]);

  StoredLink _link(QueryRow r) => StoredLink(
    id: r.read<String>('link_id'),
    coach: r.read<String>('coach'),
    athlete: r.read<String>('athlete'),
    since: r.read<String>('since'),
    scopes: {
      for (final c in r.read<String>('scopes').split(','))
        ?SyncCategory.values.asNameMap()[c],
    },
    ended: r.readNullable<String>('ended'),
    agreement: r.read<String>('agreement'),
    sharing: r.readNullable<String>('sharing'),
    end: r.readNullable<String>('end_record'),
  );

  /// Up to [limit] changes after [afterSeq] in [categories], each upsert
  /// with its current row. Tables sent [SyncTable.onRequest] are left out
  /// unless [onRequest] is set. Changes that came from [exceptOrigin] are
  /// left out too: a device never gets its own changes back.
  Future<List<SyncChange>> syncChangesSince(
    int afterSeq, {
    int limit = 500,
    Set<SyncCategory> categories = const {...SyncCategory.values},
    bool onRequest = false,
    String? exceptOrigin,
    Set<String> exceptOrigins = const {},
    bool withDeletes = true,
  }) => transaction(() async {
    final except = {?exceptOrigin, ...exceptOrigins}.toList();
    final tables = [
      for (final t in syncTables)
        if (categories.contains(t.category) && (onRequest || !t.onRequest))
          "'${t.name}'",
    ];
    if (tables.isEmpty) return const [];
    final rows = await customSelect(
      'SELECT * FROM sync_changes WHERE seq > ? '
      'AND record_table IN (${tables.join(', ')}) '
      "${withDeletes ? '' : "AND op != 'delete' "}"
      '${except.isEmpty ? '' : 'AND (origin_device IS NULL OR origin_device NOT IN (${List.filled(except.length, '?').join(', ')})) '}'
      'ORDER BY seq LIMIT ?',
      variables: [
        Variable.withInt(afterSeq),
        for (final o in except) Variable.withString(o),
        Variable.withInt(limit),
      ],
    ).get();
    return [
      for (final r in rows)
        SyncChange(
          seq: r.read<int>('seq'),
          table: r.read<String>('record_table'),
          key: List<Object?>.from(
            jsonDecode(r.read<String>('record_key')) as List,
          ),
          op: SyncOp.values.byName(r.read<String>('op')),
          category: SyncCategory.values.byName(r.read<String>('category')),
          athleteId: r.read<String>('athlete_id'),
          changedAt: DateTime.fromMillisecondsSinceEpoch(
            r.read<int>('changed_at_ms'),
          ),
          originDevice: r.readNullable<String>('origin_device'),
          row: r.read<String>('op') == SyncOp.upsert.name
              ? await _outgoingRow(
                  syncTableNamed(r.read<String>('record_table'))!,
                  jsonDecode(r.read<String>('record_key')) as List,
                )
              : null,
        ),
    ];
  });

  /// Writes changes received from [fromDevice] and returns how many were
  /// taken. Each is logged here as made on its origin device, so it is not
  /// sent back there.
  ///
  /// A record both devices edit ([SyncMerge.newestWins]) keeps the newer
  /// change: a received change older than this device's own is left out,
  /// and the own one travels back on the next sync. A record that belongs
  /// to the device that recorded it ([SyncMerge.appendOnly]) always takes
  /// the received change.
  ///
  /// When `sync_debug.dart`'s `syncDebugEnabled` is on, concurrency is
  /// logged: in-flight calls, `applying` re-entry, seq growth, no-op
  /// re-applies and SQLite lock/busy errors. No behavior change.
  ///
  /// A change this database holds already, from the same origin at the same
  /// time, is written (whole where a summary came first) but not logged or
  /// counted again: logged anew it would go on, back and forth between
  /// devices. One whose origin is [ownOrigins], this device's own names
  /// (nearby and through the relay), is passed over: its own change come
  /// back.
  Future<int> applySyncChanges(
    List<SyncChange> changes, {
    required String fromDevice,
    Set<String> ownOrigins = const {},
  }) async {
    final dbg = await SyncDbgScope.start(
      this,
      'applySyncChanges',
      detail: 'from=$fromDevice n=${changes.length}',
    );
    try {
      final applied = await transaction(() async {
        await customStatement('UPDATE sync_state SET applying = 1');
        final columns = <String, Set<String>>{};
        var applied = 0;
        var noopReapply = 0;
        for (final c in changes) {
          final t = syncTableNamed(c.table);
          if (t == null) continue; // a newer peer's table this version lacks
          final origin = c.originDevice ?? fromDevice;
          if (ownOrigins.contains(origin)) {
            noopReapply++;
            continue;
          }
          final held = await customSelect(
            'SELECT changed_at_ms, origin_device FROM sync_changes '
            'WHERE record_table = ? AND record_key = json(?)',
            variables: [Variable(t.name), Variable(c.keyText)],
          ).getSingleOrNull();
          // Held already, from the same origin at the same time: written
          // (it may be whole where a summary came first) but not logged
          // again, so it does not go on.
          final again =
              held != null &&
              held.readNullable<String>('origin_device') == origin &&
              held.read<int>('changed_at_ms') ==
                  c.changedAt.millisecondsSinceEpoch;
          if (again) noopReapply++;
          if (t.merge == SyncMerge.newestWins) {
            final mine = held;
            if (mine != null &&
                mine.readNullable<String>('origin_device') != origin &&
                mine.read<int>('changed_at_ms') >
                    c.changedAt.millisecondsSinceEpoch) {
              continue;
            }
          }
          if (!again) applied++;
          final local = columns[t.name] ??= {
            for (final r in await customSelect(
              'PRAGMA table_info("${t.name}")',
            ).get())
              r.read<String>('name'),
          };
          if (c.op == SyncOp.delete) {
            await _deleteRow(t, c.key);
            syncDebugLog(
              'applySyncChanges DELETE table=${t.name} key=${c.key}',
            );
          } else {
            await _writeRow(t, c.key, c.row ?? const {}, local);
          }
          syncDebugLog(
            'applySyncChanges applied++ table=${t.name} key=${c.key} op=${c.op.name}',
          );
          if (again) continue;
          await customStatement(
            'INSERT OR REPLACE INTO sync_changes (record_table, record_key, op, '
            'category, athlete_id, origin_device, changed_at_ms) '
            'VALUES (?, json(?), ?, ?, ?, ?, ?)',
            [
              t.name,
              c.keyText,
              c.op.name,
              t.category.name,
              c.athleteId,
              c.originDevice ?? fromDevice,
              c.changedAt.millisecondsSinceEpoch,
            ],
          );
        }
        await customStatement('UPDATE sync_state SET applying = 0');
        // Raw SQL bypasses Drift's notifications. Include indirect writes
        // from the activity triggers and session deletion cleanup. A replay
        // can fill in a summary's missing samples even when applied is zero.
        final touched = columns.keys.toSet();
        if (touched.contains('activity_titles') ||
            touched.contains('activity_sports')) {
          touched.add('activity_records');
        }
        if (touched.contains('activity_records')) {
          touched.add('hr_zone_summaries');
        }
        if (touched.contains('training_sessions') &&
            changes.any(
              (c) => c.table == 'training_sessions' && c.op == SyncOp.delete,
            )) {
          touched.addAll(['workout_deliveries', 'provider_cleanups']);
        }
        if (touched.isNotEmpty) {
          markTablesUpdated(
            allTables.where((t) => touched.contains(t.actualTableName)),
          );
        }
        dbg.noopReapply = noopReapply;
        dbg.tablesUpdated = touched.length;
        return applied;
      });
      dbg.finish(applied: applied);
      return applied;
    } on Object catch (e, st) {
      dbg.fail(e, st);
      rethrow;
    }
  }

  /// Whether this database keeps a sync log.
  Future<bool> hasSyncLog() async =>
      await customSelect(
        "SELECT 1 FROM sqlite_master WHERE name = 'sync_state'",
      ).getSingleOrNull() !=
      null;

  /// Runs [body] with the log's triggers quiet: what it writes goes to no
  /// other device. Upkeep every device does itself (thinning, merging)
  /// sends no deletions.
  Future<T> quietly<T>(Future<T> Function() body) async {
    if (!await hasSyncLog()) return body();
    await customStatement('UPDATE sync_state SET applying = 1');
    try {
      return await body();
    } finally {
      await customStatement('UPDATE sync_state SET applying = 0');
    }
  }

  /// The sync ids of the rows [rowIds] of [table], by row id.
  Future<Map<int, String>> syncIdsOf(String table, List<int> rowIds) async {
    final out = <int, String>{};
    if (!await hasSyncLog()) return out;
    for (var i = 0; i < rowIds.length; i += 500) {
      final part = rowIds.sublist(i, math.min(i + 500, rowIds.length));
      for (final r in await customSelect(
        'SELECT row_id, sync_id FROM sync_row_ids WHERE record_table = ? '
        'AND row_id IN (${List.filled(part.length, '?').join(', ')})',
        variables: [Variable(table), for (final id in part) Variable(id)],
      ).get()) {
        out[r.read<int>('row_id')] = r.read<String>('sync_id');
      }
    }
    return out;
  }

  /// Removes the rows [rowIds] of [table] here only: no deletion is logged,
  /// and their entries in the log go too, so they are not sent either.
  /// Each device thins its own copy the same way.
  Future<int> removeQuietly(String table, List<int> rowIds) =>
      quietly(() async {
        final t = syncTableNamed(table);
        final ids = t != null && t.hasSyncId
            ? await syncIdsOf(table, rowIds)
            : const <int, String>{};
        var removed = 0;
        for (var i = 0; i < rowIds.length; i += 500) {
          final part = rowIds.sublist(i, math.min(i + 500, rowIds.length));
          final marks = List.filled(part.length, '?').join(', ');
          final keys = [for (final id in part) ?ids[id]];
          if (keys.isNotEmpty) {
            await customStatement(
              'DELETE FROM sync_changes WHERE record_table = ? AND record_key '
              "IN (${List.filled(keys.length, 'json_array(?)').join(', ')})",
              [table, ...keys],
            );
            await customStatement(
              'DELETE FROM sync_row_ids WHERE record_table = ? '
              'AND row_id IN ($marks)',
              [table, ...part],
            );
          }
          removed += await customUpdate(
            'DELETE FROM "$table" WHERE ${t?.rowId ?? 'id'} IN ($marks)',
            variables: [for (final id in part) Variable(id)],
            // Open views of the table see it.
            updates: {...allTables.where((x) => x.actualTableName == table)},
            updateKind: UpdateKind.delete,
          );
        }
        return removed;
      });

  /// Gives row [rowId] of [table] the sync id [syncId] (the same on every
  /// device that makes the record) and logs it, to go to the other devices.
  Future<void> logRowAs(String table, int rowId, String syncId) async {
    if (!await hasSyncLog()) return;
    final t = syncTableNamed(table)!;
    await customStatement(
      'INSERT OR REPLACE INTO sync_row_ids (record_table, row_id, sync_id) '
      'VALUES (?, ?, ?)',
      [table, rowId, syncId],
    );
    await customStatement(
      'DELETE FROM sync_changes WHERE record_table = ? '
      'AND record_key = json_array(?)',
      [table, syncId],
    );
    await customStatement(
      'INSERT INTO sync_changes (record_table, record_key, op, category, '
      'athlete_id, origin_device, changed_at_ms) VALUES (?, json_array(?), '
      "'upsert', ?, (SELECT athlete_id FROM sync_state), NULL, $_nowMs)",
      [table, syncId, t.category.name],
    );
  }

  /// Gives the space of deleted rows back to the disk (VACUUM) when more
  /// than a quarter of the file and at least [atLeast] bytes of it are
  /// empty, as after a first sync or a big merge. Returns the bytes freed.
  Future<int> compactIfWasteful({int atLeast = 20 << 20}) async {
    final pages =
        (await customSelect('PRAGMA page_count').getSingle()).data.values.first
            as int;
    final free =
        (await customSelect(
              'PRAGMA freelist_count',
            ).getSingle()).data.values.first
            as int;
    final size =
        (await customSelect('PRAGMA page_size').getSingle()).data.values.first
            as int;
    if (free * size < atLeast || free * 4 < pages) return 0;
    await customStatement('VACUUM');
    return free * size;
  }

  /// Whether this database holds anything another device sent, nearby or
  /// through the relay: an empty one is told no deletions.
  Future<bool> holdsSyncedData() async =>
      await customSelect(
        'SELECT 1 FROM sync_changes WHERE origin_device IS NOT NULL LIMIT 1',
      ).getSingleOrNull() !=
      null;

  /// The sync ids of the records kept by row id, for a backup: restored
  /// with [keepSyncRowIds], a record keeps the id the other devices know it
  /// by, so a restore brings no second copy there.
  Future<List<Map<String, Object?>>> syncRowIdsForBackup() async => [
    for (final r in await customSelect(
      'SELECT record_table, row_id, sync_id FROM sync_row_ids',
    ).get())
      r.data,
  ];

  /// Gives the restored records their sync ids from the backup ([saved],
  /// from [syncRowIdsForBackup]) in place of the new ones the restore made,
  /// in the log too; a deletion the restore logged under a kept id goes, as
  /// that record is back. Records the backup has no id for keep theirs.
  Future<void> keepSyncRowIds(List<Map<String, Object?>> saved) =>
      transaction(() async {
        if (saved.isEmpty) return;
        await customStatement(
          'CREATE TEMP TABLE IF NOT EXISTS kept_row_ids '
          '(record_table TEXT, row_id INTEGER, sync_id TEXT, '
          'PRIMARY KEY (record_table, row_id))',
        );
        await customStatement('DELETE FROM kept_row_ids');
        for (var i = 0; i < saved.length; i += 300) {
          final part = saved.skip(i).take(300).toList();
          await customStatement(
            'INSERT OR REPLACE INTO kept_row_ids VALUES '
            '${List.filled(part.length, '(?, ?, ?)').join(', ')}',
            [
              for (final r in part) ...[
                r['record_table'],
                r['row_id'],
                r['sync_id'],
              ],
            ],
          );
        }
        // Only records that are here and have another id now.
        await customStatement(
          'DELETE FROM kept_row_ids WHERE NOT EXISTS (SELECT 1 FROM '
          'sync_row_ids r WHERE r.record_table = kept_row_ids.record_table '
          'AND r.row_id = kept_row_ids.row_id '
          'AND r.sync_id != kept_row_ids.sync_id)',
        );
        await customStatement(
          'DELETE FROM sync_changes WHERE (record_table, record_key) IN '
          '(SELECT record_table, json_array(sync_id) FROM kept_row_ids)',
        );
        await customStatement(
          'UPDATE sync_changes SET record_key = (SELECT json_array(k.sync_id) '
          'FROM kept_row_ids k JOIN sync_row_ids r ON '
          'r.record_table = k.record_table AND r.row_id = k.row_id '
          'WHERE r.record_table = sync_changes.record_table '
          'AND json_array(r.sync_id) = sync_changes.record_key) '
          'WHERE EXISTS (SELECT 1 FROM kept_row_ids k JOIN sync_row_ids r ON '
          'r.record_table = k.record_table AND r.row_id = k.row_id '
          'WHERE r.record_table = sync_changes.record_table '
          'AND json_array(r.sync_id) = sync_changes.record_key)',
        );
        await customStatement(
          'UPDATE sync_row_ids SET sync_id = (SELECT k.sync_id FROM '
          'kept_row_ids k WHERE k.record_table = sync_row_ids.record_table '
          'AND k.row_id = sync_row_ids.row_id) WHERE EXISTS (SELECT 1 FROM '
          'kept_row_ids k WHERE k.record_table = sync_row_ids.record_table '
          'AND k.row_id = sync_row_ids.row_id)',
        );
        await customStatement('DELETE FROM kept_row_ids');
      });

  /// Removes synced records without logging it: every one, or with
  /// [origin] only those that came from that device. A computer does the
  /// latter when a phone starts a new log, which resends what it has but
  /// cannot name what it dropped; the computer's own records stay.
  Future<void> clearSyncedData({String? origin}) async {
    final dbg = await SyncDbgScope.start(
      this,
      'clearSyncedData',
      detail: 'origin=${origin ?? '<all>'}',
    );
    try {
      await transaction(() async {
        await customStatement('UPDATE sync_state SET applying = 1');
        if (origin == null) {
          for (final t in syncTables.reversed) {
            await customStatement('DELETE FROM "${t.name}"');
          }
          await customStatement('DELETE FROM sync_row_ids');
          await customStatement('DELETE FROM sync_changes');
        } else {
          final theirs = await customSelect(
            'SELECT record_table, record_key, op FROM sync_changes '
            'WHERE origin_device = ?',
            variables: [Variable(origin)],
          ).get();
          for (final r in theirs) {
            final t = syncTableNamed(r.read<String>('record_table'));
            if (t == null || r.read<String>('op') != SyncOp.upsert.name) {
              continue;
            }
            await _deleteRow(
              t,
              jsonDecode(r.read<String>('record_key')) as List,
            );
          }
          await customStatement(
            'DELETE FROM sync_changes WHERE origin_device = ?',
            [origin],
          );
        }
        await customStatement('UPDATE sync_state SET applying = 0');
        markTablesUpdated(allTables);
        dbg.tablesUpdated = allTables.length;
      });
      dbg.finish();
    } on Object catch (e, st) {
      dbg.fail(e, st);
      rethrow;
    }
  }

  Future<int?> _rowIdFor(String table, Object? syncId) async =>
      (await customSelect(
        'SELECT row_id FROM sync_row_ids '
        'WHERE record_table = ? AND sync_id = ?',
        variables: [Variable(table), Variable(syncId)],
      ).getSingleOrNull())?.read<int>('row_id');

  Future<Object?> _syncIdFor(String table, Object? rowId) async =>
      (await customSelect(
        'SELECT sync_id FROM sync_row_ids '
        'WHERE record_table = ? AND row_id = ?',
        variables: [Variable(table), Variable(rowId)],
      ).getSingleOrNull())?.read<String>('sync_id');

  /// Where clause and values that find [key] in [t].
  Future<(String, List<Object?>)?> _where(SyncTable t, List key) async {
    if (!t.hasSyncId) {
      return (t.key.map((c) => '"$c" = ?').join(' AND '), [...key]);
    }
    final id = await _rowIdFor(t.name, key.single);
    return id == null ? null : ('"${t.rowId}" = ?', <Object?>[id]);
  }

  Future<Map<String, Object?>?> _outgoingRow(SyncTable t, List key) async {
    final where = await _where(t, key);
    if (where == null) return null;
    final row = await customSelect(
      'SELECT * FROM "${t.name}" WHERE ${where.$1}',
      variables: [for (final v in where.$2) Variable(v)],
    ).getSingleOrNull();
    if (row == null) return null;
    final data = Map<String, Object?>.of(row.data)..remove(t.rowId);
    for (final MapEntry(key: column, value: target) in t.localRefs.entries) {
      data[column] = await _syncIdFor(target, data[column]);
    }
    return data;
  }

  Future<void> _deleteRow(SyncTable t, List key) async {
    final where = await _where(t, key);
    if (where == null) return;
    if (t.name == 'training_sessions') await _queueWatchCleanup(key);
    await customStatement('DELETE FROM "${t.name}" WHERE ${where.$1}', [
      ...where.$2,
    ]);
    if (t.hasSyncId) {
      await customStatement(
        'DELETE FROM sync_row_ids WHERE record_table = ? AND sync_id = ?',
        [t.name, key.single],
      );
    }
  }

  /// A session another device deleted may still be on a watch platform:
  /// its ids go into the cleanup queue the platforms retry, before they
  /// are lost with the row. A deletion made on this device removes its
  /// entries itself and never comes through here.
  Future<void> _queueWatchCleanup(List key) async {
    final id = key.single;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    await customStatement(
      'INSERT OR IGNORE INTO provider_cleanups '
      '(provider_id, remote_id, schedule_id, created_at, attempts) '
      "SELECT 'garmin', garmin_workout_id, garmin_alternative_id, ?, 0 "
      'FROM training_sessions WHERE id = ? AND garmin_workout_id IS NOT NULL',
      [now, id],
    );
    await customStatement(
      'INSERT OR IGNORE INTO provider_cleanups '
      '(provider_id, remote_id, created_at, attempts) '
      'SELECT provider_id, remote_id, ?, 0 FROM workout_deliveries '
      "WHERE session_id = ? AND remote_id IS NOT NULL AND provider_id != 'garmin'",
      [now, id],
    );
    await customStatement(
      'DELETE FROM workout_deliveries WHERE session_id = ?',
      [id],
    );
  }

  Future<void> _writeRow(
    SyncTable t,
    List key,
    Map<String, Object?> incoming,
    Set<String> local,
  ) async {
    final row = <String, Object?>{
      for (final e in incoming.entries)
        if (local.contains(e.key) && e.key != t.rowId) e.key: e.value,
    };
    syncDebugLog(
      '_writeRow table=${t.name} key=$key incoming=${incoming.length} '
      'local=${local.length} row=${row.length} localRefs=${t.localRefs.keys.toList()}',
    );
    if (row.isEmpty) {
      syncDebugLog('_writeRow SKIP empty row table=${t.name} key=$key');
      return;
    }
    for (final MapEntry(key: column, value: target) in t.localRefs.entries) {
      if (row.containsKey(column)) {
        final ref = row[column];
        row[column] = await _rowIdFor(target, ref);
        // What it refers to is not here (not shared with this device, a
        // coach without health data): the row means nothing without it, and
        // writing it would fail the whole batch, so it is left out.
        if (ref != null && row[column] == null) {
          syncDebugLog(
            '_writeRow SKIP missing localRef table=${t.name} key=$key '
            'column=$column ref=$ref target=$target',
          );
          return;
        }
      }
    }
    // A coach gets summaries ([coachLeavesOut]): an update with what was
    // left out keeps what is here (only the given columns are set).
    final names = row.keys.map((c) => '"$c"').join(', ');
    final marks = List.filled(row.length, '?').join(', ');
    if (!t.hasSyncId) {
      final updates = [
        for (final c in row.keys)
          if (!t.key.contains(c)) '"$c" = excluded."$c"',
      ];
      await customStatement(
        'INSERT INTO "${t.name}" ($names) VALUES ($marks) '
        'ON CONFLICT (${t.key.map((c) => '"$c"').join(', ')}) '
        'DO ${updates.isEmpty ? 'NOTHING' : 'UPDATE SET ${updates.join(', ')}'}',
        [...row.values],
      );
      return;
    }
    final id = await _rowIdFor(t.name, key.single);
    if (id != null) {
      await customStatement(
        'UPDATE "${t.name}" SET '
        '${row.keys.map((c) => '"$c" = ?').join(', ')} '
        'WHERE "${t.rowId}" = ?',
        [...row.values, id],
      );
      return;
    }
    await customStatement('INSERT INTO "${t.name}" ($names) VALUES ($marks)', [
      ...row.values,
    ]);
    await customStatement(
      'INSERT INTO sync_row_ids (record_table, row_id, sync_id) '
      'VALUES (?, last_insert_rowid(), ?)',
      [t.name, key.single],
    );
  }
}

/// What a coach does not get with an athlete's data until they ask for it:
/// the recordings (samples and the route). The summary (duration, distance,
/// heart rate, load, zones) is enough to coach; a recording comes when the
/// coach opens it.
const coachLeavesOut = <String, Set<String>>{
  'activity_records': {'metrics_json', 'gpx_json'},
};

/// Tables a coach gets only when asking ([coachLeavesOut] for whole rows).
const coachOnRequest = {'dfa_alpha1_results'};
