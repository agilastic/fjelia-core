/// The relay's HTTP API (fjelia-service push-server relay.py).
library;

import 'dart:convert';
import 'dart:typed_data';
import 'dart:io';

import 'crypto.dart';
import 'device_list.dart' show DeviceList;
import 'listing.dart';
import 'person.dart';

/// What a visible push says for an envelope: a chat message, or a coach's
/// change to the athlete's plan; nothing for everything else.
enum RelayAlert { none, message, plan }

/// One HTTP exchange: the status and the JSON answer (null when empty).
typedef RelayTransport = Future<(int, Object?)> Function(
  String method,
  Uri url,
  Object? body,
  Map<String, String> headers,
);

class RelayError implements Exception {
  RelayError(this.status, this.detail);
  final int status;
  final Object? detail;
  @override
  String toString() => 'relay $status: $detail';
}

class RelayClient {
  RelayClient(this.base, {RelayTransport? transport})
    : _send = transport ?? _http;

  static final defaultBase = Uri.parse('https://push.fjelia.com');

  final Uri base;
  final RelayTransport _send;
  String? _token;
  int _expires = 0;

  Future<Object?> _call(
    String method,
    String path, {
    Object? body,
    bool signedIn = false,
  }) async {
    final (status, answer) = await _send(method, base.resolve(path), body, {
      'content-type': 'application/json',
      if (signedIn && _token != null) 'authorization': 'Bearer $_token',
    });
    if (status >= 300) throw RelayError(status, answer);
    return answer;
  }

  Future<void> uploadList(Map<String, Object> signed) =>
      _call('POST', '/v1/relay/lists', body: signed);

  /// [person]'s latest signed list, or null when the relay has none.
  /// Makes this coach findable by their code with [signed] (a signed
  /// [CoachListing]); a newer one replaces it.
  /// [photo] goes with it when the listing names its hash; it is served
  /// on its own ([listingPhoto]).
  Future<void> publishListing(Map<String, Object> signed, {Uint8List? photo}) =>
      _call(
        'POST',
        '/v1/directory/listings',
        body: {
          ...signed,
          'photo': ?(photo == null ? null : base64.encode(photo)),
        },
        signedIn: true,
      );

  /// [person]'s listing photo, or null without one.
  Future<Uint8List?> listingPhoto(String person) async {
    try {
      final a = await _call('GET', '/v1/directory/photos/$person') as Map;
      return base64.decode(a['photo'] as String);
    } on RelayError catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
  }

  /// Makes this coach no longer findable by their code.
  Future<void> removeListing() =>
      _call('POST', '/v1/directory/listings/remove', signedIn: true);

  /// Asks Fjelia to check this coach's identity and certificates for the
  /// verified badge.
  Future<void> requestVerification() =>
      _call('POST', '/v1/directory/verification', signedIn: true);

  /// Reports [person]'s profile for a person at Fjelia to look at.
  Future<void> reportListing(String person, String reason) => _call(
    'POST',
    '/v1/directory/report',
    body: {'person': person, 'reason': reason},
  );

  /// The coach whose code is [typed] ([normalCoachCode]): their profile,
  /// checked against their signed device list and against the code, so the
  /// relay cannot hand out somebody else. Null when no coach has the code.
  Future<CoachListing?> coachByCode(String typed) async {
    final code = normalCoachCode(typed);
    if (code == null) return null;
    final signed = await _listingByCode(code);
    final person = signed == null ? null : CoachListing.read(signed)?.person;
    if (person == null || coachCode(person) != code) return null;
    final list = await this.list(person);
    final devices = list == null
        ? null
        : DeviceList.verified(list, person: person);
    if (devices == null) return null;
    return CoachListing.verified(signed!, devices.personKey);
  }

  Future<Map<String, dynamic>?> _listingByCode(String code) async {
    try {
      final a = await _call('GET', '/v1/directory/code/$code') as Map;
      return (a['listing'] as Map).cast<String, dynamic>();
    } on RelayError catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
  }

  Future<Map<String, dynamic>?> list(String person) async {
    try {
      return await _call('GET', '/v1/relay/lists/$person')
          as Map<String, dynamic>;
    } on RelayError catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
  }

