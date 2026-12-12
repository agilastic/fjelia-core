import 'package:fjelia_core/services/ecg_analysis.dart';
import 'package:test/test.dart';

void main() {
  // 10 minutes at 1000 ms (60 bpm) around 10 minutes at 1200 ms (50 bpm).
  List<double> beats(int n, double rr) => List.filled(n, rr);

  test('the resting rate is the lowest five-minute rate', () {
    final rr = [...beats(600, 1000), ...beats(500, 1200), ...beats(300, 900)];
    expect(restingHeartRateOf(rr), 50);
  });

  test('a recording shorter than five minutes has none', () {
    expect(restingHeartRateOf(beats(200, 1000)), isNull);
    expect(restingHeartRateOf(const []), isNull);
  });

  test('one slow beat does not set it', () {
    final rr = beats(900, 1000);
    rr[400] = 3000;
    expect(restingHeartRateOf(rr), 60);
  });
}
