/// Experimental blood pressure from an Ownoop 5 strap's optical raw data
/// (R20 block 0), by a frozen, device-bound personal model. Research only:
/// never promoted to measured BP. The model is fitted on the phone and lives
/// only in app-private storage. The app reads the archive files and hands the
/// decoded frames here; this is pure computation. See
/// docs/ownoop-whoop5-reverse-engineering.md.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'hilo/hilo_raw.dart';
import 'hilo/offline_bp.dart';
import 'hilo/pulse_shape.dart';
import 'ownoop_device_family.dart';
import 'ownoop_framing.dart';

/// The frozen research model's file name, in app-private storage beside the
/// history. The app reads and parses it; the content is passed as [modelJson].
const ownoopBpModelFile = 'ownoop_bp_research_model.json';

/// Research BP estimates from a device's archive. [frames] are the raw frames
/// of every complete `whoop5` chunk for the device (the app decodes the
/// `.json.gz` files; a running sync may add more, so only immutable chunks are
/// read). [modelJson] is the frozen model, [deviceKey] the folder it was
/// fitted for. Pure computation, safe to run in an isolate.
List<OfflineBpEstimate> ownoopBpFromFrames(
  Iterable<List<int>> frames,
  String modelJson,
  String deviceKey,
) {
  final frozen = jsonDecode(modelJson) as Map<String, dynamic>;
  if (frozen['version'] != 1 ||
      frozen['device_key'] != deviceKey ||
      frozen['block'] != 0 ||
      frozen['sample_rate_hz'] != 25 ||
      !const ['A', 'B'].contains(frozen['slot'])) {
    throw const FormatException('Unsupported Ownoop BP research model');
  }
  final model = OfflineBpModel.fromJson(
    (frozen['model'] as Map).cast<String, dynamic>(),
  );
  if (model.version != OfflineBpVersion.v1) {
    throw const FormatException('Ownoop night-mode semantics are unresolved');
  }
  final cutoff = DateTime.parse(frozen['fit_cutoff_utc'] as String);
  final slot = frozen['slot'] as String;
  final records = <int, List<int>>{};
  final conflicts = <int>{};
  final hr = <int, List<int>>{};
  bool sameRecord(List<int> a, List<int> b) {
    for (var i = 9; i < a.length - 4; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  for (final b in frames) {
    if (b.length < 26 || !const [43, 47].contains(b[8])) continue;
    if (!verifyFrame(b, family: DeviceFamily.ownoop5).ok) continue;
    final t = ownoopU32(b, 15);
    if (b[8] == 47 && b[9] == 18 && b[22] >= 20 && b[22] <= 250) {
      hr.putIfAbsent(t, () => []).add(b[22]);
    }
    if (b[9] != 20 || b.length != 2140) continue;
    final previous = records[t];
    if (previous != null && !sameRecord(previous, b)) conflicts.add(t);
    records[t] = b;
  }
  double median(List<num> x) {
    final s = x.map((v) => v.toDouble()).toList()..sort();
    return s.length.isOdd
        ? s[s.length ~/ 2]
        : (s[s.length ~/ 2 - 1] + s[s.length ~/ 2]) / 2;
  }

  bool sameConfig(List<int> a, List<int> b) {
    for (var i = 26; i < 47; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  final estimates = <OfflineBpEstimate>[];
  var run = <List<int>>[];
  void flush() {
    for (var offset = 0; offset + 30 <= run.length; offset += 30) {
      final frames = run.sublist(offset, offset + 30);
      final start = DateTime.fromMillisecondsSinceEpoch(
        ownoopU32(frames.first, 15) * 1000,
        isUtc: true,
      );
      if (start.isBefore(cutoff)) continue;
      final samples = <int>[];
      final reference = <double>[];
      for (final b in frames) {
        final values = hr[ownoopU32(b, 15)];
        if (values != null) reference.add(median(values));
        final data = ByteData.sublistView(Uint8List.fromList(b));
        for (var i = 0; i < 25; i++) {
          samples.add(
            data.getInt32(47 + (slot == 'B' ? 200 : 0) + 4 * i, Endian.little),
          );
        }
      }
      if (reference.length < 24) continue;
      final shape = pulseShapeOf(samples, 25), pulse = pulseOf(samples, 25);
      final ref = median(reference);
      if (shape == null ||
          pulse == null ||
          shape.beats < 6 ||
          shape.clarity < .3 ||
          (shape.heartRate - ref).abs() > 7 ||
          (pulse.bpm - ref).abs() > 7) {
        continue;
      }
      final recording = BpRecording(
        id: 'ownoop-$slot-${start.millisecondsSinceEpoch}',
        start: start,
        night: false,
        shape: shape,
      );
      final value = model.estimate(recording);
      if (value != null &&
          value.systolic.isFinite &&
          value.diastolic.isFinite &&
          value.systolic > value.diastolic) {
        estimates.add(OfflineBpEstimate(recording, value));
      }
    }
    run = [];
  }

  final times = records.keys.toList()..sort();
  for (final t in times) {
    final b = records[t]!;
    if (conflicts.contains(t) || b[26] != 25) {
      flush();
      continue;
    }
    if (run.isNotEmpty &&
        (t != ownoopU32(run.last, 15) + 1 || !sameConfig(run.last, b))) {
      flush();
    }
    run.add(b);
  }
  flush();
  return estimates;
}

/// Whether the research estimates may be drawn at all. A frozen model that
/// learned no slopes returns its calibration level, a near constant that
/// looks like a measurement; and an estimate nobody checked is no reading.
/// So both must hold: the systolic values vary at least [minSpread] mmHg
/// (standard deviation), and at least [minChecks] cuff readings taken after
/// the model was frozen lie within [window] of an estimate.
bool ownoopBpShowable(
  List<OfflineBpEstimate> estimates,
  Iterable<DateTime> cuffReadings, {
  double minSpread = 3,
  int minChecks = 3,
  Duration window = const Duration(minutes: 10),
}) {
  if (estimates.length < 2) return false;
  final sys = [for (final e in estimates) e.value.systolic];
  final mean = sys.reduce((a, b) => a + b) / sys.length;
  final variance =
      sys.map((v) => (v - mean) * (v - mean)).reduce((a, b) => a + b) /
      sys.length;
  if (variance < minSpread * minSpread) return false;
  final first = estimates
      .map((e) => e.recording.start)
      .reduce((a, b) => a.isBefore(b) ? a : b);
  var checks = 0;
  for (final c in cuffReadings) {
    if (c.isBefore(first)) continue;
    if (estimates.any((e) => e.recording.start.difference(c).abs() <= window)) {
      checks++;
    }
  }
  return checks >= minChecks;
}
