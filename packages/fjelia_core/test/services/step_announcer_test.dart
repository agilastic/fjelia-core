import 'package:fjelia_core/models/ftms.dart';
import 'package:fjelia_core/models/indoor_recording.dart';
import 'package:fjelia_core/models/training_device.dart';
import 'package:fjelia_core/services/step_announcer.dart';
import 'package:test/test.dart';

final _start = DateTime.utc(2026, 12, 25, 9);

IndoorCapture _run() => IndoorCapture(
  id: 'run',
  startedAt: _start,
  device: const TrainingDevice(id: 'phone', name: 'Fjelia'),
  machine: FtmsMachine.treadmill,
  dataProtocol: 'manual',
  activityTypeOverride: 'running',
  name: 'Run',
  steps: const [
    IndoorStep(label: 'warmup', seconds: 60),
    IndoorStep(label: 'interval', seconds: 20),
    IndoorStep(label: 'recovery', meters: 200),
  ],
);

void _at(IndoorCapture c, int seconds, double meters) {
  c.totals['d'] = meters;
  c.snapshot(_start.add(Duration(seconds: seconds)), seconds * 1000);
}

void main() {
  test('each step at its start, the next one ahead, and the end', () {
    final c = _run(), a = StepAnnouncer();
    final said = <(int, String?, bool)>[];
    for (var s = 0; s <= 160; s++) {
      _at(c, s, s * 3.0);
      final x = a.observe(c);
      if (x != null) said.add((s, x.step?.label, x.soon));
    }
    expect(said, [
      (0, 'warmup', false),
      (50, 'interval', true),
      (60, 'interval', false),
      // The 20-second step is too short to tell the next one ahead.
      (80, 'recovery', false),
      (147, null, false),
    ]);
  });

  test('a step skipped by hand tells the next', () {
    final c = _run(), a = StepAnnouncer();
    _at(c, 0, 0);
    a.observe(c);
    _at(c, 5, 15);
    c.nextStep(_start.add(const Duration(seconds: 5)));
    expect(a.observe(c)?.step?.label, 'interval');
    expect(a.observe(c), isNull);
  });

  test('a restored run is silent about the step it is in', () {
    final c = _run(), a = StepAnnouncer();
    _at(c, 0, 0);
    _at(c, 65, 200);
    expect(a.observe(c), isNull);
    _at(c, 81, 240);
    expect(a.observe(c)?.step?.label, 'recovery');
  });
}
