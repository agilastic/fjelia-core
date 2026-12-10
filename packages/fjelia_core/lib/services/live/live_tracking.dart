/// Live activities on races.fjelia.com: what the athlete publishes, when the
/// app sends the next batch, which points go out, and which race of the day
/// an activity belongs to. The same on every app; fjelia_core does no network
/// I/O, so [LiveTrackingApi] takes the app's HTTP call.
///
/// The recording keeps its own GPS points; live tracking only reads them. A
/// failed send never touches the recording, and what was not sent goes with
/// the next batch.
library;

import 'dart:convert';
import 'dart:math' as math;

import '../../models/activity_location.dart';
import '../../models/plan_views.dart';
import '../../utils/geo.dart';
import '../course/course.dart';

/// Where the public pages live.
final liveTrackingBase = Uri.parse('https://races.fjelia.com');

/// Who can see a live activity. Not publishing at all ("disabled") is
/// [LiveTrackingSettings.publishByDefault] off, or not switching it on.
enum LiveVisibility {
  /// On its link, and on race pages and the list of live races.
  public,

  /// Only on its link.
  unlisted,

  /// Only the athlete; the link stops working at once.
  private;

  static LiveVisibility parse(Object? s) =>
      values.where((v) => v.name == s).firstOrNull ?? LiveVisibility.unlisted;
}

/// How a live activity is going, as the race page shows it.
enum LiveStatus { created, live, paused, finished, abandoned }

/// A circle the athlete never wants on a map, such as around home. Points in
/// it are not sent at all.
class PrivacyZone {
  const PrivacyZone({
    required this.lat,
    required this.lng,
    this.radiusM = 500,
    this.label,
  });

  final double lat, lng, radiusM;
  final String? label;

  bool contains(double lat, double lng) =>
      greatCircleMeters(this.lat, this.lng, lat, lng) < radiusM;

  Map<String, Object?> toJson() => {
    'lat': lat,
    'lng': lng,
    'radius_m': radiusM,
    'label': ?label,
  };

  static PrivacyZone? fromJson(Object? j) {
    if (j is! Map) return null;
    final lat = j['lat'], lng = j['lng'], r = j['radius_m'];
    if (lat is! num || lng is! num) return null;
    return PrivacyZone(
      lat: lat.toDouble(),
      lng: lng.toDouble(),
      radiusM: r is num ? r.toDouble().clamp(100, 5000) : 500,
      label: j['label'] as String?,
    );
  }
}

/// The athlete's live tracking profile and defaults (Settings → Live
/// Tracking Profile). The profile's token is a secret and kept apart.
class LiveTrackingSettings {
  const LiveTrackingSettings({
    this.displayName = '',
    this.color,
    this.visibility = LiveVisibility.unlisted,
    this.publishByDefault = false,
    this.hideEndsM = 0,
    this.retainDays = 30,
    this.zones = const [],
    this.consented = false,
    this.profileId,
    this.avatarUrl,
  });

  final String displayName;

  /// `#rrggbb`, or null for one the race page picks.
  final String? color;
  final LiveVisibility visibility;
  final bool publishByDefault;

  /// Metres around the start and finish the public page leaves out; 0 shows
  /// them.
  final int hideEndsM;

  /// Days the server keeps an activity after its last update; 0 until the
  /// athlete deletes it.
  final int retainDays;
  final List<PrivacyZone> zones;

  /// The athlete agreed to publish their location once; asked before the
  /// first publication.
  final bool consented;
  final String? profileId;
  final String? avatarUrl;

  static const retainChoices = [1, 7, 30, 90, 365, 0];
  static const hideEndsChoices = [0, 200, 500, 1000];

  /// Shown when no name is set: the initials avatar needs one.
  bool get hasProfile => profileId != null;

  LiveTrackingSettings copyWith({
    String? displayName,
    String? color,
    bool clearColor = false,
    LiveVisibility? visibility,
    bool? publishByDefault,
    int? hideEndsM,
    int? retainDays,
    List<PrivacyZone>? zones,
    bool? consented,
    String? profileId,
    bool clearProfile = false,
    String? avatarUrl,
    bool clearAvatar = false,
  }) => LiveTrackingSettings(
    displayName: displayName ?? this.displayName,
    color: clearColor ? null : color ?? this.color,
    visibility: visibility ?? this.visibility,
    publishByDefault: publishByDefault ?? this.publishByDefault,
    hideEndsM: hideEndsM ?? this.hideEndsM,
    retainDays: retainDays ?? this.retainDays,
    zones: zones ?? this.zones,
    consented: consented ?? this.consented,
    profileId: clearProfile ? null : profileId ?? this.profileId,
    avatarUrl: clearProfile || clearAvatar ? null : avatarUrl ?? this.avatarUrl,
  );

