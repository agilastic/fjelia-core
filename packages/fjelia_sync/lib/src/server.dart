import 'dart:async';
import 'dart:io';

import 'package:fjelia_core/services/sync/pairing.dart';
import 'package:fjelia_core/services/sync/sync_change.dart';
import 'package:fjelia_core/services/sync/sync_tables.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_data/sync.dart';
import 'package:fjelia_data/sync_debug.dart';

import 'identity.dart';
import 'identity/change_relay.dart' show relayOrigin;
import 'identity/device_list.dart';
import 'identity/introduce.dart';
import 'protocol.dart';

/// Something a paired device did.
sealed class SyncEvent {
  const SyncEvent(this.peer);
  final SyncPeer peer;
}

class PeerPaired extends SyncEvent {
  const PeerPaired(super.peer);
}

class ChangesReceived extends SyncEvent {
  const ChangesReceived(super.peer, this.count, {this.done, this.total});
  final int count;

  /// How many of the run's changes have come with this page, and how many
  /// the sender has in all; null from a sender that does not say (an older
  /// version).
  final int? done, total;
}

class PeerUnpaired extends SyncEvent {
  const PeerUnpaired(super.peer);
}

/// The peer handed over its FjeliaPro pass.
class ProPassReceived extends SyncEvent {
  const ProPassReceived(super.peer);
}

/// The listening side: the desktop. It offers pairing codes, accepts the
/// devices that present one, and takes in their changes.
class SyncServer {
  SyncServer({
    required this.db,
    required this.identity,
    required this.name,
    this.port = defaultSyncPort,
    this.offerLifetime = const Duration(minutes: 5),
    this.databaseOf,
    this.wanted,
    this.onMediaFile,
    this.person,
    this.onProKey,
    this.secrets,
  });

  /// This device's person, for meeting the phones nearby; without it the
  /// computer takes no part in messages.
  final PersonSide? person;

  /// The FjeliaPro AI key a phone handed over with its pass (only its own
  /// person's computers get one); null when it no longer sends one. Kept by
  /// the app in its keychain.
  final Future<void> Function(SyncPeer peer, String? key)? onProKey;

  /// Content sent only on request that this device wants from [peer], by
  /// kind: `ecg` lists ECG recording ids whose waveforms to send. By
  /// default what was asked for in the peer's database (`syncWanted`).
  final Future<Map<String, List<String>>> Function(SyncPeer peer)? wanted;

  /// Keeps a photo's or video's file a peer sends (see [mediaPath]), named
  /// [name], from [bytes]. Without it the server takes no files.
  final Future<void> Function(
    SyncPeer peer,
    String name,
    Stream<List<int>> bytes,
  )?
  onMediaFile;

  /// Stores pairing secrets so this device can also initiate `SyncClient`
  /// (`Sync now` on desktop). Same key convention as `SyncClient`.
  final SecretStore? secrets;

  /// Where the paired devices are kept, and the data of the athlete's own
  /// devices.
  final AppDatabase db;

  /// The database a peer's data lives in; on a coach's computer each
  /// athlete has their own. Without it, everything is in [db].
  final AppDatabase Function(SyncPeer peer)? databaseOf;
  AppDatabase _dataOf(SyncPeer peer) => databaseOf?.call(peer) ?? db;
  final DeviceIdentity identity;
  final String name;
  final int port;
  final Duration offerLifetime;

  HttpServer? _server;
  String? _token;
  var _role = PeerRole.self;
  DateTime? _tokenExpires;
  final _events = StreamController<SyncEvent>.broadcast();

  Stream<SyncEvent> get events => _events.stream;

  /// The port actually bound, which differs from [port] when that was 0.
  int get boundPort => _server!.port;

