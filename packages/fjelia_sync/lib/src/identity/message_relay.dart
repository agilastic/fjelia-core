/// Messages through the relay: the outbox goes to every device of every
/// member (and to the person's own other devices), and what arrives is
/// opened, checked and stored.
library;

import 'dart:convert';
import 'dart:isolate';

import 'package:fjelia_core/services/messaging/thread_event.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_data/messages.dart';
import 'package:fjelia_data/sync_debug.dart';

import '../identity.dart' show SecretStore;
import 'device_list.dart';
import 'change_relay.dart';
import 'crypto.dart' show KeyPair;
import 'envelope.dart';
import 'link_book.dart';
import 'person.dart';
import 'relay_client.dart';

class MessageRelay {
  MessageRelay(
    this.db,
    this.me,
    this.relay,
    this.store, {
    this.links,
    this.changes,
  });

  final AppDatabase db;
  final PersonIdentity me;
  final RelayClient relay;
  final SecretStore store;

  /// Where link records go and come from; without it only messages pass.
  final LinkBook? links;

  /// The change log between linked people; without it no training data
  /// passes.
  final ChangeRelay? changes;

  static const _taken = 'fjelia.identity.relay_taken';

  /// Sends what waits, then takes what arrived. Returns the events taken.
  /// Throws [RelayError] or a socket error when the relay cannot be
  /// reached; nothing is lost, the next run goes on.
  ///
  /// [receiveWait] is HTTP long-polling for the final receive ([Duration.zero]
  /// returns at once). With [receive] false only what waits here goes out:
  /// for an app whose [listen] loop does the receiving meanwhile, so a
  /// message written now goes out now, not after the poll. With [data]
  /// false the training data of the change log waits (for an app that sends
  /// it after its sync); asks for recordings and their answers still go.
  Future<int> run({
    Duration receiveWait = Duration.zero,
    bool receive = true,
    bool data = true,
  }) async {
    _lists.clear(); // a person's devices may have changed since
    syncDebugLog('[Relay] run receive=$receive data=$data');
    await _uploadListIfNew();
    await relay.signIn(me);
    await send();
    await sendLinks();
    await sendChanges(data: data);
    return receive ? this.receive(wait: receiveWait) : 0;
  }

  /// Only takes what arrives, holding up to [wait] for it (HTTP
  /// long-polling): what an open app repeats, without sending or uploading
  /// anything each time.
  Future<int> listen({Duration wait = const Duration(seconds: 25)}) async {
    _lists.clear();
    await _uploadListIfNew();
    await relay.signIn(me);
    return receive(wait: wait);
  }

  static const _uploaded = 'fjelia.identity.relay_list_uploaded';

  /// The device list goes up when it changed, and once a day besides (so a
  /// relay that lost it gets it back); not on every run.
  Future<void> _uploadListIfNew() async {
    final day = DateTime.now().toUtc().toIso8601String().substring(0, 10);
    final mark = '${me.personId}:${me.list.version}:$day';
    if (await store.read(_uploaded) == mark) return;
    await relay.uploadList(me.signedList);
    await store.write(_uploaded, mark);
  }

  /// What each link shares that the other person does not have yet
  /// ([data] false: only asks for recordings and their answers).
  Future<int> sendChanges({bool data = true}) async {
    final relayed = changes;
    if (relayed == null) return 0;
    var seq = DateTime.now().millisecondsSinceEpoch;
    Future<void> sendOne(Set<String> people, Object payload) async {
      final recipients = <Recipient>[
        for (final person in people)
          for (final d in (await devicesOf(person))?.devices ?? const [])
            if (d.id != me.deviceId) (device: d.id, encKey: d.encKey),
      ];
      if (recipients.isEmpty) return;
      // Sealed in an isolate of its own: a first share is pages of
      // 100 KB, and encrypting them here would stall the app's frames.
      final sealed = await _sealApart(
        senderSign: me.deviceSign,
        person: me.personId,
        seq: seq++,
        payload: payload,
        recipients: recipients,
      );
      // A coach's change to an athlete's plan rings the athlete; the
      // athlete's own data never does.
      final athlete = switch (payload) {
        {'changes': {'athlete': final String a}} => a,
        _ => null,
      };
      await relay.send(
        sealed,
        alert: athlete != null && athlete != me.personId
            ? RelayAlert.plan
            : RelayAlert.none,
      );
    }

    await relayed.sendWants(sendOne);
    return relayed.sendAll(devicesOf: devicesOf, send: sendOne, data: data);
  }

