import 'dart:math' as math;

import 'pulse_shape.dart';

/// When, within a beat, the pulse wave's second and third harmonics lie
/// against its fundamental: the timing of the wave's parts (its upstroke,
/// the reflected wave) over the whole beat rather than at single points.
/// For research.
///
/// Timing only: each harmonic's phase is taken relative to the
/// fundamental's (φₖ − k·φ₁), which removes where the beat lies in the
/// recording; the harmonics' magnitudes are computed with the phases but
/// never kept, so no amplitude or amplitude ratio reaches a model.
class HarmonicPhases {
  const HarmonicPhases(this.second, this.third, this.beats);

  /// φ₂ − 2φ₁ and φ₃ − 3φ₁, in radians (−π to π), the circular mean over
  /// the beats.
  final double second, third;

  /// How many beats the means are of.
  final int beats;
}

/// At least this many beats make the phases.
const harmonicMinBeats = 6;

/// The beats' second-harmonic phases must agree at least this well (the
/// length of their mean as unit vectors, 0 to 1): noise has no phase.
const harmonicMinAgreement = .5;

/// The harmonic phases of [samples] taken at [rateHz]; null with fewer than
/// [harmonicMinBeats] beats of at least a fifth of a second, or when the
/// beats disagree ([harmonicMinAgreement]). Each beat is
/// cut foot to foot ([pulseBeatsOf]), its straight line between the feet
/// taken off, and its harmonics found by a discrete Fourier transform at
/// multiples of the beat's own rate.
HarmonicPhases? harmonicPhasesOf(List<int> samples, int rateHz) {
  final b = pulseBeatsOf(samples, rateHz);
  if (b == null) return null;
  final s = b.smooth;
  final minLength = math.max(4, (rateHz / 5).round());
  var c2 = 0.0, s2 = 0.0, c3 = 0.0, s3 = 0.0;
  var n = 0;
  for (var f = 0; f + 1 < b.feet.length; f++) {
    final a = b.feet[f], e = b.feet[f + 1];
    final length = e - a;
    if (length < minLength) continue;
    double phase(int k) {
      var re = 0.0, im = 0.0;
      for (var i = 0; i < length; i++) {
        final v = s[a + i] - (s[a] + (s[e] - s[a]) * i / length);
        final angle = 2 * math.pi * k * i / length;
        re += v * math.cos(angle);
        im -= v * math.sin(angle);
      }
      return math.atan2(im, re);
    }

    final p1 = phase(1);
    final d2 = phase(2) - 2 * p1, d3 = phase(3) - 3 * p1;
    c2 += math.cos(d2);
    s2 += math.sin(d2);
    c3 += math.cos(d3);
    s3 += math.sin(d3);
    n++;
  }
  if (n < harmonicMinBeats ||
      math.sqrt(c2 * c2 + s2 * s2) / n < harmonicMinAgreement) {
    return null;
  }
  return HarmonicPhases(math.atan2(s2, c2), math.atan2(s3, c3), n);
}
