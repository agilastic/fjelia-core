/// Whether an around-the-clock window of the Ownoop 5 strap's optical raw
/// data is worth taking now, from its latest per-second records (R18): a
/// window taken while the arm moves or the strap is not worn is left out of
/// the blood pressure anyway, so it would only cost the strap's battery and
/// the transfer. Pure computation.
library;

import 'ownoop_bp.dart' show ownoopNoiseMargin;
import 'ownoop_framing.dart';
import 'ownoop_protocol.dart';

/// What the strap's latest records say about a window now.
enum OwnoopWindowCheck {
  /// Worn and still, or nothing recent to go by: take the window.
  go,

  /// No pulse, or the room's temperature instead of the skin's: off the
  /// wrist or on the charger.
  notWorn,

  /// Walking, running or a noisy signal.
  moving,
}

/// The span of latest records the check looks at.
const ownoopCheckSpan = Duration(seconds: 60);

/// Records older than this before [now] say nothing about now.
const ownoopCheckFresh = Duration(minutes: 5);

/// The check from the strap's per-second records in [frames] (whole
/// frames, any order, other records ignored): the [ownoopCheckSpan] up to
/// the latest one, if that is within [ownoopCheckFresh] of [now].
/// Not worn when fewer than half of its seconds have a pulse or a skin
/// temperature of 25–42 °C. Moving when the strap classed a second as
/// walking or running, or the median noise ([ownoop5Noise]) is above the
/// quiet floor of all [frames] plus [ownoopNoiseMargin], as for the blood
/// pressure's windows.
/// [explain] gets the figures behind the answer, for the log.
OwnoopWindowCheck ownoopWindowCheck(
  Iterable<List<int>> frames, {
  required DateTime now,
  void Function(String)? explain,
}) {
  final seconds = <int, List<int>>{};
  for (final b in frames) {
    if (b.length < 85 || b[8] != 47 || b[9] != 18) continue;
    seconds[ownoopU32(b, 15)] = b;
  }
  if (seconds.isEmpty) return OwnoopWindowCheck.go;
  final times = seconds.keys.toList()..sort();
  final latest = times.last;
  final nowSeconds = now.millisecondsSinceEpoch ~/ 1000;
  if (nowSeconds - latest > ownoopCheckFresh.inSeconds) {
    return OwnoopWindowCheck.go;
  }
  final recent = [
    for (final t in times)
      if (t > latest - ownoopCheckSpan.inSeconds) seconds[t]!,
  ];
  var worn = 0;
  for (final b in recent) {
    final hr = b[22];
    final skin = ownoopU16(b, 73);
    if (hr >= 20 && hr <= 250 && skin >= 2500 && skin <= 4200) worn++;
  }
  final walking = recent.where((b) => b[63] == 1 || b[63] == 2).length;
  final all = [for (final b in seconds.values) ?ownoop5Noise(b)]..sort();
  final recentNoise = [for (final b in recent) ?ownoop5Noise(b)]..sort();
  double? cap, noise;
  if (all.isNotEmpty && recentNoise.isNotEmpty) {
    cap = all[(all.length - 1) ~/ 10] + ownoopNoiseMargin;
    noise = recentNoise[recentNoise.length ~/ 2];
  }
  explain?.call(
    '${recent.length} s of ${seconds.length}, worn $worn, walk/run $walking, '
    'noise ${noise?.toStringAsFixed(2) ?? '–'} (limit '
    '${cap?.toStringAsFixed(2) ?? '–'}), '
    '${nowSeconds - latest} s old',
  );
  if (worn * 2 < recent.length) return OwnoopWindowCheck.notWorn;
  if (walking > 0) return OwnoopWindowCheck.moving;
  if (noise != null && cap != null && noise > cap) {
    return OwnoopWindowCheck.moving;
  }
  return OwnoopWindowCheck.go;
}
