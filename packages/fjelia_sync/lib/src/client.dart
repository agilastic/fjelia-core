import 'dart:async';
import 'dart:convert';
import 'dart:developer' show log;
import 'dart:io';

import 'package:fjelia_core/services/sync/pairing.dart';
import 'package:fjelia_core/services/sync/sync_change.dart';
import 'package:fjelia_core/services/sync/sync_tables.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_data/sync.dart';
import 'package:fjelia_data/sync_debug.dart';

import 'identity/change_relay.dart' show relayOrigin;
import 'identity.dart';
import 'identity/device_list.dart';
import 'identity/introduce.dart';
import 'protocol.dart';

/// The connecting side: the phone. It pairs by a scanned code and sends its
/// changes to the paired device.
class SyncClient {
  SyncClient({
    required this.db,
    required this.identity,
    required this.name,
    required this.secrets,
    this.pageSize = 200,
    this.timeout = const Duration(seconds: 4),
    this.locator,
    this.proPass,
    this.proKey,
    this.person,
    this.mediaFile,
  });

  /// This device's person, introduced to the computer at each sync.
  final PersonSide? person;

  /// The file of a photo or video by its name, when this device has it;
  /// the peer asks for those it lacks (`wanted['media']`).
  final Future<File?> Function(String name)? mediaFile;

  /// The FjeliaPro pass to hand to the computer, when this phone has one.
  final Future<String?> Function()? proPass;

  /// The subscription's own key for FjeliaPro AI, for [peer]: only when it
  /// is this person's own computer (never a coach's), else null.
  final Future<String?> Function(SyncPeer peer)? proKey;

  final AppDatabase db;
  final DeviceIdentity identity;
  final String name;
  final SecretStore secrets;
  final int pageSize;
  final Duration timeout;

  /// Finds a paired device whose address changed, such as by Bonjour.
  final PeerLocator? locator;

  static String _secretKey(String deviceId) => 'fjelia.sync.secret.$deviceId';

  /// This device's own names in origins: nearby, and through the relay.
  /// What comes back under them is its own and not taken again.
  Set<String> get _own => {
    identity.deviceId,
    if (person?.identity() case final me?) relayOrigin(me.deviceId),
  };

  /// What [peer] made, under the names it reached here through the relay:
  /// when it is this person's own computer, not sent back to it.
  Set<String> _theirs(SyncPeer peer) {
    final me = person?.identity();
    if (me == null || peer.person != me.personId) return const {};
    return {
      for (final d in me.list.devices)
        if (d.id != me.deviceId) relayOrigin(d.id),
    };
  }

  /// Pairs with the device that showed [offer], trying its addresses in
  /// order. Only a device with the code's certificate is accepted.
  Future<SyncPeer> pair(PairingOffer offer) async {
    syncDebugLog(
      'pair START device=${offer.deviceId} hosts=${offer.hosts} port=${offer.port}',
    );
    Object? lastError;
    for (final host in offer.hosts) {
      final client = _client(offer.fingerprint);
      try {
        final body = await _send(
          client,
          'POST',
          Uri(scheme: 'https', host: host, port: offer.port, path: pairPath),
          {
            'token': offer.token,
            'device': {
              'id': identity.deviceId,
              'name': name,
              'fingerprint': identity.fingerprint,
            },
          },
        );
        final device = body['device'] as Map;
        if (device['id'] != offer.deviceId) {
          throw const SyncRefused(403, 'unknown_device');
        }
        await secrets.write(
          _secretKey(offer.deviceId),
          body['secret'] as String,
        );
        final peer = SyncPeer(
          deviceId: offer.deviceId,
          name: device['name'] as String,
          fingerprint: offer.fingerprint,
          pairedAt: DateTime.now(),
          categories: {...SyncCategory.values}..remove(SyncCategory.coach),
          address: '$host:${offer.port}',
        );
        await db.saveSyncPeer(peer);
        syncDebugLog('pair OK device=${peer.deviceId} address=${peer.address}');
        return peer;
      } on SyncRefused {
        rethrow; // the device answered: another address will not help
      } on Object catch (e) {
        lastError = e;
        syncDebugLog('pair address failed host=$host error=$e');
      } finally {
        client.close(force: true);
      }
    }
    syncDebugLog('pair FAILED lastError=$lastError');
    throw lastError ?? StateError('no address');
  }

