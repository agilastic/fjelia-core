/// Older blood pressure readings kept as one weighted mean per device and
/// hour: the trend and the day/night pattern stay, the stream's thousands of
/// rows go. Reference readings (a cuff, one typed in, a bracelet's set-up)
/// always stay as measured. Pure computation.
library;

import 'data_providers.dart' show bpSourceOfType;

/// Readings older than this many days are merged per hour.
const bpHourlyAfterDays = 7;

/// Readings that always stay as measured: deliberate, rare, and what the
/// estimates are checked against.
const bpReferenceTypes = {
  'CUFF',
  'OMRON',
  'BLE_STANDARD',
  'MANUAL',
  'HILO_CUFF',
  'INIT',
};

/// Estimates worked out from a pulse wave: each its own series.
const _estimateTypes = {'OFFLINE', 'OWNOOP'};

/// One stored reading, as the merge needs it; [count] the readings it
/// already stands for.
typedef BpRow = ({
  int id,
  DateTime measuredAt,
  int systolic,
  int diastolic,
  int heartRate,
  String type,
  String? source,
  String kind,
  String? dayNightTag,
  bool? isBedTime,
  bool? isWakeUpTime,
  String timezone,
  int count,
  bool hourMean,
});

/// The sync id of the mean of [device]'s [kind] readings in the UTC hour
/// of [hour]: the same on every device that works it out, so a computer's
/// own mean and the phone's are one record.
String bpHourSyncId(String device, String kind, DateTime hour) {
  final h = hour.toUtc();
  String two(int v) => v.toString().padLeft(2, '0');
  return 'bp-hour:$device:$kind:${h.year}-${two(h.month)}-${two(h.day)}'
      'T${two(h.hour)}';
}

/// The mean that takes the place of the rows [replaces]; with [keep], the
/// hour's mean is there already (from another device) and the rows it
/// stands for only go.
class BpHourMean {
  const BpHourMean({
    required this.syncId,
    this.keep,
    required this.replaces,
    required this.measuredAt,
    required this.systolic,
    required this.diastolic,
    required this.heartRate,
    required this.type,
    required this.source,
    required this.kind,
    required this.dayNightTag,
    required this.isBedTime,
    required this.isWakeUpTime,
    required this.timezone,
    required this.count,
  });
  final String syncId;
  final int? keep;
  final List<int> replaces;
  final DateTime measuredAt;
  final int systolic, diastolic, heartRate, count;
  final String type, kind, timezone;
  final String? source, dayNightTag;
  final bool? isBedTime, isWakeUpTime;
}

/// Whether [type] is a reference reading that always stays.
bool isBpReference(String type) =>
    bpReferenceTypes.contains(type.toUpperCase());

/// The device a reading belongs to: its source, each estimate on its own.
String _device(BpRow r) {
  final type = r.type.toUpperCase();
  if (_estimateTypes.contains(type)) return type;
  return r.source ?? bpSourceOfType(r.type);
}

/// Per device (and measured or derived) and UTC hour with more than one
/// reading: the mean of its readings, each weighted by the readings it
/// stands for ([BpRow.count]), at their weighted mean time; the night tag
/// and the reading type of most weight, bed and wake-up time if any had it.
/// An hour whose mean is there already ([BpRow.hourMean], from another
/// device) keeps it, and its other rows only go. Reference readings are
/// left out; an hour merged to one row is left as it is, so the merge runs
/// again safely and gives the same on every device.
List<BpHourMean> bpHourlyMeans(Iterable<BpRow> rows) {
  final groups = <(String, String, int), List<BpRow>>{};
  for (final r in rows) {
    if (isBpReference(r.type)) continue;
    final hour = r.measuredAt.toUtc().millisecondsSinceEpoch ~/ 3600000;
    (groups[(_device(r), r.kind, hour)] ??= []).add(r);
  }
  T mostWeight<T>(List<BpRow> g, T Function(BpRow) of) {
    final w = <T, int>{};
    for (final r in g) {
      w[of(r)] = (w[of(r)] ?? 0) + r.count;
    }
    return (w.entries.toList()..sort((a, b) => b.value - a.value)).first.key;
  }

  return [
    for (final MapEntry(key: (device, kind, hour), value: g) in groups.entries)
      if (g.length > 1)
        () {
          final syncId = bpHourSyncId(
            device,
            kind,
            DateTime.fromMillisecondsSinceEpoch(hour * 3600000, isUtc: true),
          );
          final there = g.where((r) => r.hourMean).firstOrNull;
          if (there != null) {
            return BpHourMean(
              syncId: syncId,
              keep: there.id,
              replaces: [
                for (final r in g)
                  if (r.id != there.id) r.id,
              ],
              measuredAt: there.measuredAt,
              systolic: there.systolic,
              diastolic: there.diastolic,
              heartRate: there.heartRate,
              type: there.type,
              source: there.source,
              kind: there.kind,
              dayNightTag: there.dayNightTag,
              isBedTime: there.isBedTime,
              isWakeUpTime: there.isWakeUpTime,
              timezone: there.timezone,
              count: there.count,
            );
          }
          final n = g.fold(0, (s, r) => s + r.count);
          double mean(num Function(BpRow) of) =>
              g.fold(0.0, (s, r) => s + of(r) * r.count) / n;
          final at = mean((r) => r.measuredAt.millisecondsSinceEpoch);
          final first = g.reduce(
            (a, b) => a.measuredAt.isBefore(b.measuredAt) ? a : b,
          );
          return BpHourMean(
            syncId: syncId,
            replaces: [for (final r in g) r.id],
            measuredAt: DateTime.fromMillisecondsSinceEpoch(at.round()),
            systolic: mean((r) => r.systolic).round(),
            diastolic: mean((r) => r.diastolic).round(),
            heartRate: mean((r) => r.heartRate).round(),
            type: mostWeight(g, (r) => r.type),
            source: first.source,
            kind: first.kind,
            dayNightTag: mostWeight(g, (r) => r.dayNightTag),
            isBedTime: g.any((r) => r.isBedTime ?? false) ? true : null,
            isWakeUpTime: g.any((r) => r.isWakeUpTime ?? false) ? true : null,
            timezone: first.timezone,
            count: n,
          );
        }(),
  ];
}
