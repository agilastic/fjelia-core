import 'dart:convert';
import 'dart:math' as math;

import 'package:fjelia_core/services/hilo/bp_features.dart';
import 'package:fjelia_core/services/hilo/harmonic_phase.dart';
import 'package:fjelia_core/services/hilo/offline_bp.dart';
import 'package:fjelia_core/services/hilo/pulse_shape.dart';
import 'package:test/test.dart';

/// A synthetic 30 s recording at 100 Hz: 62 beats a minute, a systolic and
/// a reflected wave, a little noise, turned over as the bracelet sends it.
/// No physiological meaning is claimed.
List<int> pulse() => [
  for (var i = 0; i < 3000; i++)
    () {
      final t = (i / 100 * 62 / 60) % 1;
      double g(double c, double w) => math.exp(-math.pow((t - c) / w, 2));
      final v = g(.2, .08) + .4 * g(.45, .1) + .01 * math.sin(i * .37);
      return (-v * 100000).round();
    }(),
];

void main() {
  test('the features of a fixed pulse stay what they were: when they '
      'change, raise bpFeatureVersion (kept features are then worked out '
      'again) and update the values here', () {
    final r = bpRecordingOf(
      id: 'fixed',
      start: DateTime.utc(2026, 12, 22),
      night: true,
      samples: pulse(),
      rateHz: 100,
    );
    final shape = r.shape!;
    const close = 1e-9;
    expect(bpFeatureVersion, 1, reason: 'the values below are version 1');
    expect(shape.heartRate, closeTo(59.70149253731344, close));
    expect(shape.upSlope, closeTo(9.656013946202053, close));
    expect(shape.peakTime, closeTo(0.37185, close));
    expect(shape.width50, closeTo(0.13065, close));
    expect(shape.width75, closeTo(0.07035, close));
    expect(shape.beats, 16);
    expect(shape.clarity, closeTo(0.9675735598010166, close));
    expect(r.prv, closeTo(6.942822715563744, close));
    expect(r.harmonics!.second, closeTo(0.8973103364989113, close));
    expect(r.harmonics!.third, closeTo(1.6831560621065424, close));
    expect(r.harmonics!.beats, 30);
  });

  test('kept features read back exactly, through JSON text', () {
    final r = bpRecordingOf(
      id: 'fixed',
      start: DateTime.utc(2026, 12, 22),
      night: false,
      samples: pulse(),
      rateHz: 100,
    );
    final back = bpRecordingFromJson(
      id: r.id,
      start: r.start,
      night: r.night,
      features:
          jsonDecode(jsonEncode(bpFeaturesToJson(r))) as Map<String, Object?>,
    );
    for (final f in ['hr', 'up_slope', 'p1_t', 'w50_s', 'w75_s']) {
      expect(back.shape![f], r.shape![f], reason: f);
    }
    expect(back.shape!.beats, r.shape!.beats);
    expect(back.shape!.clarity, r.shape!.clarity);
    expect(back.prv, r.prv);
    expect(back.harmonics!.second, r.harmonics!.second);
    expect(back.harmonics!.third, r.harmonics!.third);
    expect(back.night, isFalse);
  });

  test('missing features and non-finite numbers survive the round trip', () {
    final r = BpRecording(
      id: 'odd',
      start: DateTime.utc(2026, 12, 22),
      night: true,
      shape: const PulseShape(
        heartRate: double.nan,
        upSlope: double.infinity,
        peakTime: .3,
        width50: .1,
        width75: .05,
        beats: 6,
        clarity: .9,
      ),
      harmonics: const HarmonicPhases(.1, .2, 6),
    );
    final back = bpRecordingFromJson(
      id: r.id,
      start: r.start,
      night: r.night,
      features:
          jsonDecode(jsonEncode(bpFeaturesToJson(r))) as Map<String, Object?>,
    );
    expect(back.shape!.heartRate.isNaN, isTrue);
    expect(back.shape!.upSlope, double.infinity);
    expect(back.prv, isNull);
    final none = bpRecordingFromJson(
      id: 'none',
      start: r.start,
      night: true,
      features: bpFeaturesToJson(
        BpRecording(id: 'none', start: r.start, night: true, shape: null),
      ),
    );
    expect(none.shape, isNull);
    expect(none.harmonics, isNull);
  });
}