  /// Signs this device in with its device key, unless still signed in.
  Future<void> signIn(PersonIdentity me) async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (_token != null && _expires > now + 60) return;
    final c =
        (await _call(
              'POST',
              '/v1/relay/challenge',
              body: {'device': me.deviceId},
            ) as Map)['challenge']
            as String;
    final s = await _call(
      'POST',
      '/v1/relay/session',
      body: {
        'device': me.deviceId,
        'challenge': c,
        'sig': base64.encode(
          me.deviceSign.sign(utf8.encode('fjelia relay v1 $c')),
        ),
      },
    ) as Map;
    _token = s['token'] as String;
    _expires = s['expires'] as int;
  }

  /// Keeps [blob] under [lookup]; [replaces] is the previous code's, which
  /// stops working.
  Future<void> keepRecovery(
    String lookup,
    Map<String, String> blob, {
    String? replaces,
  }) => _call(
    'POST',
    '/v1/relay/recovery',
    body: {'lookup': lookup, 'blob': blob, 'replaces': ?replaces},
    signedIn: true,
  );

  /// The blob kept under [lookup], or null.
  Future<Map<String, dynamic>?> recovery(String lookup) async {
    try {
      return (await _call('GET', '/v1/relay/recovery/$lookup') as Map)['blob']
          as Map<String, dynamic>;
    } on RelayError catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
  }

  /// Wakes this device with a silent push (no content) when an envelope
  /// waits for it: its APNs [token] and [environment] (`production` or
  /// `sandbox`); an empty token stops it.
  ///
  /// [unread]: how many messages this device has not read, so a "new
  /// message" push can show the right number on the app icon while the app
  /// cannot (swiped away).
  Future<void> registerWake(
    String token, {
    String environment = 'production',
    int? unread,
  }) => _call(
    'POST',
    '/v1/relay/wake',
    body: {'token': token, 'environment': environment, 'unread': ?unread},
    signedIn: true,
  );

  /// Returns devices for which the relay accepted the envelope. By default
  /// a partial result must not advance a change cursor or remove a link.
  /// [alert]: what the envelope holds, so the relay rings the other
  /// people's phones with a push saying only that (it cannot read the
  /// envelope to know).
  Future<Set<String>> send(
    Map<String, Object> envelope, {
    RelayAlert alert = RelayAlert.none,
    bool partial = false,
  }) async {
    final devices = {
      for (final r in envelope['recipients'] as List) r['device'] as String,
    };
    final query = Uri(
      queryParameters: {
        'delivery': partial ? 'partial' : 'all',
        if (alert == RelayAlert.message) 'alert': '1',
        if (alert == RelayAlert.plan) 'alert': 'plan',
      },
    );
    final response = await _call(
      'POST',
      '/v1/relay/envelopes?${query.query}',
      body: envelope,
      signedIn: true,
    );
    if (response is! Map || response['queued'] is! int) {
      throw RelayError(502, 'missing queue receipt');
    }
    final count = response['queued'] as int;
    final accepted = response['accepted'];
    // Older relays return only a count. A short count cannot identify
    // which devices got it, so leave the batch pending for a retry.
    final queued = accepted is List
        ? accepted.whereType<String>().toSet()
        : count == devices.length
        ? devices
        : <String>{};
    if (queued.length != count ||
        !devices.containsAll(queued) ||
        (!partial && queued.length != devices.length)) {
      throw RelayError(503, 'incomplete queue receipt');
    }
    return queued;
  }

  /// Waiting envelopes after [after]: (id, envelope) pairs, and whether more
  /// wait. [wait] is HTTP long-polling: the relay holds the request until an
  /// envelope for this device arrives or [wait] elapses (capped server-side);
  /// `Duration.zero` returns immediately as before.
  Future<({List<(int, Map<String, dynamic>)> envelopes, bool more})> fetch(
    int after, {
    Duration wait = Duration.zero,
  }) async {
    final w = wait.inSeconds.clamp(0, 25);
    final a = await _call(
      'GET',
      '/v1/relay/envelopes?after=$after&wait=$w',
      signedIn: true,
    ) as Map;
    return (
      envelopes: [
        for (final e in a['envelopes'] as List)
          (e['id'] as int, e['envelope'] as Map<String, dynamic>),
      ],
      more: a['more'] == true,
    );
  }

  Future<void> ack(int upTo) => _call(
    'POST',
    '/v1/relay/envelopes/ack',
    body: {'up_to': upTo},
    signedIn: true,
  );
}

// Idle connections close before the proxy's keep-alive (5 s) does: reusing
// one it already closed failed with "Connection closed before full header"
// (an ack after a long page, then the same page again and again).
final _client = HttpClient()
  ..connectionTimeout = const Duration(seconds: 15)
  ..idleTimeout = const Duration(seconds: 3);

Future<(int, Object?)> _http(
  String method,
  Uri url,
  Object? body,
  Map<String, String> headers,
) async {
  try {
    return await _once(method, url, body, headers);
  } on IOException catch (e) {
    // A kept connection the relay or the proxy closed under us (after long
    // work that kept the idle timer from closing it first): once more, on a
    // new connection. The relay takes the same request twice without harm.
    final closed = switch (e) {
      HttpException(:final message) => message.contains('Connection closed'),
      SocketException(:final osError) => const {
        32,
        54,
        104,
      }.contains(osError?.errorCode),
      _ => false,
    };
    if (!closed) rethrow;
    return _once(method, url, body, headers);
  }
}

Future<(int, Object?)> _once(
  String method,
  Uri url,
  Object? body,
  Map<String, String> headers,
) async {
  final request = await _client.openUrl(method, url);
  request.persistentConnection = method == 'GET';
  headers.forEach(request.headers.set);
  // UTF-8 bytes: write() would encode as Latin-1 (no charset given) and
  // fail on €, dashes or emoji in a listing or profile.
  if (body != null) request.add(utf8.encode(jsonEncode(body)));
  final response = await request.close().timeout(const Duration(seconds: 45));
  final text = await response.transform(utf8.decoder).join();
  return (response.statusCode, text.isEmpty ? null : jsonDecode(text));
}

/// For callers that only need the id of a signed list.
String personOfList(Map<String, dynamic> signed) =>
    idOf(base64.decode((signed['list'] as Map)['person_key'] as String));
