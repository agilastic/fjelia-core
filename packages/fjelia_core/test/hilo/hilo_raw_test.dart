import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fjelia_core/services/hilo/hilo_raw.dart';
import 'package:test/test.dart';

/// A synthetic recording in the band's framing: no real data.
List<HiloRawFrame> _frames(
  List<int> samples, {
  required DateTime start,
  int firstSequence = 10,
  bool endOfTransfer = false,
}) {
  final payload = BytesBuilder()
    ..add(
      (ByteData(4)..setUint32(0, start.millisecondsSinceEpoch ~/ 1000)).buffer
          .asUint8List(),
    )
    ..add([0x00, 0x0c, 0x00, 0x64, 0x01, 0x0c]);
  for (final s in samples) {
    final v = s & 0xffffff;
    payload.add([v >> 16, v >> 8 & 0xff, v & 0xff]);
  }
  payload.add(List.filled(13, 0x0e));
  final bytes = payload.takeBytes();
  final frames = <HiloRawFrame>[];
  var seq = firstSequence;
  for (var o = 0; o < bytes.length; o += 241) {
    final part = bytes.sublist(o, math.min(bytes.length, o + 241));
    frames.add(
      HiloRawFrame(
        seq++,
        Uint8List.fromList([
          o == 0 ? 0xc7 : 0x47,
          seq & 0xff,
          part.length,
          ...part,
        ]),
      ),
    );
  }
  if (endOfTransfer) {
    frames.add(
      HiloRawFrame(
        seq,
        Uint8List.fromList([0x47, 0, 5, 0x93, 0xce, 0x58, 0x0d, 0xde]),
      ),
    );
  }
  return frames;
}

/// A pulse wave at [bpm] on a slow drift, 30 s at 100 Hz.
List<int> _pulse(double bpm, {double noise = 0, int seed = 1}) {
  final r = math.Random(seed);
  return [
    for (var i = 0; i < 3000; i++)
      (20000 * math.pow(math.sin(math.pi * bpm / 60 * i / 100), 2) -
              300 * i +
              noise * (r.nextDouble() - .5))
          .round(),
  ];
}

void main() {
  final start = DateTime.utc(2026, 12, 2, 4, 5, 49);

  test('recordings come apart by their start frames; the transfer\'s end '
      'belongs to none', () {
    final frames = [
      ..._frames(_pulse(52), start: start),
      ..._frames(
        _pulse(66),
        start: start.add(const Duration(minutes: 40)),
        firstSequence: 50,
        endOfTransfer: true,
      ),
    ];
    final transfers = splitHiloRaw(frames);
    expect(transfers, hasLength(2));
    expect(transfers.last.parts.map((p) => p.sequence), isNot(contains(88)));
    final r = HiloRecording.parse(transfers.first.payload)!;
    expect(r.start, start);
    expect(r.sampleRateHz, 100);
    expect(r.samples, hasLength(3000));
    expect(r.duration, const Duration(seconds: 30));
    expect(r.trailer, hasLength(13));
    expect(r.samples.first, _pulse(52).first);
    expect(r.samples[1234], _pulse(52)[1234]);
    // Each part points at the payload in its frame, past the 3 header bytes.
    final p = transfers.first.parts.first;
    expect((p.start, p.end), (3, 244));
  });

  test('negative samples keep their sign', () {
    final r = HiloRecording.parse(
      splitHiloRaw(
        _frames([-1798912, -5, 0, 7, ..._pulse(60).skip(4)], start: start),
      ).single.payload,
    )!;
    expect(r.samples.take(4), [-1798912, -5, 0, 7]);
  });

  test('the pulse rate of a clean signal, a beat not taken for two', () {
    for (final bpm in [45.0, 52.0, 66.0, 90.0, 140.0]) {
      final p = pulseOf(_pulse(bpm), 100)!;
      expect(p.bpm, closeTo(bpm, 1.5), reason: '$bpm');
      expect(p.clarity, greaterThan(.8));
    }
  });

  test('noise without a pulse gives none', () {
    final r = math.Random(3);
    final noise = [for (var i = 0; i < 3000; i++) r.nextInt(40000) - 20000];
    expect(pulseOf(noise, 100), isNull);
    expect(
      pulseOf(_pulse(60).take(300).toList(), 100),
      isNull,
      reason: 'too short',
    );
  });

  test('frames before a start frame or too short are passed over', () {
    expect(
      splitHiloRaw([
        HiloRawFrame(1, Uint8List.fromList([0x47, 1, 2, 9, 9])),
        HiloRawFrame(2, Uint8List.fromList([0x00, 0x26])),
      ]),
      isEmpty,
    );
    expect(HiloRecording.parse(Uint8List(12)), isNull);
  });
}
