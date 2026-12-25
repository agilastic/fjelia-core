import 'dart:convert';

import 'package:fjelia_core/models/ftms.dart';
import 'package:fjelia_core/models/indoor_recording.dart';
import 'package:fjelia_core/models/training_device.dart';
import 'package:fjelia_core/services/split_announcer.dart';
import 'package:test/test.dart';

final _start = DateTime.utc(2026, 12, 25, 9);

IndoorCapture _run({String type = 'running', int? autoLap}) => IndoorCapture(
  id: 'run',
  startedAt: _start,
  device: const TrainingDevice(id: 'phone', name: 'Fjelia'),
  machine: FtmsMachine.treadmill,
  dataProtocol: 'manual',
  activityTypeOverride: type,
  name: 'Run',
  autoLapMeters: autoLap,
  spokenSplits: true,
);

/// The next sample, [meters] into the run after [seconds].
void _at(IndoorCapture c, double seconds, double meters) {
  c.totals['d'] = meters;
  c.snapshot(
    _start.add(Duration(milliseconds: (seconds * 1000).round())),
    (seconds * 1000).round(),
  );
}

void main() {
  group('automatic laps', () {
    test('end at their exact distance, between two samples', () {
      final c = _run(autoLap: 1000);
      _at(c, 0, 0);
      _at(c, 298, 990);
      expect(c.laps, isEmpty);
      _at(c, 304, 1010);
      expect(c.laps.length, 2);
      expect(c.laps.first.seconds, closeTo(301, .001));
      expect(c.laps.first.meters, 1000);
      expect(c.laps.first.auto, isTrue);
      expect(c.laps.last.auto, isFalse, reason: 'still running');
      expect(
        c.events.last['ended_at'],
        _start.add(const Duration(seconds: 301)).toIso8601String(),
      );
    });

    test('count from a lap taken by hand', () {
      final c = _run(autoLap: 1000);
      _at(c, 0, 0);
      _at(c, 100, 400);
      expect(c.lap(_start.add(const Duration(seconds: 100))), isTrue);
      _at(c, 280, 1100);
      expect(c.laps.length, 2);
      _at(c, 400, 1400);
      expect([for (final l in c.laps) l.meters], [400, 1000, 0]);
      expect([for (final l in c.laps) l.auto], [false, true, false]);
    });

    test('several at once after a gap, and none when switched off', () {
      final c = _run(autoLap: 1000);
      _at(c, 0, 0);
      _at(c, 600, 2500);
      expect([for (final l in c.laps) l.seconds], [240, 240, 120]);
      final off = _run();
      _at(off, 0, 0);
      _at(off, 600, 2500);
      expect(off.laps, isEmpty);
    });

    test('go on after a restore', () {
      final c = _run(autoLap: 1000);
      _at(c, 0, 0);
      _at(c, 300, 1000);
      final back = IndoorCapture.fromJson(
        jsonDecode(jsonEncode(c.toJson())) as Map<String, dynamic>,
      );
      expect(back.spokenSplits, isTrue);
      _at(back, 620, 2000);
      expect([for (final l in back.laps) l.seconds], [300, 320, 0]);
    });
  });

  group('read aloud', () {
    test('each kilometre once, with its own time and the whole', () {
      final c = _run(), a = SplitAnnouncer();
      _at(c, 0, 0);
      expect(a.observe(c), isNull);
      _at(c, 300, 1000);
      final first = a.observe(c)!;
      expect(
        (first.split.seconds, first.seconds, first.meters),
        (300, 300, 1000),
      );
      _at(c, 301, 1003);
      expect(a.observe(c), isNull);
      _at(c, 620, 2000);
      final second = a.observe(c)!;
      expect(
        (second.split.seconds, second.seconds, second.meters),
        (320, 620, 2000),
      );
    });

    test('waits for the sample when the distance runs ahead', () {
      final c = _run(), a = SplitAnnouncer();
      _at(c, 0, 0);
      a.observe(c);
      _at(c, 299, 998);
      c.totals['d'] = 1001;
      expect(a.observe(c), isNull);
      _at(c, 300, 1001);
      expect(a.observe(c), isNotNull);
    });

    test('a restored run is silent about what it already has', () {
      final c = _run(), a = SplitAnnouncer();
      _at(c, 0, 0);
      _at(c, 900, 3400);
      expect(a.observe(c), isNull);
      _at(c, 1100, 4000);
      expect(a.observe(c)!.meters, 4000);
    });

    test('the whole time counts from the start, before the first fix', () {
      final c = _run(), a = SplitAnnouncer();
      c.snapshot(_start.add(const Duration(seconds: 2)), 2000);
      a.observe(c);
      _at(c, 8, 0);
      _at(c, 308, 1000);
      final said = a.observe(c)!;
      expect((said.split.seconds, said.seconds), (300, 308));
    });

    test('a ride every five kilometres', () {
      final c = _run(type: 'cycling'), a = SplitAnnouncer();
      _at(c, 0, 0);
      a.observe(c);
      _at(c, 200, 1500);
      expect(a.observe(c), isNull);
      _at(c, 700, 5000);
      expect(a.observe(c)!.split.meters, 5000);
    });
  });
}
