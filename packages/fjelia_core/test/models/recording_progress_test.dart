import 'dart:convert';

import 'package:fjelia_core/models/activity_location.dart';
import 'package:fjelia_core/models/ftms.dart';
import 'package:fjelia_core/models/indoor_recording.dart';
import 'package:fjelia_core/models/training_device.dart';
import 'package:test/test.dart';

final _start = DateTime.utc(2026, 12, 25, 9);

void main() {
  late IndoorCapture c;
  void run(int from, int to) {
    for (var s = from; s < to; s++) {
      final at = _start.add(Duration(seconds: s));
      c.ingestLocation(
        ActivityLocation(
          at: at,
          latitude: 60 + s * .00003,
          longitude: 5,
          accuracy: 5,
          speed: 3.3,
        ),
        at,
        recording: true,
      );
      c.snapshot(at, s * 1000);
    }
  }

  Map<String, dynamic> whole() =>
      jsonDecode(jsonEncode(c.toJson())) as Map<String, dynamic>;
  String since(int sample, int route) =>
      jsonEncode(c.progressJson(fromSample: sample, fromRoute: route));

  setUp(() {
    c = IndoorCapture(
      id: 'run',
      startedAt: _start,
      device: const TrainingDevice(id: 'phone', name: 'Fjelia'),
      machine: FtmsMachine.treadmill,
      dataProtocol: 'manual',
      activityTypeOverride: 'running',
      name: 'Run',
      gpsEnabled: true,
    );
  });

  test('the lines on top of a saved recording are the recording', () {
    run(0, 10);
    final saved = whole();
    run(10, 15);
    final first = since(10, 10);
    c.lap(_start.add(const Duration(seconds: 14)));
    run(15, 20);
    final second = since(15, 15);
    final back = IndoorCapture.withProgress(saved, [first, second])!;
    expect(jsonEncode(back), jsonEncode(whole()));
    expect(IndoorCapture.fromJson(back).laps.length, 2);
    expect((jsonDecode(second) as Map)['samples'], hasLength(5));
  });

  test('a torn last line costs only itself', () {
    run(0, 10);
    final saved = whole();
    run(10, 15);
    final first = since(10, 10);
    final upTo = whole();
    run(15, 20);
    final torn = since(15, 15).substring(0, 80);
    expect(
      jsonEncode(IndoorCapture.withProgress(saved, [first, torn])),
      jsonEncode(upTo),
    );
  });

  test('lines older than the saved recording, or after a gap, change '
      'nothing', () {
    run(0, 10);
    final old = since(0, 0);
    run(10, 15);
    final saved = whole();
    run(15, 25);
    expect(IndoorCapture.withProgress(saved, [old]), isNull);
    expect(IndoorCapture.withProgress(saved, [since(20, 20)]), isNull);
    expect(IndoorCapture.withProgress(saved, const []), isNull);
  });
}
