import 'package:fjelia_service_api/fjelia_service_api.dart';
import 'package:test/test.dart';

/// The ECG helpers the app's analysis and the service's reading share.
void main() {
  test('correlation: same shape 1, mirrored -1, flat or short 0', () {
    expect(ecgCorrelation([1, 2, 3, 4], [2, 4, 6, 8]), closeTo(1, 1e-9));
    expect(ecgCorrelation([1, 2, 3, 4], [4, 3, 2, 1]), closeTo(-1, 1e-9));
    expect(ecgCorrelation([1, 1, 1], [1, 2, 3]), 0);
    expect(ecgCorrelation([1, 2], [1, 2]), 0);
    // The common length only.
    expect(ecgCorrelation([1, 2, 3, 99], [1, 2, 3]), closeTo(1, 1e-9));
  });

  test('standard deviation of a sample', () {
    expect(ecgStd([2, 4, 4, 4, 5, 5, 7, 9]), closeTo(2.138, 1e-3));
    expect(ecgStd([3]), 0);
  });

  test('context text: missing as na, one decimal, no format characters', () {
    expect(ecgNa(null, ' ms'), 'na');
    expect(ecgNa(412.36, ' ms'), '412.4 ms');
    expect(ecgNa(80, 'bpm'), '80bpm');
    expect(ecgClean(' a,b:[c] '), 'a b  c');
  });
}