  Future<void> start() async {
    _server = await HttpServer.bindSecure(
      InternetAddress.anyIPv4,
      port,
      identity.serverContext(),
    );
    syncDebugLog('SyncServer bound port=$boundPort requested=$port');
    _server!.listen(_handle);
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  /// A new pairing code; an earlier one stops working. The device that
  /// pairs with it is the athlete's own, or with [role] an athlete's.
  Future<PairingOffer> offerPairing({
    List<String>? hosts,
    PeerRole role = PeerRole.self,
  }) async {
    _role = role;
    _token = randomToken(16);
    _tokenExpires = DateTime.now().add(offerLifetime);
    return PairingOffer(
      deviceId: identity.deviceId,
      name: name,
      fingerprint: identity.fingerprint,
      hosts: hosts ?? await localAddresses(),
      port: boundPort,
      token: _token!,
    );
  }

  /// Withdraws the current pairing code.
  void cancelPairing() => _token = null;

  Future<void> _handle(HttpRequest request) async {
    final sw = Stopwatch()..start();
    syncDebugLog('_handle ${request.method} ${request.uri.path}');
    try {
      final path = request.uri.path;
      if (path == pairPath && request.method == 'POST') {
        return await _pair(request);
      }
      final peer = await _authenticate(request);
      if (peer == null) {
        return await writeJson(request.response, 401, {
          'error': 'unknown_device',
        });
      }
      switch ((request.method, path)) {
        case ('GET', cursorPath):
          await writeJson(request.response, 200, {
            'epoch': peer.peerLogEpoch,
            'seq': peer.receivedSeq,
            'schema': _dataOf(peer).schemaVersion,
            // Empty: the sender keeps its deletions.
            'holds': await _dataOf(peer).holdsSyncedData(),
          });
        case ('POST', changesPath):
          await _receive(request, peer);
        case ('GET', changesPath):
          await _send(request, peer);
        case ('GET', wantedPath):
          await writeJson(
            request.response,
            200,
            await (wanted?.call(peer) ?? _dataOf(peer).syncWanted()),
          );
        case ('POST', mediaPath) when onMediaFile != null:
          final name = request.uri.queryParameters['name'] ?? '';
          if (!isMediaFileName(name) || request.contentLength > maxMediaBytes) {
            return await writeJson(request.response, 400, {
              'error': 'bad_request',
            });
          }
          await onMediaFile!(peer, name, request.cast<List<int>>());
          await writeJson(request.response, 200, {'ok': true});
        case ('GET', reconcilePath):
          await _reconcile(request, peer);
        case ('POST', extraPath):
          await _receiveExtra(request, peer);
        case ('POST', proPath):
          // Kept as handed over; whoever relies on it checks it.
          final body = await readJson(request, maxBytes: 8 * 1024) as Map;
          final pass = body['pass'];
          await db.setSyncPeerProPass(
            peer.deviceId,
            pass is String && pass.length < 4096 ? pass : null,
          );
          final key = body['key'];
          await onProKey?.call(
            peer,
            key is String && key.length < 512 ? key : null,
          );
          _events.add(ProPassReceived(peer));
          await writeJson(request.response, 200, {'ok': true});
        case ('POST', personPath) when person != null:
          final body = await readJson(request, maxBytes: 256 * 1024) as Map;
          final answer = await person!.answer(peer, body);
          // The person whose device the peer is, once it says.
          if (body['list'] case final Map list) {
            final person = DeviceList.verified(list.cast<String, dynamic>());
            if (person != null && person.person != peer.person) {
              await db.setSyncPeerPerson(peer.deviceId, person.person);
            }
          }
          await writeJson(request.response, 200, answer);
        case ('DELETE', pairPath):
          await db.removeSyncPeer(peer.deviceId);
          _events.add(PeerUnpaired(peer));
          await writeJson(request.response, 200, {});
        default:
          await writeJson(request.response, 404, {'error': 'bad_request'});
      }
    } on FormatException catch (e) {
      syncDebugLog(
        '_handle 400 FormatException ${request.method} ${request.uri.path} $e ms=${sw.elapsedMilliseconds}',
      );
      await writeJson(request.response, 400, {'error': 'bad_request'});
    } on TypeError catch (e) {
      syncDebugLog(
        '_handle 400 TypeError ${request.method} ${request.uri.path} $e ms=${sw.elapsedMilliseconds}',
      );
      await writeJson(request.response, 400, {'error': 'bad_request'});
    } on Object catch (e) {
      syncDebugLog(
        '_handle 500 ${request.method} ${request.uri.path} $e ms=${sw.elapsedMilliseconds}',
      );
      await writeJson(request.response, 500, {'error': 'failed'});
    }
  }

  Future<void> _pair(HttpRequest request) async {
    final body = await readJson(request, maxBytes: 16 * 1024) as Map;
    final device = body['device'] as Map;
    final valid =
        _token != null &&
        body['token'] == _token &&
        DateTime.now().isBefore(_tokenExpires!);
    if (!valid) {
      return writeJson(request.response, 403, {'error': 'token'});
    }
    _token = null; // one device per code
    final secret = randomToken(32);
    final peer = SyncPeer(
      deviceId: device['id'] as String,
      name: device['name'] as String,
      fingerprint: device['fingerprint'] as String,
      pairedAt: DateTime.now(),
      // What this device would send back; the first release sends nothing.
      categories: _athleteCategories,
      secretHash: sha256Hex(secret),
      role: _role,
    );
    await db.saveSyncPeer(peer);
    await secrets?.write(_secretKey(peer.deviceId), secret);
    _events.add(PeerPaired(peer));
    await writeJson(request.response, 200, {
      'device': {'id': identity.deviceId, 'name': name},
      'secret': secret,
    });
  }

  Future<SyncPeer?> _authenticate(HttpRequest request) async {
    final id = request.headers.value(deviceHeader);
    final auth = request.headers.value(HttpHeaders.authorizationHeader);
    if (id == null || auth == null || !auth.startsWith('Bearer ')) {
      syncDebugLog('_authenticate MISSING id=$id auth=${auth != null}');
      return null;
    }
    final peer = await db.syncPeer(id);
    final hash = peer?.secretHash;
    if (hash == null || !_equal(hash, sha256Hex(auth.substring(7)))) {
      syncDebugLog(
        '_authenticate UNKNOWN_DEVICE id=$id hasPeer=${peer != null} hasHash=${hash != null}',
      );
      return null;
    }
    syncDebugLog('_authenticate OK id=$id');
    return peer;
  }

  Future<void> _receive(HttpRequest request, SyncPeer peer) async {
    final body = await readJson(request, maxBytes: 256 << 20) as Map;
    final data = _dataOf(peer);
    // An older phone is fine: what it lacks it does not send. A newer one
    // may send what this version cannot keep.
    if ((body['schema'] as int) > data.schemaVersion) {
      return writeJson(request.response, 409, {
        'error': 'schema',
        'schema': data.schemaVersion,
      });
    }
    final epoch = body['epoch'] as String;
    final changes = [
      for (final c in body['changes'] as List)
        SyncChange.fromJson((c as Map).cast<String, Object?>()),
    ];
    // A page that does not continue where the last one ended would leave a
    // gap; the sender asks for the cursor again.
    final from = body['from'] as int;
    final expected = epoch == peer.peerLogEpoch ? peer.receivedSeq : 0;
    if (from != expected) {
      return writeJson(request.response, 409, {
        'error': 'cursor',
        'epoch': peer.peerLogEpoch,
        'seq': peer.receivedSeq,
      });
    }
    // A new log from the phone resends what it has; what it dropped would
    // stay here, so what came from that phone starts again.
    final restarted =
        peer.peerLogEpoch != null && epoch != peer.peerLogEpoch && from == 0;
    if (restarted) await data.clearSyncedData(origin: peer.deviceId);
    final scopes = await db.syncScopesOf(peer);
    await data.applySyncChanges(
      [
        for (final c in changes)
          if (scopes.contains(c.category)) c,
      ],
      fromDevice: peer.deviceId,
      ownOrigins: _own,
    );
    // After the changes: a crash in between sends them again, and taking a
    // change twice changes nothing.
    await db.setSyncPeerCursor(
      peer.deviceId,
      epoch,
      changes.isEmpty ? from : changes.last.seq,
    );
    await db.setSyncPeerSynced(peer.deviceId, DateTime.now());
    _events.add(
      ChangesReceived(
        peer,
        changes.length,
        done: body['done'] as int?,
        total: body['total'] as int?,
      ),
    );
    await writeJson(request.response, 200, {
      'seq': changes.isEmpty ? from : changes.last.seq,
    });
  }

  /// Content asked for, outside the log's order: no cursor moves.
  Future<void> _receiveExtra(HttpRequest request, SyncPeer peer) async {
    final body = await readJson(request, maxBytes: 256 << 20) as Map;
    final data = _dataOf(peer);
    if ((body['schema'] as int) > data.schemaVersion) {
      return writeJson(request.response, 409, {'error': 'schema'});
    }
    final changes = [
      for (final c in body['changes'] as List)
        SyncChange.fromJson((c as Map).cast<String, Object?>()),
    ];
    final scopes = await db.syncScopesOf(peer);
    final taken = [
      for (final c in changes)
        if (scopes.contains(c.category)) c,
    ];
    await data.applySyncChanges(
      taken,
      fromDevice: peer.deviceId,
      ownOrigins: _own,
    );
    _events.add(ChangesReceived(peer, taken.length));
    await writeJson(request.response, 200, {'taken': taken.length});
  }

  /// Reconciles activity counts/checksums between the two devices. If they
  /// differ, the desktop resets its received cursor so the phone resends
  /// everything on the next sync.
  Future<void> _reconcile(HttpRequest request, SyncPeer peer) async {
    final data = _dataOf(peer);
    // Compute this device's count + checksum of activity records.
    final rows = await data
        .customSelect(
          'SELECT activity_id FROM activity_records ORDER BY activity_id',
        )
        .get();
    final ids = [for (final r in rows) r.read<String>('activity_id')];
    final count = ids.length;
    // Simple checksum: XOR of hashCodes, combined with count.
    var checksum = count;
    for (final id in ids) {
      checksum = (checksum * 31 + id.hashCode) & 0x7FFFFFFFFFFFFFFF;
    }
    final clientCount = int.tryParse(
      request.uri.queryParameters['count'] ?? '',
    );
    final clientChecksum = request.uri.queryParameters['checksum'] ?? '';
    final match = clientCount == count && clientChecksum == '$checksum';
    if (!match) {
      syncDebugLog(
        '_reconcile MISMATCH peer=${peer.deviceId} '
        'client=$clientCount/$clientChecksum server=$count/$checksum '
        '-> reset cursor',
      );
      await db.setSyncPeerCursor(peer.deviceId, peer.peerLogEpoch ?? "", 0);
    } else {
      syncDebugLog('_reconcile OK peer=${peer.deviceId} count=$count');
    }
    await writeJson(request.response, 200, {
      'match': match,
      'count': count,
      'checksum': '$checksum',
    });
  }

  /// What this device has that [peer] does not: its own changes and those
  /// of other devices, never the peer's own. A cursor from another log
  /// epoch starts again at 0.
  Future<void> _send(HttpRequest request, SyncPeer peer) async {
    final q = request.uri.queryParameters;
    final data = _dataOf(peer);
    final epoch = await data.syncLogEpoch();
    final after = q['epoch'] == epoch ? int.tryParse(q['after'] ?? '') ?? 0 : 0;
    final limit = (int.tryParse(q['limit'] ?? '') ?? 200).clamp(1, 1000);
    final changes = await data.syncChangesSince(
      after,
      limit: limit,
      categories: await db.syncScopesOf(peer),
      exceptOrigin: peer.deviceId,
      exceptOrigins: _theirs(peer),
    );
    // This person's own phone has what it asks after: the relay need not
    // bring that again.
    final mine = person?.identity()?.personId;
    if (mine != null && peer.person == mine && after > 0) {
      await data.raiseRelayCursor(mine, after);
    }
    await writeJson(request.response, 200, {
      'epoch': epoch,
      'from': after,
      'changes': [for (final c in changes) c.toJson()],
    });
  }

  /// This computer's own names in origins: nearby, and through the relay.
  Set<String> get _own => {
    identity.deviceId,
    if (person?.identity() case final me?) relayOrigin(me.deviceId),
  };

  /// What [peer] made, under the names it reached here through the relay:
  /// when it is this person's own phone, not sent back to it.
  Set<String> _theirs(SyncPeer peer) {
    final me = person?.identity();
    if (me == null || peer.person != me.personId) return const {};
    return {
      for (final d in me.list.devices)
        if (d.id != me.deviceId) relayOrigin(d.id),
    };
  }

  static bool _equal(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }
}

/// Everything of the athlete's own; the coach's tables have their own phase.
final _athleteCategories = {...SyncCategory.values}..remove(SyncCategory.coach);

/// This device's IPv4 addresses on local networks, private ranges first.
Future<List<String>> localAddresses() async {
  final all = [
    for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4))
      for (final a in i.addresses)
        if (!a.isLoopback && !a.isLinkLocal) a.address,
  ];
  bool private(String a) =>
      a.startsWith('192.168.') ||
      a.startsWith('10.') ||
      RegExp(r'^172\.(1[6-9]|2\d|3[01])\.').hasMatch(a);
  return [...all.where(private), ...all.where((a) => !private(a))];
}

String _secretKey(String deviceId) => 'fjelia.sync.secret.$deviceId';
