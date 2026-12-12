/// Debug-only instrumentation for concurrent access to the synced database.
///
/// Pure Dart: no Flutter. Nothing here changes behavior; it only emits logs.
/// Enable with `syncDebugEnabled = true` (off by default) and give each
/// database opener a [syncDebugTag] (e.g. `app`, `healthBackground`,
/// `desktop`) so concurrent writers can be told apart. A second engine on the
/// same SQLite file has its own counters; it cannot see this one's in-flight
/// state, so read cross-engine races from `SQLITE_BUSY` and `applying`.
library;

import 'dart:developer' as developer;

import 'database.dart';

/// Master switch. Debug builds set `true`; release can leave it `false`.
bool syncDebugEnabled = false;

/// Identifies which engine/layer opened this database, shown in every line.
String syncDebugTag = 'app';

/// Optional sink; defaults to `dart:developer` log. Set for tests or piping.
void Function(String message)? syncDebugSink;

/// Emits one debug line when [syncDebugEnabled]; never throws.
void syncDebugLog(String message) {
  if (!syncDebugEnabled) return;
  final line = '[fjelia_sync_debug][$syncDebugTag] $message';
  final sink = syncDebugSink;
  if (sink != null) {
    try {
      sink(line);
    } on Object {
      // Debug output must never break sync.
    }
    return;
  }
  developer.log(line, name: 'fjelia.sync');
}

/// Whether a caught error looks like SQLite locking/busy, for emphasis.
bool syncDebugIsBusy(Object error) {
  final s = error.toString().toLowerCase();
  return s.contains('sqlite_busy') ||
      s.contains('database is locked') ||
      s.contains('database table is locked') ||
      s.contains('busy') ||
      s.contains('locked');
}

/// Per-call concurrency scope. Created at the start of a synced write;
/// [finish]/[fail] log. Purely observational; never throws.
class SyncDbgScope {
  SyncDbgScope._(
    this.db,
    this.op,
    this.id,
    this.inFlight,
    this.sw, {
    this.disabled = false,
  });

  final AppDatabase db;
  final String op;
  final int id;
  final int inFlight;
  final Stopwatch? sw;
  final bool disabled;

  /// Set inside the transaction for reporting at [finish].
  int noopReapply = 0;
  int tablesUpdated = 0;

  static int _nextId = 0;

  /// Calls currently inside per op (this engine).
  static final Map<String, int> _inFlight = <String, int>{};

  /// `applySyncChanges` calls currently inside the transaction (this engine).
  static int get applySyncInFlight => _inFlight['applySyncChanges'] ?? 0;

  /// Total `applySyncChanges` calls seen on this engine.
  static int applySyncCalls = 0;

  /// `clearSyncedData` calls currently inside the transaction (this engine).
  static int get clearSyncedInFlight => _inFlight['clearSyncedData'] ?? 0;

  /// `addEvent` (message write) calls currently inside (this engine).
  static int get addEventInFlight => _inFlight['addEvent'] ?? 0;

  static Future<SyncDbgScope> start(
    AppDatabase db,
    String op, {
    String detail = '',
  }) async {
    // Debug-only: when off, no extra reads, no logs, no overhead.
    if (!syncDebugEnabled) return _noop(db);
    final id = _nextId++;
    final sw = Stopwatch()..start();
    final inFlight = _inFlightFor(op) + 1;
    _setInFlightFor(op, inFlight);
    if (op == 'applySyncChanges') applySyncCalls++;
    var applying = 0;
    var seq = 0;
    try {
      final a = await db
          .customSelect('SELECT applying FROM sync_state')
          .getSingleOrNull();
      applying = a?.read<int>('applying') ?? 0;
      seq =
          (await db
                  .customSelect(
                    'SELECT COALESCE(MAX(seq), 0) AS seq FROM sync_changes',
                  )
                  .getSingle())
              .read<int>('seq');
    } on Object {
      // best effort; still emit START
    }
    syncDebugLog(
      '$op START id=$id inFlight=$inFlight applying=$applying seq=$seq'
      '${detail.isEmpty ? '' : ' $detail'}'
      '${inFlight > 1 ? '  <== CONCURRENT inFlight=$inFlight' : ''}'
      '${applying == 1 ? '  <== applying already 1 at entry' : ''}',
    );
    return SyncDbgScope._(db, op, id, inFlight, sw);
  }

  static int _inFlightFor(String op) => _inFlight[op] ?? 0;

  static void _setInFlightFor(String op, int v) {
    if (v <= 0) {
      _inFlight.remove(op);
    } else {
      _inFlight[op] = v;
    }
  }

  static SyncDbgScope _noop(AppDatabase db) =>
      SyncDbgScope._(db, '', -1, 0, null, disabled: true);

  void finish({int? applied}) {
    if (disabled || !syncDebugEnabled) return;
    _setInFlightFor(op, _inFlightFor(op) - 1);
    final extra = applied == null ? '' : ' applied=$applied';
    final noop = noopReapply == 0 ? '' : ' noopReapply=$noopReapply';
    final tables = tablesUpdated == 0 ? '' : ' tablesUpdated=$tablesUpdated';
    syncDebugLog(
      '$op END id=$id inFlight=${_inFlightFor(op)}'
      ' ms=${sw?.elapsedMilliseconds ?? 0}$extra$noop$tables'
      '${noopReapply > 0 ? '  <== re-applied identical change' : ''}',
    );
    _logSeqAfter();
  }

  Future<void> _logSeqAfter() async {
    if (!syncDebugEnabled) return;
    if (op != 'applySyncChanges' && op != 'clearSyncedData') return;
    try {
      final seq = await db
          .customSelect('SELECT COALESCE(MAX(seq), 0) AS seq FROM sync_changes')
          .getSingle();
      syncDebugLog('$op END id=$id seqAfter=${seq.read<int>('seq')}');
    } on Object {
      // best effort
    }
  }

  void fail(Object error, StackTrace st) {
    if (disabled || !syncDebugEnabled) return;
    _setInFlightFor(op, _inFlightFor(op) - 1);
    syncDebugLog(
      '$op ERROR id=$id inFlight=${_inFlightFor(op)}'
      ' ms=${sw?.elapsedMilliseconds ?? 0} error=$error'
      '${syncDebugIsBusy(error) ? '  <== SQLITE BUSY / LOCKED' : ''}',
    );
  }
}
