import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fjelia_core/services/ownoop_bp.dart';
import 'package:fjelia_core/services/hilo/offline_bp.dart';
import 'package:fjelia_core/services/ownoop_device_family.dart';
import 'package:fjelia_core/services/ownoop_framing.dart';
import 'package:test/test.dart';

const startSecond = 1796932800;

void main() {
  late List<List<int>> frames;
  setUp(() {
    frames = [];
    for (var second = 0; second < 60; second++) {
      final record = Uint8List(2128);
      final d = ByteData.sublistView(record);
      record[0] = 47;
      record[1] = 20;
      d.setUint32(3, second, Endian.little);
      d.setUint32(7, startSecond + second, Endian.little);
      record[18] = 25;
      record[19] = 1;
      for (var i = 0; i < 25; i++) {
        // Cross zero so an unsigned reading would create discontinuities.
        final value = (-1000 * math.cos(2 * math.pi * i / 25)).round();
        d.setInt32(39 + 4 * i, value, Endian.little);
        d.setInt32(239 + 4 * i, value, Endian.little);
      }
      frames.add(ownoopFrame(record, family: DeviceFamily.ownoop5));
      final live = Uint8List.fromList(record)..[0] = 43;
      frames.add(ownoopFrame(live, family: DeviceFamily.ownoop5));
      final hr = Uint8List(82);
      final h = ByteData.sublistView(hr);
      hr[0] = 47;
      hr[1] = 18;
      h.setUint32(7, startSecond + second, Endian.little);
      hr[14] = 60;
      frames.add(ownoopFrame(hr, family: DeviceFamily.ownoop5));
    }
  });
  List<BpRecording> windows() => ownoopBpRecordings(frames, slot: 'B');
  List<int> starts() => [
    for (final w in windows()) w.start.millisecondsSinceEpoch ~/ 1000,
  ];

  /// Replaces the per-second records with full ones carrying the strap's
  /// noise ([noise] of the second) and channel status ([status]).
  void withQuality(double Function(int) noise, {int Function(int)? status}) {
    frames.removeWhere((b) => b[8] == 47 && b[9] == 18);
    for (var second = 0; second < 60; second++) {
      final hr = Uint8List(112);
      final h = ByteData.sublistView(hr);
      hr[0] = 47;
      hr[1] = 18;
      h.setUint32(7, startSecond + second, Endian.little);
      hr[14] = 60;
      h.setUint16(67, status?.call(second) ?? 0x0c00, Endian.little);
      h.setFloat32(105, noise(second), Endian.little);
      frames.add(ownoopFrame(hr, family: DeviceFamily.ownoop5));
    }
  }

  test('signed R20 values and live/history deduplication give two windows', () {
    final bad = List<int>.from(frames.first)..[50] ^= 1;
    frames.add(bad);
    final w = windows();
    expect(w, hasLength(2));
    expect(w.last.start.millisecondsSinceEpoch ~/ 1000, startSecond + 30);
    expect(w.last.shape!.heartRate, closeTo(60, 2));
  });

  test('missing seconds cannot be bridged into a pulse window', () {
    frames.removeWhere(
      (b) => b.length == 2140 && ownoopU32(b, 15) == startSecond + 45,
    );
    // The first window stays; none spans the missing second.
    expect(windows().map((w) => w.start.millisecondsSinceEpoch ~/ 1000), [
      startSecond,
    ]);
  });

  test('contradictory samples at one timestamp exclude that second', () {
    final frame = frames.firstWhere(
      (b) => b.length == 2140 && ownoopU32(b, 15) == startSecond + 45,
    );
    final body = List<int>.from(frame.sublist(8, frame.length - 4))..[239] ^= 1;
    frames.add(ownoopFrame(body, family: DeviceFamily.ownoop5));
    expect(windows().map((w) => w.start.millisecondsSinceEpoch ~/ 1000), [
      startSecond,
    ]);
  });

  test('a window the strap measured as noisy is left out', () {
    withQuality((s) => s < 30 ? -5.28 : -4.5);
    expect(starts(), [startSecond]);
    // Quiet throughout: both windows.
    withQuality((_) => -5.28);
    expect(starts(), [startSecond, startSecond + 30]);
  });

  test('a window with a rail-pinned second is left out', () {
    withQuality((_) => -5.28, status: (s) => s == 40 ? 0x1c00 : 0x0c00);
    expect(starts(), [startSecond]);
  });
}
