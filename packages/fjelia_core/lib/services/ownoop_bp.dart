/// The pulse-wave windows of an Ownoop 5 strap's optical raw data (R20
/// block 0), the input of its research blood pressure ([ownoopBpFit] in
/// ownoop_bp_fit.dart). Research only: never promoted to measured BP. The
/// app reads the archive files and hands the decoded frames here; this is
/// pure computation. See docs/ownoop-whoop5-reverse-engineering.md.
library;

import 'dart:typed_data';

import 'hilo/hilo_raw.dart';
import 'hilo/offline_bp.dart';
import 'hilo/pulse_template.dart';
import 'ownoop_device_family.dart';
import 'ownoop_framing.dart';
import 'ownoop_protocol.dart';

/// How far above the strap's quiet floor a window's median noise may be.
/// On a user's two days of strap data, windows within it had a mean shape
/// clarity of 0.89, those above −5.0 (0.3 over the floor) 0.40–0.56.
const ownoopNoiseMargin = 0.25;

/// The strap's 30-second pulse-wave windows in [frames] (R20 block 0, slot
/// [slot] A or B, 25 Hz), each a [BpRecording] with its pulse shape; only
/// windows whose shape and pulse agree with the strap's heart rate (within
/// 7/min), with at least six beats and a clear shape, where the strap's
/// own signal check agrees: no second rail-pinned, and the window's median
/// noise ([ownoop5Noise]) within [ownoopNoiseMargin] of the strap's quiet
/// floor (its tenth percentile in [frames]). Without that check (older
/// records) only the shape decides.
List<BpRecording> ownoopBpRecordings(
  Iterable<List<int>> frames, {
  required String slot,
}) {
  final records = <int, List<int>>{};
  final conflicts = <int>{};
  final hr = <int, List<int>>{};
  final noise = <int, double>{};
  final pinned = <int>{};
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
      if (ownoop5Noise(b) case final n?) noise[t] = n;
      if (ownoop5Saturated(b)) pinned.add(t);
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

  double? noiseCap;
  if (noise.isNotEmpty) {
    final all = noise.values.toList()..sort();
    noiseCap = all[(all.length - 1) ~/ 10] + ownoopNoiseMargin;
  }
  bool quiet(List<List<int>> window) {
    final seconds = [for (final b in window) ownoopU32(b, 15)];
    if (seconds.any(pinned.contains)) return false;
    final cap = noiseCap;
    if (cap == null) return true;
    final n = [for (final t in seconds) ?noise[t]];
    return n.isEmpty || median(n) <= cap;
  }

  final recordings = <BpRecording>[];
  var run = <List<int>>[];
  void flush() {
    for (var offset = 0; offset + 30 <= run.length; offset += 30) {
      final frames = run.sublist(offset, offset + 30);
      final start = DateTime.fromMillisecondsSinceEpoch(
        ownoopU32(frames.first, 15) * 1000,
        isUtc: true,
      );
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
      if (reference.length < 24 || !quiet(frames)) continue;
      // Finer than the 25 Hz it was sampled at ([pulseTemplateOf]).
      final template = pulseTemplateWithPrvOf(samples, 25);
      final shape = template?.shape, pulse = pulseOf(samples, 25);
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
        prv: template!.rmssd,
      );
      recordings.add(recording);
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
  return recordings;
}