  /// Sends [peer] every change it does not have yet and returns how many.
  /// [onPage] reports the number sent so far. When the peer is not at its
  /// last address any more, [locator] finds it by its device id and the new
  /// address is kept.
  Future<int> push(SyncPeer peer, {void Function(int sent)? onPage}) async =>
      (await sync(peer, onPage: onPage, pull: false)).sent;

  /// Sends [peer] what it does not have, then takes what it has that this
  /// device does not: changes made there, never this device's own coming
  /// back. With [pull] false it only sends.
  Future<SyncResult> sync(
    SyncPeer peer, {
    void Function(int sent)? onPage,
    void Function(int sent, int total)? onProgress,
    bool pull = true,
  }) async {
    final sw = Stopwatch()..start();
    syncDebugLog(
      'sync START device=${peer.deviceId} name=${peer.name} known=${peer.address} pull=$pull',
    );
    try {
      final secret = await secrets.read(_secretKey(peer.deviceId));
      if (secret == null) throw const SyncRefused(401, 'unknown_device');
      final known = peer.address;
      if (known != null) {
        try {
          final r = await _exchange(
            known,
            peer,
            secret,
            onPage,
            onProgress,
            pull,
          );
          syncDebugLog(
            'sync OK device=${peer.deviceId} sent=${r.sent} received=${r.received} ms=${sw.elapsedMilliseconds}',
          );
          return r;
        } on SyncRefused catch (e) {
          syncDebugLog('sync SyncRefused device=${peer.deviceId} $e');
          rethrow; // the peer answered
        } on Object catch (e) {
          syncDebugLog(
            'sync known-address failed device=${peer.deviceId} known=$known error=$e -> Bonjour locator',
          );
          if (locator == null) rethrow;
          log('[Sync] ${peer.name} not at $known ($e), looking for it');
        }
      }
      syncDebugLog('sync Bonjour locate device=${peer.deviceId}');
      final found = await locator?.locate(peer.deviceId);
      syncDebugLog('sync Bonjour found=$found known=$known');
      if (found == null) {
        throw SocketException('${peer.name} is not on this network');
      }
      if (found == known) {
        throw SocketException('${peer.name} is not on this network');
      }
      final host = _hostOf(found);
      final knownHost = known == null ? null : _hostOf(known);
      if ((host.startsWith('fe80:') || host.contains('%')) &&
          knownHost != null &&
          !knownHost.startsWith('fe80:') &&
          !knownHost.contains('%')) {
        throw SocketException('${peer.name} is not on this network');
      }
      await db.setSyncPeerAddress(peer.deviceId, found);
      final r = await _exchange(found, peer, secret, onPage, onProgress, pull);
      syncDebugLog(
        'sync OK (located) device=${peer.deviceId} sent=${r.sent} received=${r.received} ms=${sw.elapsedMilliseconds}',
      );
      return r;
    } on Object catch (e) {
      syncDebugLog(
        'sync FAILED device=${peer.deviceId} ms=${sw.elapsedMilliseconds} error=$e',
      );
      rethrow;
    }
  }