  Map<String, Object?> toJson() => {
    'display_name': displayName,
    'color': ?color,
    'visibility': visibility.name,
    'publish_by_default': publishByDefault,
    'hide_ends_m': hideEndsM,
    'retain_days': retainDays,
    'zones': [for (final z in zones) z.toJson()],
    'consented': consented,
    'profile_id': ?profileId,
    'avatar_url': ?avatarUrl,
  };

  static LiveTrackingSettings fromJson(Object? j) {
    if (j is! Map) return const LiveTrackingSettings();
    final retain = j['retain_days'];
    final hide = j['hide_ends_m'];
    return LiveTrackingSettings(
      displayName: j['display_name'] as String? ?? '',
      color: j['color'] as String?,
      visibility: LiveVisibility.parse(j['visibility']),
      publishByDefault: j['publish_by_default'] == true,
      hideEndsM: hide is int && hide >= 0 && hide <= 2000 ? hide : 0,
      retainDays: retain is int && retainChoices.contains(retain) ? retain : 30,
      zones: [
        for (final z in (j['zones'] as List? ?? const []))
          ?PrivacyZone.fromJson(z),
      ],
      consented: j['consented'] == true,
      profileId: j['profile_id'] as String?,
      avatarUrl: j['avatar_url'] as String?,
    );
  }
}

// ── When to send ──────────────────────────────────────────────────────────

/// What makes the next batch go at once.
enum LiveEvent { started, paused, resumed, finished, reconnected }

/// When the app sends the next batch: every [normal] (30 minutes), every
/// [fast] (10 minutes) while much changes, at once on start, pause, resume,
/// finish and when the connection is back. Fast stays on for [fastHold]
/// after the last sign of change, so the interval does not flip back and
/// forth. A failed send tries again after 1, 2, 4 … minutes, at most
/// [maxRetry]: the app cannot see the network come back, so a retry finds
/// out, and one small request every few minutes costs little.
class LiveSyncSchedule {
  LiveSyncSchedule({
    this.normal = const Duration(minutes: 30),
    this.fast = const Duration(minutes: 10),
    this.fastHold = const Duration(minutes: 30),
    this.maxRetry = const Duration(minutes: 5),
    this.distanceM = 3000,
    this.offRouteM = 250,
    this.turnDegrees = 60,
    this.sport = '',
    this.route = const [],
  });

  final Duration normal, fast, fastHold, maxRetry;

  /// Metres since the last batch that count as much ground covered.
  final double distanceM;

  /// Metres away from the planned route that count as off it.
  final double offRouteM;

  /// Change of heading since the last batch that counts as a new direction.
  final double turnDegrees;
  final String sport;

  /// The planned route, [lat, lng] pairs; empty without one.
  final List<(double, double)> route;

  DateTime? lastSent, fastUntil, retryAt;
  ActivityLocation? _sentAt, _previous, _last;
  double? _sentBearing;
  int failures = 0;
  bool _now = true;

  /// Metres per second above which the athlete moves fast for the sport.
  double get fastSpeed {
    final s = sport.toLowerCase();
    if (s.contains('cycl') || s.contains('bike')) return 9.7; // 35 km/h
    if (s.contains('run') || s.contains('walk') || s.contains('hik')) {
      return 4.2; // 4:00 /km
    }
    return 8;
  }

  Duration intervalAt(DateTime now) =>
      fastUntil != null && now.isBefore(fastUntil!) ? fast : normal;

  void event(LiveEvent e) {
    _now = true;
    if (e == LiveEvent.reconnected) retryAt = null;
  }

  /// Looks at a new fix for signs of change: speed, ground covered, leaving
  /// the planned route, a new direction.
  void observe(ActivityLocation fix, DateTime now) {
    final previous = _last;
    if (previous == null || previous.distanceTo(fix) >= 50) {
      _previous = previous;
      _last = fix;
    }
    final sent = _sentAt;
    final bearing = _bearing();
    var change = (fix.speed ?? 0) > fastSpeed;
    if (sent != null && sent.distanceTo(fix) >= distanceM) change = true;
    if (route.length >= 2 && _distanceToRoute(fix) > offRouteM) change = true;
    if (bearing != null && _sentBearing != null) {
      final turn = ((bearing - _sentBearing! + 540) % 360) - 180;
      if (turn.abs() >= turnDegrees) change = true;
    }
    if (change) fastUntil = now.add(fastHold);
  }

