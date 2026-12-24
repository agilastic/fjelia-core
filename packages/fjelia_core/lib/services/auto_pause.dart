/// Whether an outdoor recording should stand still: paused at a traffic
/// light, on again with the first steps. Pure; the recorder acts on it.
library;

import '../models/activity_location.dart';

class AutoPause {
  /// The speeds are apart, so a slow climb does not switch back and forth.
  AutoPause(String sport)
    : _still = switch (sport) {
        'cycling' => .9,
        _ => .4,
      },
      _moving = switch (sport) {
        'cycling' => 1.6,
        'walking' => .7,
        _ => .8,
      };

  /// Metres per second: below [_still] counts as standing, above [_moving]
  /// as moving again.
  final double _still, _moving;

  static const _stillFor = Duration(seconds: 5);
  static const _movingFor = Duration(seconds: 1);

  /// A phone lying still wanders this far.
  static const _wanderM = 3.0;

  /// Fixes further apart say nothing about what was between them: in a
  /// tunnel the athlete runs on.
  static const _gap = Duration(seconds: 10);

  bool get paused => _paused;
  bool _paused = false;
  DateTime? _since;
  ActivityLocation? _stoppedAt;
  final _recent = <ActivityLocation>[];

  /// What [fix] changes: true to pause now, false to go on, null nothing.
  /// Without fixes nothing changes: no signal is not standing still.
  bool? observe(ActivityLocation fix) {
    if (fix.accuracy > 30) return null;
    if (_recent.isNotEmpty) {
      final step = fix.at.difference(_recent.last.at);
      if (step <= Duration.zero) return null;
      if (step > _gap) {
        _recent.clear();
        _since = null;
      }
    }
    _recent.add(fix);
    while (_recent.length > 2 &&
        fix.at.difference(_recent[1].at) >= const Duration(seconds: 4)) {
      _recent.removeAt(0);
    }
    final speed = fix.speed ?? _speedOfRecent();
    if (speed == null) return null;
    if (_paused ? speed < _moving : speed >= _still) {
      _since = null;
      return null;
    }
    final since = _since ??= fix.at;
    if (fix.at.difference(since) < (_paused ? _movingFor : _stillFor)) {
      return null;
    }
    if (_paused && (_stoppedAt?.distanceTo(fix) ?? _wanderM) < _wanderM) {
      return null;
    }
    _paused = !_paused;
    _since = null;
    _stoppedAt = _paused ? fix : null;
    return _paused;
  }

  /// Over about four seconds, so single jumps count little.
  double? _speedOfRecent() {
    if (_recent.length < 2) return null;
    final seconds =
        _recent.last.at.difference(_recent.first.at).inMilliseconds / 1000;
    if (seconds < 3) return null;
    return _recent.first.distanceTo(_recent.last) / seconds;
  }
}