  Future<SyncResult> _exchange(
    String address,
    SyncPeer peer,
    String secret,
    void Function(int sent)? onPage,
    void Function(int sent, int total)? onProgress,
    bool pull,
  ) async {
    final base = Uri.parse('https://$address');
    syncDebugLog(
      'exchange START address=$address device=${peer.deviceId} pull=$pull',
    );
    final client = _client(peer.fingerprint);
    final headers = {
      deviceHeader: identity.deviceId,
      HttpHeaders.authorizationHeader: 'Bearer $secret',
    };
    try {
      // Meeting the computer's person first: it decides where the changes
      // go on a coach's computer and what a link shares. An older computer
      // does not know how.
      if (await person?.hello() case final hello?) {
        try {
          final answer = await _send(
            client,
            'POST',
            base.replace(path: personPath),
            hello,
            headers,
          );
          // The person whose device the computer is.
          if (answer['list'] case final Map list) {
            final of = DeviceList.verified(list.cast<String, dynamic>());
            if (of != null && of.person != peer.person) {
              await db.setSyncPeerPerson(peer.deviceId, of.person);
            }
          }
          // A few rounds at most: joining, or proposing a link and taking
          // the coach's signature.
          var next = await person!.met(answer, sharing: peer.categories);
          for (var round = 0; next != null && round < 3; round++) {
            final reply = await _send(
              client,
              'POST',
              base.replace(path: personPath),
              next,
              headers,
            );
            next = await person!.met(reply, sharing: peer.categories);
          }
        } on SyncRefused {
          // Older computer.
        }
      }
      final epoch = await db.syncLogEpoch();
      final cursor = await _send(
        client,
        'GET',
        base.replace(path: cursorPath),
        null,
        headers,
      );
      // A computer on an older version could not keep what this one sends.
      if ((cursor['schema'] as int) < db.schemaVersion) {
        throw const SyncRefused(409, 'schema');
      }
      var from = cursor['epoch'] == epoch ? cursor['seq'] as int : 0;
      var sent = 0;
      // This person's own computer: the relay to it starts where it stands
      // nearby, the first time, and is past what it has.
      final mine = person?.identity()?.personId;
      final own =
          mine != null && (await db.syncPeer(peer.deviceId))?.person == mine
          ? mine
          : null;
      if (own != null) {
        if (await db.hasRelayCursor(own)) {
          await db.raiseRelayCursor(own, from);
        } else {
          await db.setRelayCursor(own, from);
        }
      }
      syncDebugLog(
        'exchange cursor epochMatch=${cursor['epoch'] == epoch} '
        'from=${cursor['epoch'] == epoch ? cursor['seq'] : 0} schema=${cursor['schema']} ours=${db.schemaVersion}',
      );
      // A link with the computer's person decides, as just agreed above.
      final scopes = await db.syncScopesOf(
        await db.syncPeer(peer.deviceId) ?? peer,
      );
      // A computer that has nothing yet (newly paired, empty) has nothing
      // to delete: the deletions stay home.
      // Deletions after the last record sent still go: the receiver's
      // cursor cannot pass them otherwise.
      var fresh =
          from == 0 &&
          cursor['epoch'] == null &&
          switch (cursor['holds']) {
            // The computer says whether it holds anything sent to it.
            final bool holds => !holds,
            // An older one: nothing through the relay either.
            _ => own == null || await db.relayCursor(own) == 0,
          };
      var total = await db.syncPendingCount(
        from,
        categories: scopes,
        exceptOrigin: peer.deviceId,
        exceptOrigins: _theirs(peer),
        withDeletes: !fresh,
      );
      onProgress?.call(0, total);
      syncDebugLog('exchange push total=$total scopes=$scopes');
      while (true) {
        final page = await db.syncChangesSince(
          from,
          limit: pageSize,
          categories: scopes,
          exceptOrigin: peer.deviceId,
          exceptOrigins: _theirs(peer),
          withDeletes: !fresh,
        );
        if (page.isEmpty && fresh) {
          fresh = false;
          total += await db.syncPendingCount(
            from,
            categories: scopes,
            exceptOrigin: peer.deviceId,
            exceptOrigins: _theirs(peer),
          );
          continue;
        }
        if (page.isEmpty) break;
        await _send(client, 'POST', base.replace(path: changesPath), {
          'schema': db.schemaVersion,
          'epoch': epoch,
          'from': from,
          'changes': [for (final c in page) c.toJson()],
          // For the receiver's progress: how far, of how many.
          'done': sent + page.length,
          'total': total,
        }, headers);
        from = page.last.seq;
        // This person's own computer has it now: should the network go,
        // the relay goes on from here, not from the start.
        if (own != null) await db.raiseRelayCursor(own, from);
        sent += page.length;
        onPage?.call(sent);
        onProgress?.call(sent, total);
      }
      // How far this log went there: its deletions can go once every
      // device has them.
      await db.setSyncPeerSent(peer.deviceId, epoch, from);
      syncDebugLog('exchange pushed sent=$sent');
      // FjeliaPro for the computer. One that does not know the path yet
      // (an older version) is not a failed sync.
      if (await proPass?.call() case final pass?) {
        try {
          await _send(client, 'POST', base.replace(path: proPath), {
            'pass': pass,
            'key': ?await proKey?.call(peer),
          }, headers);
        } on SyncRefused {
          // Older computer.
        }
      }
      // What the peer asked for that is only sent on request.
      final wanted = await _send(
        client,
        'GET',
        base.replace(path: wantedPath),
        null,
        headers,
      );
      final ecg = [
        for (final id in (wanted['ecg'] as List? ?? const [])) '$id',
      ];
      if (ecg.isNotEmpty && scopes.contains(SyncCategory.ecg)) {
        final extra = await db.syncChangesFor('ecg_sample_chunks', ecg);
        for (var i = 0; i < extra.length; i += pageSize) {
          await _send(client, 'POST', base.replace(path: extraPath), {
            'schema': db.schemaVersion,
            'changes': [
              for (final c in extra.skip(i).take(pageSize)) c.toJson(),
            ],
          }, headers);
        }
        sent += extra.length;
      }
      // Photos' and videos' files the peer lacks, one by one as they are;
      // a computer that does not take them yet is no failed sync.
      final media = [
        for (final n in (wanted['media'] as List? ?? const [])) '$n',
      ];
      if (media.isNotEmpty &&
          scopes.contains(SyncCategory.media) &&
          mediaFile != null) {
        for (final name in media) {
          if (!isMediaFileName(name)) continue;
          final file = await mediaFile!(name);
          if (file == null || !await file.exists()) continue;
          try {
            await _upload(client, base, name, file, headers);
          } on SyncRefused {
            break;
          }
        }
      }
      if (!pull) {
        await db.setSyncPeerSynced(peer.deviceId, DateTime.now());
        // Reconcile even on push-only syncs.
        try {
          final ids = await db
              .customSelect(
                'SELECT activity_id FROM activity_records ORDER BY activity_id',
              )
              .get();
          var checksum = ids.length;
          for (final r in ids) {
            checksum =
                (checksum * 31 + r.read<String>('activity_id').hashCode) &
                0x7FFFFFFFFFFFFFFF;
          }
          await reconcile(peer, count: ids.length, checksum: '$checksum');
        } on Object catch (e) {
          syncDebugLog('reconcile call failed: $e');
        }
        return SyncResult(sent: sent, received: 0);
      }

      // What the peer has: from where this device left off in its log.
      final known = await db.syncPeer(peer.deviceId);
      var after = known?.receivedSeq ?? 0;
      var theirEpoch = known?.peerLogEpoch;
      var received = 0;
      while (true) {
        final page = await _send(
          client,
          'GET',
          base.replace(
            path: changesPath,
            queryParameters: {
              'after': '$after',
              'epoch': ?theirEpoch,
              'limit': '$pageSize',
            },
          ),
          null,
          headers,
        );
        theirEpoch = page['epoch'] as String;
        after = page['from'] as int;
        final changes = [
          for (final c in page['changes'] as List)
            SyncChange.fromJson((c as Map).cast<String, Object?>()),
        ];
        if (changes.isEmpty) {
          await db.setSyncPeerCursor(peer.deviceId, theirEpoch, after);
          await db.setSyncPeerSynced(peer.deviceId, DateTime.now());
          syncDebugLog('exchange pull END received=$received after=$after');
          // Reconcile: compare activity counts/checksums. On mismatch the
          // peer resets its cursor so the next sync resends everything.
          try {
            final ids = await db
                .customSelect(
                  'SELECT activity_id FROM activity_records ORDER BY activity_id',
                )
                .get();
            var checksum = ids.length;
            for (final r in ids) {
              checksum =
                  (checksum * 31 + r.read<String>('activity_id').hashCode) &
                  0x7FFFFFFFFFFFFFFF;
            }
            await reconcile(peer, count: ids.length, checksum: '$checksum');
          } on Object catch (e) {
            syncDebugLog('reconcile call failed: $e');
          }
          return SyncResult(sent: sent, received: received);
        }
        received += await db.applySyncChanges(
          [
            for (final c in changes)
              if (scopes.contains(c.category)) c,
          ],
          fromDevice: peer.deviceId,
          ownOrigins: _own,
        );
        after = changes.last.seq;
        await db.setSyncPeerCursor(peer.deviceId, theirEpoch, after);
      }
    } finally {
      client.close(force: true);
    }
  }

