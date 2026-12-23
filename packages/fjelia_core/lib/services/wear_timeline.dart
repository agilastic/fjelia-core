/// Which device was on the wrist when, and a day's steps from the device
/// worn in each part of it.
///
/// Devices are worn in turns: a watch for a run, a band the rest of the day,
/// another watch on other days (23 Dec 2026: a watch's 6,509 steps of a run
/// against a band's 13,166 for the whole day). A day total from one device
/// misses what it was not worn for, and the sum of two counts the overlap
/// twice. So the day is cut into slots of [wearSlot]; a device was worn in a
/// slot when it recorded a heart rate in it (stored values are at most five
/// minutes apart); each slot counts the steps of the device that was worn in
/// it, the one with the most when several were (both counted the same
/// steps), and the day is the sum of its slots.
///
/// A device that gives only a day total has its steps spread over the slots
/// it was worn in; without a heart rate it is not placed in time, and the day
/// is at least its total. Pure computation.
library;

/// The length of one slot.
const wearSlot = Duration(minutes: 15);

/// The slots of a day (a day changing the clock has four more or fewer;
/// those past the last fall into it).
const wearSlotsPerDay = 96;

/// The `device_day_values` metric holding a device's steps in slot [slot].
String stepsSlotMetric(int slot) => 'steps@$slot';

/// The slot of a `steps@<slot>` metric, or null for another metric.
int? stepsSlotOf(String metric) => metric.startsWith('steps@')
    ? int.tryParse(metric.substring('steps@'.length))
    : null;

/// The slot of [t] in the local day that starts at [dayStart].
int wearSlotOf(DateTime t, DateTime dayStart) {
  final minutes = t.toLocal().difference(dayStart).inMinutes;
  return (minutes ~/ wearSlot.inMinutes).clamp(0, wearSlotsPerDay - 1);
}

/// Each device's worn slots on the day starting at [dayStart], from its
/// heart-rate [samples] (source, time) of that day.
Map<String, Set<int>> wearSlots(
  Iterable<(String, DateTime)> samples,
  DateTime dayStart,
) {
  final end = dayStart.add(const Duration(days: 1));
  final out = <String, Set<int>>{};
  for (final (source, at) in samples) {
    final local = at.toLocal();
    if (local.isBefore(dayStart) || !local.isBefore(end)) continue;
    (out[source] ??= {}).add(wearSlotOf(local, dayStart));
  }
  return out;
}

/// A day's steps from the devices worn in it.
class StitchedSteps {
  const StitchedSteps({
    required this.total,
    required this.mainSource,
    required this.bySource,
  });

  final int total;

  /// The device that gave the most of them: the day's source.
  final String mainSource;

  /// What each device gave to [total].
  final Map<String, int> bySource;

  @override
  String toString() => '$total ($bySource)';
}

/// The day's steps: [slotSteps] per device and slot where a device gives
/// them, [totals] its day total, [worn] its worn slots ([wearSlots]),
/// [priority] the body priority (first is highest) for ties. Null without
/// any steps.
StitchedSteps? stitchDaySteps({
  Map<String, Map<int, double>> slotSteps = const {},
  required Map<String, double> totals,
  Map<String, Set<int>> worn = const {},
  List<String> priority = const [],
}) {
  int rank(String s) {
    final i = priority.indexOf(s);
    return i < 0 ? priority.length : i;
  }

  final slots = <String, Map<int, double>>{
    for (final e in slotSteps.entries)
      if (e.value.isNotEmpty) e.key: e.value,
  };
  // Day totals only: spread over the slots the device was worn in.
  final unplaced = <String, double>{};
  for (final MapEntry(key: source, value: total) in totals.entries) {
    if (slots.containsKey(source) || total <= 0) continue;
    final on = worn[source];
    if (on == null || on.isEmpty) {
      unplaced[source] = total;
      continue;
    }
    slots[source] = {for (final s in on) s: total / on.length};
  }
  if (slots.isEmpty && unplaced.isEmpty) return null;
  final bySource = <String, double>{};
  for (var slot = 0; slot < wearSlotsPerDay; slot++) {
    String? best;
    var most = 0.0;
    for (final MapEntry(key: source, value: steps) in slots.entries) {
      final v = steps[slot] ?? 0;
      if (v <= 0) continue;
      if (best == null ||
          v > most ||
          (v == most && rank(source) < rank(best))) {
        best = source;
        most = v;
      }
    }
    if (best != null) bySource[best] = (bySource[best] ?? 0) + most;
  }
  var total = bySource.values.fold(0.0, (a, b) => a + b);
  // A device not placed in time: the day is at least what it counted.
  for (final MapEntry(key: source, value: steps) in unplaced.entries) {
    if (steps > total) {
      total = steps;
      bySource
        ..clear()
        ..[source] = steps;
    }
  }
  final main = bySource.entries.reduce(
    (a, b) =>
        b.value > a.value || (b.value == a.value && rank(b.key) < rank(a.key))
        ? b
        : a,
  );
  return StitchedSteps(
    total: total.round(),
    mainSource: main.key,
    bySource: {for (final e in bySource.entries) e.key: e.value.round()},
  );
}