  bool due(DateTime now) {
    if (retryAt != null && now.isBefore(retryAt!)) return false;
    if (_now || lastSent == null) return true;
    return !now.isBefore(lastSent!.add(intervalAt(now)));
  }

  /// When [due] turns true next without a new event; null when it is now.
  DateTime? nextAt(DateTime now) {
    if (due(now)) return null;
    if (retryAt != null && now.isBefore(retryAt!)) {
      if (_now) return retryAt;
      final regular = lastSent!.add(intervalAt(now));
      return regular.isAfter(retryAt!) ? regular : retryAt;
    }
    return lastSent!.add(intervalAt(now));
  }

  void sent(DateTime now) {
    lastSent = now;
    failures = 0;
    retryAt = null;
    _now = false;
    _sentAt = _last;
    _sentBearing = _bearing() ?? _sentBearing;
  }

  void failed(DateTime now) {
    failures++;
    final minutes = math.min(
      maxRetry.inMinutes,
      1 << math.min(failures - 1, 5),
    );
    retryAt = now.add(Duration(minutes: minutes));
  }

  double? _bearing() {
    final a = _previous, b = _last;
    if (a == null || b == null) return null;
    final p1 = a.latitude * math.pi / 180, p2 = b.latitude * math.pi / 180;
    final dl = (b.longitude - a.longitude) * math.pi / 180;
    final y = math.sin(dl) * math.cos(p2);
    final x =
        math.cos(p1) * math.sin(p2) -
        math.sin(p1) * math.cos(p2) * math.cos(dl);
    return (math.atan2(y, x) * 180 / math.pi + 360) % 360;
  }

  double _distanceToRoute(ActivityLocation fix) {
    var best = double.infinity;
    // Every few points is close enough to tell 250 m apart.
    final step = math.max(1, route.length ~/ 2000);
    for (var i = 0; i < route.length; i += step) {
      final d = greatCircleMeters(
        fix.latitude,
        fix.longitude,
        route[i].$1,
        route[i].$2,
      );
      if (d < best) best = d;
    }
    return best;
  }
}

// ── What to send ──────────────────────────────────────────────────────────

/// The next points for the server and how far into the recording they
/// reach. Points in a privacy zone and points closer than a few metres to
/// the last one are left out, but [upTo] still moves past them so they are
/// not looked at again.
class LiveBatch {
  const LiveBatch(this.points, this.upTo);

  /// `[t ms, lat, lng, accuracy m, elevation m or null]`.
  final List<List<num?>> points;

  /// The recording time (ms) up to which everything is dealt with.
  final int? upTo;

  bool get isEmpty => points.isEmpty;
}

/// Points of [route] (the recording's GPS points, oldest first) after
/// [after], at most [max]; [lastSent] is the point sent before, so thinning
/// carries on from it.
LiveBatch liveBatch(
  List<Map<String, num>> route, {
  int? after,
  List<PrivacyZone> zones = const [],
  List<num?>? lastSent,
  double minMeters = 10,
  int max = 5000,
}) {
  final points = <List<num?>>[];
  int? upTo;
  var previous = lastSent;
  for (final p in route) {
    final t = p['t']?.toInt();
    final lat = p['lat']?.toDouble(), lng = p['lng']?.toDouble();
    if (t == null || lat == null || lng == null) continue;
    if (after != null && t <= after) continue;
    if (points.length >= max) break;
    upTo = t;
    if (zones.any((z) => z.contains(lat, lng))) continue;
    if (previous != null &&
        greatCircleMeters(
              previous[1]!.toDouble(),
              previous[2]!.toDouble(),
              lat,
              lng,
            ) <
            minMeters) {
      continue;
    }
    final point = <num?>[t, _round(lat), _round(lng), p['accuracy'], p['ele']];
    points.add(point);
    previous = point;
  }
  return LiveBatch(points, upTo);
}

double _round(double v) => (v * 1e6).roundToDouble() / 1e6;