  /// Reconciles activity counts/checksums with the peer. Returns true if
  /// they match. On mismatch, the peer (desktop) resets its cursor so the
  /// next sync resends everything.
  Future<bool> reconcile(
    SyncPeer peer, {
    required int count,
    required String checksum,
  }) async {
    final secret = await secrets.read(_secretKey(peer.deviceId));
    if (secret == null) {
      syncDebugLog('reconcile SKIP no secret peer=${peer.deviceId}');
      return true; // can't reconcile, skip
    }
    final client = _client(peer.fingerprint);
    try {
      syncDebugLog(
        'reconcile START peer=${peer.deviceId} count=$count checksum=$checksum',
      );
      final uri = Uri.parse(
        'https://${peer.address}$reconcilePath',
      ).replace(queryParameters: {'count': '$count', 'checksum': checksum});
      final response = await _send(client, 'GET', uri, null, {
        deviceHeader: identity.deviceId,
        HttpHeaders.authorizationHeader: 'Bearer $secret',
      });
      final match = response['match'] as bool? ?? true;
      syncDebugLog(
        'reconcile RESULT peer=${peer.deviceId} match=$match '
        'serverCount=${response['count']} serverChecksum=${response['checksum']}',
      );
      return match;
    } on Object catch (e) {
      syncDebugLog('reconcile FAILED peer=${peer.deviceId} error=$e');
      return true; // reconcile failure is non-fatal
    } finally {
      client.close(force: true);
    }
  }

