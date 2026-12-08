import 'package:fjelia_core/services/gpx_parser.dart';
import 'package:fjelia_core/utils/geo.dart';
import 'package:test/test.dart';

void main() {
  test('the climb counts only rises of 3 m above the last turning point, '
      'so GPS jitter adds nothing', () {
    expect(ascentMeters(const []), isNull);
    expect(ascentMeters(const [null, null]), isNull);
    // Jitter of ±2 m around 100 m: no climb.
    expect(ascentMeters(const [100, 102, 99, 101, 100, 98, 101]), 0);
    // Up 50 m with jitter on the way, down 20, up 10 again.
    expect(
      ascentMeters(const [100, 104, 103, 120, 118, 150, 130, 140]),
      closeTo(50 + 10, 1e-9),
    );
    // Missing altitudes are skipped.
    expect(ascentMeters(const [100, null, 110, double.nan, 120]), 20);
  });

  test('a GPX track sums its climb with the same rule', () {
    final points = [
      for (final (i, ele) in [100, 102, 110, 108, 125].indexed)
        '<trkpt lat="52.${i}0" lon="9.70"><ele>$ele</ele>'
            '<time>2026-12-07T16:3$i:00Z</time></trkpt>',
    ];
    final track = parseGpx(
      '<gpx><trk><trkseg>${points.join()}</trkseg></trk></gpx>',
    )!;
    expect(track.ascentMeters, 25);
  });
}