  /// Link records (invitations answered, agreements, sharing, ends) to
  /// every device of the people they are for; one whose people's devices
  /// are not known yet waits.
  Future<void> sendLinks() async {
    final book = links;
    if (book == null) return;
    var seq = DateTime.now().millisecondsSinceEpoch;
    for (final o in await book.outbox()) {
      final recipients = <Recipient>[];
      var unknown = false;
      for (final person in o.people) {
        final list = await devicesOf(person);
        if (list == null) {
          unknown = true;
          break;
        }
        for (final d in list.devices) {
          if (d.id != me.deviceId) {
            recipients.add((device: d.id, encKey: d.encKey));
          }
        }
      }
      if (unknown) continue;
      if (recipients.isNotEmpty) {
        await relay.send(
          sealEnvelope(
            senderSign: me.deviceSign,
            person: me.personId,
            seq: seq++,
            payload: {'link_record': o.record},
            recipients: recipients,
          ),
        );
      }
      await book.sent(o.id);
    }
  }

  /// Lists already fetched in this run: one look per person, not one per
  /// envelope.
  final _lists = <String, Future<DeviceList?>>{};

  /// The devices of [person]: their newest list from the relay (once per
  /// run), checked against their person id, kept when newer than the one
  /// known.
  Future<DeviceList?> devicesOf(String person) =>
      _lists[person] ??= _devicesOf(person);

  Future<DeviceList?> _devicesOf(String person) async {
    if (person == me.personId) return me.list;
    final known = (await db.people())
        .where((p) => p.person == person)
        .firstOrNull;
    var list = known?.deviceList == null
        ? null
        : DeviceList.verified(
            jsonDecode(known!.deviceList!) as Map<String, dynamic>,
            person: person,
          );
    final fresh = await relay.list(person);
    if (fresh != null) {
      final next = DeviceList.newer(list, fresh);
      if (next != null && !identical(next, list)) {
        list = next;
        if (known != null) {
          await db.savePerson(
            MessagePerson(
              person: person,
              name: known.name,
              role: known.role,
              deviceList: jsonEncode(fresh),
              listVersion: next.version,
            ),
          );
        }
      }
    }
    return list;
  }

  Future<void> send() async {
    // A new message in the same thread still needs every device, even if
    // an older message only waits for one device to make room.
    final batches = <(String, String), List<ThreadEvent>>{};
    for (final item in await db.pendingMessages()) {
      final key = (item.event.thread, jsonEncode(item.queued));
      (batches[key] ??= []).add(item.event);
    }
    var seq = DateTime.now().millisecondsSinceEpoch;
    for (final entry in batches.entries) {
      final events = entry.value;
      final queued = (jsonDecode(entry.key.$2) as List).cast<String>().toSet();
      final state = await db.thread(events.first.thread);
      if (state == null) continue;
      // Members now, those removed by these events (they learn it), and
      // this person's own other devices.
      final people = {
        ...state.members.keys,
        for (final e in events)
          if (e.type == EventType.removed) ...e.members.map((m) => m.person),
        me.personId,
      };
      final recipients = <Recipient>[];
      var unknown = false;
      for (final person in people) {
        final list = await devicesOf(person);
        if (list == null) {
          unknown = true; // not on the relay yet: try again next time
          continue;
        }
        for (final d in list.devices) {
          if (d.id != me.deviceId && !queued.contains(d.id)) {
            recipients.add((device: d.id, encKey: d.encKey));
          }
        }
      }
      // Until every member's devices are known the events wait; nothing is
      // marked sent that someone in the thread could not read.
      if (unknown) continue;
      if (recipients.isNotEmpty) {
        final accepted = await relay.send(
          sealEnvelope(
            senderSign: me.deviceSign,
            person: me.personId,
            seq: seq++,
            payload: {
              'messages': [for (final e in events) e.toJson()],
            },
            recipients: recipients,
          ),
          partial: true,
          // Words (or a photo) ring; renames, joins and leaves do not.
          alert: events.any((e) => e.type == EventType.text)
              ? RelayAlert.message
              : RelayAlert.none,
        );
        if (recipients.any((r) => !accepted.contains(r.device))) {
          if (accepted.isNotEmpty) {
            await db.rememberQueuedDevices(
              events.map((e) => e.id),
              queued..addAll(accepted),
            );
          }
          continue;
        }
      }
      await db.markRelayed(events.map((e) => e.id));
    }
  }

