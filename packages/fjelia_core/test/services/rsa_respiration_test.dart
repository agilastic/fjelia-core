import 'dart:math' as math;

import 'package:fjelia_core/services/rsa_respiration.dart';
import 'package:test/test.dart';

/// Five minutes of beats around [base] ms: swinging with a breath of
/// [breaths] a minute by [breathAmp] ms, and with the slow blood-pressure
/// rhythm (6 a minute) by [mayerAmp] ms.
List<int> beats({
  double breaths = 15,
  double breathAmp = 40,
  double mayerAmp = 0,
  int base = 1000,
  int seconds = 300,
}) {
  final out = <int>[];
  var t = 0.0;
  while (t < seconds) {
    final rr =
        base +
        breathAmp * math.sin(2 * math.pi * breaths / 60 * t) +
        mayerAmp * math.sin(2 * math.pi * 6 / 60 * t);
    out.add(rr.round());
    t += rr / 1000;
  }
  return out;
}

void main() {
  test('the breath in the beat intervals is the breathing rate', () {
    expect(rsaBreathsPerMinute(beats()), closeTo(15, .3));
    expect(rsaBreathsPerMinute(beats(breaths: 11)), closeTo(11, .3));
  });

  test('a stronger slow blood-pressure rhythm does not pass for the breath '
      '(23 Dec 2026: searched from 6, a night of 14.9 read 7)', () {
    expect(
      rsaBreathsPerMinute(beats(breaths: 14, mayerAmp: 80)),
      closeTo(14, .3),
    );
  });

  test('without a rhythm, or with many stray beats, there is no rate', () {
    expect(rsaBreathsPerMinute(beats(breathAmp: 0)), isNull);
    final stray = beats();
    for (var i = 0; i < stray.length; i += 6) {
      stray[i] = 400;
    }
    expect(rsaBreathsPerMinute(stray), isNull);
    expect(rsaBreathsPerMinute(beats(seconds: 60)), isNull);
  });

  test('a night is the median of its clear windows, and needs three', () {
    expect(
      rsaNightBreathsPerMinute([
        beats(breaths: 13),
        beats(breaths: 14),
        beats(breaths: 16),
        beats(breathAmp: 0),
      ]),
      closeTo(14, .3),
    );
    expect(
      rsaNightBreathsPerMinute([beats(), beats(), beats(breathAmp: 0)]),
      isNull,
    );
  });
}
