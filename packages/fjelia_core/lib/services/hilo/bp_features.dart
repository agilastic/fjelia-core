/// The pulse features of one 30-second recording, worked out once and kept
/// beside it, so a blood pressure estimate does not measure every pulse of
/// the archive again (22 Dec 2026: 2 of its 2.5 s went into that).
library;

import 'harmonic_phase.dart';
import 'offline_bp.dart';
import 'pulse_rate_variability.dart';
import 'pulse_shape.dart';

/// The version of the features [bpRecordingOf] works out. Raise it whenever
/// [pulseShapeOf], [pulseRateOf] or [harmonicPhasesOf] return something
/// else for the same samples: kept features of an older version are worked
/// out again from their recording. `test/services/hilo/bp_features_test.dart`
/// fails when the features change and this stays.
const bpFeatureVersion = 1;

/// [samples] at [rateHz] measured as the blood pressure model reads them.
BpRecording bpRecordingOf({
  required String id,
  required DateTime start,
  required bool night,
  required List<int> samples,
  required int rateHz,
}) => BpRecording(
  id: id,
  start: start,
  night: night,
  shape: pulseShapeOf(samples, rateHz),
  prv: pulseRateOf(samples, rateHz)?.rmssd,
  harmonics: harmonicPhasesOf(samples, rateHz),
);

/// The features of [r] to keep; [bpRecordingFromJson] reads them back the
/// same, to the last bit.
Map<String, Object?> bpFeaturesToJson(BpRecording r) => {
  'shape': switch (r.shape) {
    null => null,
    final s => {
      'hr': _number(s.heartRate),
      'up': _number(s.upSlope),
      'p1': _number(s.peakTime),
      'w50': _number(s.width50),
      'w75': _number(s.width75),
      'beats': s.beats,
      'clarity': _number(s.clarity),
    },
  },
  'prv': r.prv == null ? null : _number(r.prv!),
  'harmonics': switch (r.harmonics) {
    null => null,
    final h => {
      'second': _number(h.second),
      'third': _number(h.third),
      'beats': h.beats,
    },
  },
};

/// The recording [id] with its kept [features].
BpRecording bpRecordingFromJson({
  required String id,
  required DateTime start,
  required bool night,
  required Map<String, Object?> features,
}) {
  final shape = features['shape'] as Map<String, Object?>?;
  final harmonics = features['harmonics'] as Map<String, Object?>?;
  return BpRecording(
    id: id,
    start: start,
    night: night,
    shape: shape == null
        ? null
        : PulseShape(
            heartRate: _read(shape['hr']),
            upSlope: _read(shape['up']),
            peakTime: _read(shape['p1']),
            width50: _read(shape['w50']),
            width75: _read(shape['w75']),
            beats: shape['beats'] as int,
            clarity: _read(shape['clarity']),
          ),
    prv: features['prv'] == null ? null : _read(features['prv']),
    harmonics: harmonics == null
        ? null
        : HarmonicPhases(
            _read(harmonics['second']),
            _read(harmonics['third']),
            harmonics['beats'] as int,
          ),
  );
}

/// JSON has no NaN or infinity: those go as text.
Object _number(double v) => v.isFinite ? v : v.toString();

double _read(Object? v) => switch (v) {
  final num n => n.toDouble(),
  final String s => double.parse(s),
  _ => throw FormatException('not a number: $v'),
};