  Future<int> receive({Duration wait = Duration.zero}) async {
    var after = int.tryParse(await store.read(_taken) ?? '') ?? 0;
    var taken = 0;
    while (true) {
      final page = await relay.fetch(after, wait: wait);
      for (final (id, envelope) in page.envelopes) {
        taken += await _take(envelope);
        after = id;
      }
      if (page.envelopes.isNotEmpty) {
        await relay.ack(after);
        await store.write(_taken, '$after');
      }
      if (!page.more) return taken;
    }
  }

  Future<int> _take(Map<String, dynamic> envelope) async {
    final person = envelope['person'];
    if (person is! String) return 0;
    // A stranger only while an invitation waits for its answer.
    final known = await _mayWrite(person);
    if (!known && !(await links?.expectsStrangers() ?? false)) return 0;
    final list = await devicesOf(person);
    final Object? payload;
    try {
      payload = openEnvelope(
        envelope,
        device: me.deviceId,
        encKey: me.deviceEnc,
        senderKey: (from, p) =>
            p == person ? list?.device(from)?.signKey : null,
      );
    } on EnvelopeRejected {
      return 0;
    }
    if (payload case {'link_record': final Map record}) {
      return await links?.take(record, person) ?? false ? 1 : 0;
    }
    if (!known) return 0;
    if (payload case {'own_have': final Map h}) {
      return await changes?.takeOwnHave(h, person) ?? false ? 1 : 0;
    }
    if (payload case {'want': final Map w}) {
      return await changes?.takeWant(w, person) ?? false ? 1 : 0;
    }
    if (payload case {'changes': final Map c}) {
      final from = envelope['from'];
      return from is String ? await changes?.take(c, person, from) ?? 0 : 0;
    }
    if (payload is! Map || payload['messages'] is! List) return 0;
    var taken = 0;
    for (final m in payload['messages'] as List) {
      final event = m is Map<String, dynamic> ? ThreadEvent.fromJson(m) : null;
      if (event == null) continue;
      if (!await _allowed(event, person)) continue;
      if (await db.addEvent(
        event,
        from: person,
        outgoing: person == me.personId,
      )) {
        taken++;
        await _meet(event);
      }
    }
    if (person == me.personId) {
      // This person's own other device: what it wrote has gone out already.
      await db.markRelayed([
        for (final m in payload['messages'] as List)
          if (m is Map) m['id'] as String,
      ]);
    }
    return taken;
  }

  /// Someone this person knows: themselves, their coach or athletes, or a
  /// member of one of their threads. Strangers cannot write.
  Future<bool> _mayWrite(String person) async {
    if (person == me.personId) return true;
    if ((await db.people()).any((p) => p.person == person)) return true;
    return (await db.threads()).any((t) => t.state.isMember(person));
  }

  /// A group is created only by this person's coach, and only with them in
  /// it; a direct thread only by someone they know.
  Future<bool> _allowed(ThreadEvent e, String person) async {
    if (e.type != EventType.created || person == me.personId) return true;
    if (!e.members.any((m) => m.person == me.personId)) return false;
    final known = (await db.people())
        .where((p) => p.person == person)
        .firstOrNull;
    if (known == null) return false;
    return e.kind == ThreadKind.direct || known.role == PersonRole.coach;
  }

  /// The people a group brings, so their names show and their devices can
  /// be written to.
  Future<void> _meet(ThreadEvent e) async {
    if (e.type != EventType.created && e.type != EventType.added) return;
    final known = {for (final p in await db.people()) p.person};
    for (final m in e.members) {
      if (!known.contains(m.person)) {
        await db.savePerson(
          MessagePerson(
            person: m.person,
            name: m.name,
            role: PersonRole.member,
          ),
        );
      }
    }
  }
}

/// [sealEnvelope] in an isolate of its own. Top level, so the closure
/// carries only these values to it (not the caller's pending futures).
Future<Map<String, Object>> _sealApart({
  required KeyPair senderSign,
  required String person,
  required int seq,
  required Object payload,
  required List<Recipient> recipients,
}) => Isolate.run(
  () => sealEnvelope(
    senderSign: senderSign,
    person: person,
    seq: seq,
    payload: payload,
    recipients: recipients,
  ),
);