  /// Ends the pairing on both devices; this device forgets it even when the
  /// other one cannot be reached.
  Future<void> unpair(SyncPeer peer) async {
    final secret = await secrets.read(_secretKey(peer.deviceId));
    final client = _client(peer.fingerprint);
    try {
      if (secret != null && peer.address != null) {
        await _send(
          client,
          'DELETE',
          Uri.parse('https://${peer.address}$pairPath'),
          null,
          {
            deviceHeader: identity.deviceId,
            HttpHeaders.authorizationHeader: 'Bearer $secret',
          },
        );
      }
    } on Object {
      // Unreachable: the other device keeps a pairing it can remove itself.
    } finally {
      client.close(force: true);
      await secrets.delete(_secretKey(peer.deviceId));
      await db.removeSyncPeer(peer.deviceId);
    }
  }

  /// A client that trusts exactly the certificate with [fingerprint].
  HttpClient _client(String fingerprint) =>
      HttpClient(context: SecurityContext(withTrustedRoots: false))
        ..connectionTimeout = timeout
        ..badCertificateCallback = (cert, host, port) =>
            fingerprintOfDer(cert.der) == fingerprint;

  /// Sends [file] as [name] to [mediaPath], streamed: a video can be large.
  Future<void> _upload(
    HttpClient client,
    Uri base,
    String name,
    File file,
    Map<String, String> headers,
  ) async {
    final request = await client.openUrl(
      'POST',
      base.replace(path: mediaPath, queryParameters: {'name': name}),
    );
    headers.forEach(request.headers.set);
    request.headers.contentType = ContentType.binary;
    request.contentLength = await file.length();
    await request.addStream(file.openRead());
    final response = await request.close().timeout(const Duration(minutes: 10));
    await response.drain<void>();
    syncDebugLog('upload $name status=${response.statusCode}');
    if (response.statusCode != 200) {
      throw SyncRefused(response.statusCode, 'media');
    }
  }

  Future<Map<String, Object?>> _send(
    HttpClient client,
    String method,
    Uri uri,
    Object? body, [
    Map<String, String> headers = const {},
  ]) async {
    final sw = Stopwatch()..start();
    final safeUri = Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.port,
      path: uri.path,
    );
    syncDebugLog('_send START $method $safeUri');
    try {
      final request = await client.openUrl(method, uri);
      headers.forEach(request.headers.set);
      if (body != null) {
        request.headers
          ..contentType = ContentType.json
          ..set(HttpHeaders.contentEncodingHeader, 'gzip');
        request.add(gzip.encode(utf8.encode(jsonEncode(body))));
      }
      final response = await request.close().timeout(
        const Duration(seconds: 10),
      );
      final text = await response.transform(utf8.decoder).join();
      final json = text.isEmpty
          ? <String, Object?>{}
          : (jsonDecode(text) as Map).cast<String, Object?>();
      syncDebugLog(
        '_send END $method $safeUri status=${response.statusCode} ms=${sw.elapsedMilliseconds}',
      );
      if (response.statusCode != 200) {
        throw SyncRefused(
          response.statusCode,
          json['error'] as String? ?? 'bad_request',
        );
      }
      return json;
    } on Object catch (e) {
      syncDebugLog(
        '_send ERROR $method $safeUri ms=${sw.elapsedMilliseconds} error=$e',
      );
      rethrow;
    }
  }
}

String _hostOf(String addressPort) {
  if (addressPort.startsWith('[')) {
    final end = addressPort.indexOf(']');
    return end == -1 ? addressPort : addressPort.substring(1, end);
  }
  final i = addressPort.lastIndexOf(':');
  return i == -1 ? addressPort : addressPort.substring(0, i);
}

/// What one sync moved.
class SyncResult {
  const SyncResult({required this.sent, required this.received});
  final int sent;

  /// Changes taken from the peer; a change older than this device's own
  /// edit of the same record is not counted.
  final int received;
}
