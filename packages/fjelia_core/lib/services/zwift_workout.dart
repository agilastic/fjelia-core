import '../models/prepared_workout.dart';
import 'plan_rules.dart';

/// Thrown for a workout a `.zwo` file cannot hold.
class ZwiftUnsupportedWorkout implements Exception {
  const ZwiftUnsupportedWorkout(this.reason);
  final String reason;
  @override
  String toString() => reason;
}

/// The planner's rides that a smart-trainer app can follow.
const zwiftSports = {
  'cycling_road',
  'indoor_cycling',
  'cycling_gravel',
  'cycling_mtb',
};

/// [workout] as a Zwift workout file (`.zwo`), which Zwift, Incyclist and
/// MyWhoosh import. Every step is a share of FTP: the planned share where
/// the step has one, else the middle of its power zone, else of its watts
/// against [ftp]; a step without any target is ridden freely. A warm-up
/// rises through its range and a cool-down falls; a repeat of one effort
/// and one recovery is an interval block, any other repeat is written out.
/// Steps must end by time: a trainer app counts no distance in a plan.
String buildZwiftWorkout(PreparedWorkout workout, {int? ftp}) {
  if (!zwiftSports.contains(workout.sport)) {
    throw ZwiftUnsupportedWorkout(
      'A Zwift workout is a ride, not '
      '${workout.sport.replaceAll('_', ' ')}.',
    );
  }
  final out = StringBuffer();

  int seconds(Map<String, dynamic> step) {
    final condition = (step['endCondition'] as Map?)?['conditionTypeKey'];
    final value = step['endConditionValue'];
    if (condition != 'time' || value is! num || value <= 0) {
      throw const ZwiftUnsupportedWorkout(
        'A Zwift workout needs every step to end by time.',
      );
    }
    return value.round();
  }

  String kindOf(Map<String, dynamic> step) =>
      '${(step['stepType'] as Map?)?['stepTypeKey']}';

  double? number(Object? v) => v is num && v.isFinite ? v.toDouble() : null;

  /// The step's range as shares of FTP, low to high; null without a target.
  (double, double)? range(Map<String, dynamic> step) {
    final single = number(step['ftpFraction']);
    if (single != null) return (single, single);
    final low = number(step['ftpLow']), high = number(step['ftpHigh']);
    if (low != null && high != null) return (low, high);
    final key = (step['targetType'] as Map?)?['workoutTargetTypeKey'];
    final one = number(step['targetValueOne']);
    final two = number(step['targetValueTwo']);
    if ((key == 'power' || key == 'power.zone') &&
        one != null &&
        two != null &&
        ftp != null &&
        ftp > 0) {
      return (one / ftp, two / ftp);
    }
    final zone = number(step['zoneNumber'])?.round();
    final z = zone == null ? null : planPowerZones[zone];
    return z == null ? null : (z.lo, z.hi);
  }

  String share(double v) => v.toStringAsFixed(2);

  String cadence(Map<String, dynamic> step) {
    final c = number(step['cadence']);
    return c == null || c <= 0 ? '' : ' Cadence="${c.round()}"';
  }

  void step(Map<String, dynamic> s) {
    final d = seconds(s);
    final r = range(s);
    final kind = kindOf(s);
    if (r == null) {
      out.writeln('    <FreeRide Duration="$d"${cadence(s)}/>');
    } else if (kind == 'warmup' || kind == 'cooldown') {
      // A warm-up climbs to the top of its range, a cool-down comes down.
      final (from, to) = kind == 'warmup' ? r : (r.$2, r.$1);
      final tag = kind == 'warmup' ? 'Warmup' : 'Cooldown';
      out.writeln(
        '    <$tag Duration="$d" PowerLow="${share(from)}" '
        'PowerHigh="${share(to)}"${cadence(s)}/>',
      );
    } else {
      out.writeln(
        '    <SteadyState Duration="$d" '
        'Power="${share((r.$1 + r.$2) / 2)}"${cadence(s)}/>',
      );
    }
  }

  void steps(List<dynamic> list) {
    for (final item in list.cast<Map<String, dynamic>>()) {
      final children = item['workoutSteps'];
      if (children is! List) {
        step(item);
        continue;
      }
      final times = number(item['numberOfIterations'])?.round() ?? 1;
      final inner = children.cast<Map<String, dynamic>>();
      final on = inner.isEmpty ? null : range(inner.first);
      final off = inner.length < 2 ? null : range(inner.last);
      if (inner.length == 2 &&
          on != null &&
          off != null &&
          inner.every((c) => c['workoutSteps'] is! List)) {
        out.writeln(
          '    <IntervalsT Repeat="${times < 1 ? 1 : times}" '
          'OnDuration="${seconds(inner.first)}" '
          'OffDuration="${seconds(inner.last)}" '
          'OnPower="${share((on.$1 + on.$2) / 2)}" '
          'OffPower="${share((off.$1 + off.$2) / 2)}"/>',
        );
      } else {
        for (var i = 0; i < times; i++) {
          steps(inner);
        }
      }
    }
  }

  steps(workout.steps);
  if (out.isEmpty) {
    throw const ZwiftUnsupportedWorkout('The workout has no steps.');
  }
  return '<workout_file>\n'
      '  <author>Fjelia</author>\n'
      '  <name>${_escape(workout.title)}</name>\n'
      '  <description>${_escape(workout.description)}</description>\n'
      '  <sportType>bike</sportType>\n'
      '  <tags/>\n'
      '  <workout>\n'
      '$out'
      '  </workout>\n'
      '</workout_file>\n';
}

String _escape(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');