/// The planned route for the server: at most [max] points, [lat, lng].
List<(double, double)> liveRoute(Course course, {int max = 2000}) {
  final pts = course.points;
  if (pts.length <= max) return [for (final p in pts) (p.lat, p.lng)];
  final step = pts.length / max;
  return [
    for (var i = 0; i < max - 1; i++)
      (pts[(i * step).floor()].lat, pts[(i * step).floor()].lng),
    (pts.last.lat, pts.last.lng),
  ];
}

// ── Which race ────────────────────────────────────────────────────────────

/// A race of the day the athlete can publish the activity for, with what it
/// takes over: name, date, sport, distance, elevation, course, start and
/// finish.
class LiveRaceOption {
  const LiveRaceOption({
    required this.goalId,
    required this.name,
    required this.date,
    required this.sport,
    required this.distanceM,
    this.elevationM,
    this.course,
    this.libraryRaceId,
  });

  final String goalId, name, sport;
  final DateTime date;
  final double distanceM;
  final double? elevationM;
  final Course? course;

  /// The race at races.fjelia.com it came from: its race page groups
  /// everyone who names it.
  final String? libraryRaceId;

  (double, double)? get start => course == null
      ? null
      : (course!.points.first.lat, course!.points.first.lng);
  (double, double)? get finish => course == null
      ? null
      : (course!.points.last.lat, course!.points.last.lng);
}

/// The race goals on [today]'s local date that are still on, those with a
/// course first. [courses] maps a goal id to its course row.
List<LiveRaceOption> liveRaceOptions(
  Iterable<RaceGoalView> goals,
  Map<String, ({String courseJson, String? libraryRaceId})> courses,
  DateTime today,
) {
  final day = DateTime(today.year, today.month, today.day);
  final out = <LiveRaceOption>[];
  for (final g in goals) {
    final d = g.raceDate.toLocal();
    if (DateTime(d.year, d.month, d.day) != day) continue;
    if (g.participation == 'cancelled') continue;
    final row = courses[g.id];
    final course = Course.fromJson(row?.courseJson);
    out.add(
      LiveRaceOption(
        goalId: g.id,
        name: g.name,
        date: day,
        sport: g.primarySport,
        distanceM: course?.distanceM ?? g.distanceM,
        elevationM: g.elevationM,
        course: course != null && course.points.length >= 2 ? course : null,
        libraryRaceId: row?.libraryRaceId,
      ),
    );
  }
  out.sort((a, b) => (b.course != null ? 1 : 0) - (a.course != null ? 1 : 0));
  return out;
}

// ── The server ────────────────────────────────────────────────────────────

/// The app's HTTP call. [gzip]: compress the body and say so.
typedef LiveHttp = Future<({int status, List<int> body})> Function(
  String method,
  Uri url, {
  Map<String, String> headers,
  List<int>? body,
  bool gzip,
});

class LiveApiException implements Exception {
  const LiveApiException(this.status, [this.detail]);
  final int status;
  final String? detail;

  /// The server no longer knows the activity or the profile: stop sending.
  bool get gone => status == 404 || status == 401;
  @override
  String toString() =>
      'LiveApiException($status${detail == null ? '' : ': $detail'})';
}

/// What the app tells the server when it publishes an activity.
class LiveActivityDraft {
  const LiveActivityDraft({
    required this.name,
    required this.sport,
    required this.visibility,
    this.description,
    this.race,
    this.route = const [],
    this.plannedM,
    this.expectedFinish,
    this.startedAt,
    this.status = LiveStatus.live,
    this.hideEndsM = 0,
    this.retainDays = 30,
  });

  final String name, sport;
  final String? description;
  final LiveVisibility visibility;
  final LiveRaceOption? race;
  final List<(double, double)> route;
  final double? plannedM;
  final DateTime? expectedFinish, startedAt;
  final LiveStatus status;
  final int hideEndsM, retainDays;

  Map<String, Object?> toJson() => {
    'name': name,
    'sport': sport,
    'description': ?description,
    'visibility': visibility.name,
    'status': status.name,
    'race_id': ?race?.libraryRaceId,
    if (race?.libraryRaceId != null) 'race_name': race!.name,
    if (route.length >= 2)
      'route': [
        for (final p in route) [p.$1, p.$2],
      ],
    'planned_m': ?plannedM,
    if (expectedFinish != null)
      'expected_finish': expectedFinish!.millisecondsSinceEpoch ~/ 1000,
    if (startedAt != null)
      'started_at': startedAt!.millisecondsSinceEpoch ~/ 1000,
    'hide_ends_m': hideEndsM,
    'retain_days': retainDays,
  };
}

