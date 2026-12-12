import 'package:fjelia_core/services/hilo/offline_bp.dart';
import 'package:fjelia_core/services/ownoop_bp.dart';
import 'package:test/test.dart';

void main() {
  final t0 = DateTime.utc(2026, 12, 11);
  List<OfflineBpEstimate> series(List<double> systolic) => [
    for (final (i, s) in systolic.indexed)
      OfflineBpEstimate(
        BpRecording(
          id: '$i',
          start: t0.add(Duration(minutes: 30 * i)),
          night: false,
          shape: null,
        ),
        BpValue(s, 75),
      ),
  ];
  final varying = series([118, 124, 131, 137, 129, 121, 126, 134]);
  final checks = [
    t0.add(const Duration(minutes: 5)),
    t0.add(const Duration(minutes: 95)),
    t0.add(const Duration(minutes: 180)),
  ];

  test('a near constant is not drawn, however often it was checked', () {
    // As the strap's model gave it from 10 to 12 Dec: 130 ± 0.9.
    final flat = series([130, 129, 130, 131, 130, 129, 130, 130]);
    expect(ownoopBpShowable(flat, checks), isFalse);
  });

  test('a varying series is drawn only after three cuff checks', () {
    expect(ownoopBpShowable(varying, const []), isFalse);
    expect(ownoopBpShowable(varying, checks.take(2)), isFalse);
    expect(ownoopBpShowable(varying, checks), isTrue);
  });

  test('cuff readings before the estimates or far from them do not count', () {
    final early = [
      for (var i = 1; i <= 3; i++) t0.subtract(Duration(hours: i)),
    ];
    final far = [
      for (var i = 0; i < 3; i++) t0.add(Duration(minutes: 30 * i + 15 + 1)),
    ];
    expect(ownoopBpShowable(varying, early), isFalse);
    expect(ownoopBpShowable(varying, far), isFalse);
  });
}
