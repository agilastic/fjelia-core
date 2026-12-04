import 'dart:typed_data';

import 'package:fjelia_core/services/hilo/hilo_context.dart';
import 'package:test/test.dart';

/// A 0x80 record ending at [end]: [asleep] seconds asleep, [moving] moving,
/// the rest awake at rest (synthetic, no real data).
List<int> _window(DateTime end, {int asleep = 0, int moving = 0}) {
  final rest = 600 - asleep - moving;
  final b = ByteData(18)
    ..setUint8(0, 0x80)
    ..setUint8(1, 16)
    ..setUint32(2, end.millisecondsSinceEpoch ~/ 1000, Endian.little)
    ..setUint16(8, asleep, Endian.little)
    ..setUint16(10, moving, Endian.little)
    ..setUint16(16, rest, Endian.little);
  return b.buffer.asUint8List();
}

/// An event record (0x83) the parser has to step over.
List<int> _event(DateTime at) {
  final b = ByteData(9)
    ..setUint8(0, 0x83)
    ..setUint8(1, 7)
    ..setUint32(2, at.millisecondsSinceEpoch ~/ 1000, Endian.little)
    ..setUint8(6, 2)
    ..setUint8(7, 1)
    ..setUint8(8, 5);
  return b.buffer.asUint8List();
}

/// [records] in the bracelet's framing: 240 payload bytes per frame, so a
/// record runs on into the next frame.
List<Uint8List> _frames(List<int> stream) => [
  for (var o = 0, seq = 0; o < stream.length; o += 240, seq++)
    Uint8List.fromList([
      0x02,
      seq & 0xff,
      seq >> 8,
      0x00,
      ...stream.sublist(o, o + 240 > stream.length ? stream.length : o + 240),
    ]),
];

void main() {
  final evening = DateTime.utc(2026, 12, 1, 21);

  /// Ten-minute windows from 21:00 to 07:00 UTC: asleep from 22:30, awake
  /// 50 minutes from 02:00, asleep again until 06:00.
  List<int> night() {
    final stream = <int>[];
    for (var i = 1; i <= 60; i++) {
      final end = evening.add(Duration(minutes: 10 * i));
      final h = end.difference(evening).inMinutes / 60;
      final asleep = (h > 1.5 && h <= 5) || (h > 5.84 && h <= 9) ? 600 : 0;
      stream.addAll(_window(end, asleep: asleep, moving: asleep == 0 ? 30 : 0));
      if (i % 7 == 0) stream.addAll(_event(end));
    }
    return stream;
  }

  test('records are read across frames, events stepped over', () {
    final records = parseHiloContext(_frames(night()));
    expect(records.where((r) => r.tag == 0x80), hasLength(60));
    expect(records.where((r) => r.tag == 0x83), hasLength(8));
    final windows = hiloActivityWindows(records);
    expect(windows, hasLength(60));
    expect(windows.first.end, evening.add(const Duration(minutes: 10)));
    expect(windows.first.moving, 30);
    expect(windows[20].asleep, 600);
  });

  test('a night joins a waking of 50 minutes; its times and sleep', () {
    final windows = hiloActivityWindows(parseHiloContext(_frames(night())));
    final nights = hiloSleepNights(windows);
    expect(nights, hasLength(1));
    final n = nights.single;
    expect(n.start, DateTime.utc(2026, 12, 1, 22, 30));
    expect(n.end, DateTime.utc(2026, 12, 2, 6));
    expect(n.asleepSeconds, 40 * 600);
    expect(n.awakeSeconds, 50 * 60);
  });

  test('a long waking splits the night; a nap is no night', () {
    final stream = <int>[];
    // Asleep 22:00 to 01:00 (3 h), awake 2 hours, asleep 03:00 to 04:00.
    for (var i = 1; i <= 42; i++) {
      final end = evening.add(Duration(minutes: 10 * i));
      final h = end.difference(evening).inMinutes / 60;
      final asleep = (h > 1 && h <= 4) || (h > 6 && h <= 7) ? 600 : 0;
      stream.addAll(_window(end, asleep: asleep));
    }
    final nights = hiloSleepNights(
      hiloActivityWindows(parseHiloContext(_frames(stream))),
    );
    expect(nights, hasLength(1));
    expect(nights.single.end, DateTime.utc(2026, 12, 2, 1));
  });

  test('windows sent twice count once; noise is no record', () {
    final once = night();
    final records = parseHiloContext(
      _frames([0x01, 0x80, 0xff, ...once, ...once, 0x00, 0x83]),
    );
    expect(hiloActivityWindows(records), hasLength(60));
  });
}