/// races.fjelia.com's live API. Every call throws [LiveApiException] on an
/// answer that is not a success, and whatever the HTTP call throws when
/// there is no connection.
class LiveTrackingApi {
  LiveTrackingApi(this._http, {Uri? base}) : _base = base ?? liveTrackingBase;
  final LiveHttp _http;
  final Uri _base;

  Uri pageOf(String activityId) =>
      _base.replace(path: '/activity/${Uri.encodeComponent(activityId)}');

  Future<({String id, String token})> createProfile(
    String displayName, {
    String? color,
  }) async {
    final j = await _call(
      'POST',
      '/v1/live/profiles',
      body: {'display_name': displayName, 'color': ?color},
    );
    return (id: j['id'] as String, token: j['token'] as String);
  }

  Future<Map<String, dynamic>> updateProfile(
    String token, {
    String? displayName,
    String? color,
  }) => _call(
    'PATCH',
    '/v1/live/profiles/me',
    token: token,
    body: {'display_name': ?displayName, 'color': ?color},
  );

  /// Returns the avatar's address on the server.
  Future<String?> uploadAvatar(String token, List<int> picture) async {
    final j = await _call(
      'POST',
      '/v1/live/profiles/avatar',
      token: token,
      raw: picture,
    );
    final path = j['avatar_url'] as String?;
    return path == null ? null : _base.resolve(path).toString();
  }

  Future<void> deleteAvatar(String token) =>
      _call('DELETE', '/v1/live/profiles/avatar', token: token);

  /// Deletes the profile with every activity, track and the avatar.
  Future<void> deleteProfile(String token) =>
      _call('DELETE', '/v1/live/profiles/me', token: token);

  Future<String> createActivity(String token, LiveActivityDraft draft) async {
    final j = await _call(
      'POST',
      '/v1/live/activities',
      token: token,
      body: draft.toJson(),
    );
    return j['id'] as String;
  }

  /// Sends [batch] and the current state. Sending the same batch again does
  /// no harm.
  Future<void> sendTrack(
    String token,
    String activityId, {
    required LiveBatch batch,
    LiveStatus? status,
    double? distanceM,
    int? durationS,
    double? speed,
  }) => _call(
    'POST',
    '/v1/live/activities/${Uri.encodeComponent(activityId)}/track',
    token: token,
    gzip: true,
    body: {
      'points': batch.points,
      'status': ?status?.name,
      'distance_m': ?distanceM,
      'duration_s': ?durationS,
      'speed': ?speed,
    },
  );

  Future<Map<String, dynamic>> update(
    String token,
    String activityId, {
    LiveStatus? status,
    LiveVisibility? visibility,
    bool? onRacePage,
  }) => _call(
    'PATCH',
    '/v1/live/activities/${Uri.encodeComponent(activityId)}',
    token: token,
    body: {
      'status': ?status?.name,
      'visibility': ?visibility?.name,
      if (onRacePage != null) 'group': onRacePage ? 'auto' : 'none',
    },
  );

  Future<void> deleteActivity(String token, String activityId) => _call(
    'DELETE',
    '/v1/live/activities/${Uri.encodeComponent(activityId)}',
    token: token,
  );

  Future<Map<String, dynamic>> _call(
    String method,
    String path, {
    String? token,
    Map<String, Object?>? body,
    List<int>? raw,
    bool gzip = false,
  }) async {
    final r = await _http(
      method,
      _base.replace(path: path),
      headers: {
        if (token != null) 'Authorization': 'Bearer $token',
        if (body != null) 'Content-Type': 'application/json',
        if (raw != null) 'Content-Type': 'application/octet-stream',
      },
      body: raw ?? (body == null ? null : utf8.encode(jsonEncode(body))),
      gzip: gzip,
    );
    if (r.status < 200 || r.status >= 300) {
      String? detail;
      try {
        detail = (jsonDecode(utf8.decode(r.body)) as Map)['detail']?.toString();
      } on Object {
        detail = null;
      }
      throw LiveApiException(r.status, detail);
    }
    if (r.body.isEmpty) return const {};
    final j = jsonDecode(utf8.decode(r.body));
    return j is Map<String, dynamic> ? j : const {};
  }
}
