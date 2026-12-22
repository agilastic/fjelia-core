import 'dart:typed_data';

import 'package:fjelia_core/services/btwop_device_family.dart';
import 'package:fjelia_core/services/btwop_framing.dart';
import 'package:fjelia_core/services/btwop_window_check.dart';
import 'package:test/test.dart';

void main() {
  final now = DateTime.utc(2026, 12, 13, 12);
  final at = now.millisecondsSinceEpoch ~/ 1000;

  /// The strap's per-second record [ago] seconds before [now].
  List<int> second(
    int ago, {
    int hr = 60,
    int skin = 3300,
    int activity = 0,
    double noise = -5.28,
  }) {
    final inner = Uint8List(112);
    final d = ByteData.sublistView(inner);
    inner[0] = 47;
    inner[1] = 18;
    d.setUint32(7, at - ago, Endian.little);
    inner[14] = hr;
    inner[55] = activity;
    d.setUint16(65, skin, Endian.little);
    d.setFloat32(105, noise, Endian.little);
    return btwopFrame(inner, family: DeviceFamily.btwop5);
  }

  List<List<int>> minutes(int n, List<int> Function(int ago) make) => [
    for (var ago = n * 60; ago > 0; ago--) make(ago),
  ];

  test('worn and still: the window goes', () {
    expect(
      btwopWindowCheck(minutes(30, second), now: now),
      BtwopWindowCheck.go,
    );
  });

  test('without a pulse or at room temperature it is not worn', () {
    final quiet = minutes(30, second);
    expect(
      btwopWindowCheck([
        ...quiet,
        for (var ago = 50; ago > 0; ago--) second(ago, hr: 0),
      ], now: now),
      BtwopWindowCheck.notWorn,
    );
    // On the charger: a pulse reading, but the room's 22 °C.
    expect(
      btwopWindowCheck(minutes(30, (a) => second(a, skin: 2200)), now: now),
      BtwopWindowCheck.notWorn,
    );
  });

  test('walking or a noisy signal in the last minute: moving', () {
    final quiet = minutes(30, second);
    expect(
      btwopWindowCheck([...quiet, second(10, activity: 1)], now: now),
      BtwopWindowCheck.moving,
    );
    expect(
      btwopWindowCheck([
        ...quiet,
        for (var ago = 60; ago > 0; ago--) second(ago, noise: -4.5),
      ], now: now),
      BtwopWindowCheck.moving,
    );
    // Walking earlier, still now: the window goes.
    expect(
      btwopWindowCheck([
        ...minutes(30, (a) => second(a, activity: a > 300 ? 1 : 0)),
      ], now: now),
      BtwopWindowCheck.go,
    );
  });

  test('nothing recent to go by: the window goes', () {
    expect(btwopWindowCheck(const [], now: now), BtwopWindowCheck.go);
    expect(
      btwopWindowCheck([second(600, hr: 0)], now: now),
      BtwopWindowCheck.go,
    );
  });

  test('the figures behind the answer go to the log', () {
    String? said;
    btwopWindowCheck(
      [...minutes(30, second), second(10, activity: 1)],
      now: now,
      explain: (d) => said = d,
    );
    expect(said, contains('walk/run 1'));
    expect(said, contains('worn 60'));
    expect(said, contains('limit -5.03'));
  });
}
