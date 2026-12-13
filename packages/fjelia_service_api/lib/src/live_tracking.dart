/// FjeliaPro live tracking on races.fjelia.com: the athlete's position and
/// track while they record, for others to follow on a map. The private
/// package decides when to send and what, and talks to the server; every
/// other build has none, as it never offers FjeliaPro.
///
/// The recording keeps its own GPS points; live tracking only reads them. A
/// failed send never touches the recording.
library;

/// Who can see a live activity. Not publishing at all is the app's switch.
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

/// What makes the next batch go at once.
enum LiveEvent { started, paused, resumed, finished, reconnected }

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

  /// The athlete agreed to publish their location; asked before the first
  /// publication.
  final bool consented;
  final String? profileId;
  final String? avatarUrl;

  static const retainChoices = [1, 7, 30, 90, 365, 0];
  static const hideEndsChoices = [0, 200, 500, 1000];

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

/// The next points for the server and how far into the recording they
/// reach: [upTo] moves past points that were left out, so they are not
/// looked at again.
class LiveBatch {
  const LiveBatch(this.points, this.upTo);

  /// `[t ms, lat, lng, accuracy m, elevation m or null]`.
  final List<List<num?>> points;

  /// The recording time (ms) up to which everything is dealt with.
  final int? upTo;

  bool get isEmpty => points.isEmpty;
}

/// What the app tells the server when it publishes an activity.
class LiveActivityDraft {
  const LiveActivityDraft({
    required this.name,
    required this.sport,
    required this.visibility,
    this.description,
    this.raceId,
    this.raceName,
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

  /// The race at races.fjelia.com; its race page groups everyone who names
  /// it.
  final String? raceId, raceName;

  /// The planned route, [lat, lng] pairs.
  final List<(double, double)> route;
  final double? plannedM;
  final DateTime? expectedFinish, startedAt;
  final LiveStatus status;
  final int hideEndsM, retainDays;
}

/// The app's HTTP call. [gzip]: compress the body and say so.
typedef LiveHttp =
    Future<({int status, List<int> body})> Function(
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

/// When the next batch goes. [observe] each new fix; [due] says whether to
/// send now; [sent] and [failed] report how it went.
abstract interface class LiveSchedule {
  Duration intervalAt(DateTime now);
  void event(LiveEvent e);
  void observe({
    required double lat,
    required double lng,
    required DateTime at,
    double? speed,
  });
  bool due(DateTime now);

  /// When [due] turns true next without a new event; null when it is now.
  DateTime? nextAt(DateTime now);
  DateTime? get retryAt;
  void sent(DateTime now);
  void failed(DateTime now);
}

/// races.fjelia.com's live API. Every call throws [LiveApiException] on an
/// answer that is not a success, and whatever the HTTP call throws when
/// there is no connection.
abstract interface class LiveTrackingClient {
  /// The public page of an activity.
  Uri pageOf(String activityId);

  /// The address of the list of live races.
  Uri get liveRaces;
  Future<({String id, String token})> createProfile(
    String displayName, {
    String? color,
  });
  Future<void> updateProfile(
    String token, {
    String? displayName,
    String? color,
  });

  /// Returns the avatar's address.
  Future<String?> uploadAvatar(String token, List<int> picture);
  Future<void> deleteAvatar(String token);

  /// Deletes the profile with every activity, track and the avatar.
  Future<void> deleteProfile(String token);
  Future<String> createActivity(String token, LiveActivityDraft draft);

  /// Sends [batch] and the current state; the same batch again does no harm.
  Future<void> sendTrack(
    String token,
    String activityId, {
    required LiveBatch batch,
    LiveStatus? status,
    double? distanceM,
    int? durationS,
    double? speed,
  });
  Future<void> update(
    String token,
    String activityId, {
    LiveStatus? status,
    LiveVisibility? visibility,
    bool? onRacePage,
  });
  Future<void> deleteActivity(String token, String activityId);
}

/// FjeliaPro live tracking; [isAvailable] false in builds without it.
abstract interface class LiveTracking {
  bool get isAvailable;

  /// A schedule for one activity of [sport], with its planned [route].
  LiveSchedule schedule({
    required String sport,
    List<(double, double)> route = const [],
  });

  /// The recording's points ([route], oldest first, maps with `t`, `lat`,
  /// `lng`, `accuracy`, `ele`) after [after] that go out next: none in a
  /// privacy zone, thinned, at most [max]. [lastSent] is the point sent
  /// before.
  LiveBatch batch(
    List<Map<String, num>> route, {
    int? after,
    List<PrivacyZone> zones = const [],
    List<num?>? lastSent,
    int max = 5000,
  });

  LiveTrackingClient client(LiveHttp http, {Uri? base});
}
