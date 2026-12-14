import 'dart:typed_data';

import 'package:fjelia_core/services/ownoop_device_family.dart';
import 'package:fjelia_core/services/ownoop_framing.dart';
import 'package:fjelia_core/services/ownoop_window_check.dart';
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
    return ownoopFrame(inner, family: DeviceFamily.ownoop5);
  }

  List<List<int>> minutes(int n, List<int> Function(int ago) make) => [
    for (var ago = n * 60; ago > 0; ago--) make(ago),
  ];

  test('worn and still: the window goes', () {
    expect(
      ownoopWindowCheck(minutes(30, second), now: now),
      OwnoopWindowCheck.go,
    );
  });

  test('without a pulse or at room temperature it is not worn', () {
    final quiet = minutes(30, second);
    expect(
      ownoopWindowCheck([
        ...quiet,
        for (var ago = 50; ago > 0; ago--) second(ago, hr: 0),
      ], now: now),
      OwnoopWindowCheck.notWorn,
    );
    // On the charger: a pulse reading, but the room's 22 °C.
    expect(
      ownoopWindowCheck(minutes(30, (a) => second(a, skin: 2200)), now: now),
      OwnoopWindowCheck.notWorn,
    );
  });

  test('walking or a noisy signal in the last minute: moving', () {
    final quiet = minutes(30, second);
    expect(
      ownoopWindowCheck([...quiet, second(10, activity: 1)], now: now),
      OwnoopWindowCheck.moving,
    );
    expect(
      ownoopWindowCheck([
        ...quiet,
        for (var ago = 60; ago > 0; ago--) second(ago, noise: -4.5),
      ], now: now),
      OwnoopWindowCheck.moving,
    );
    // Walking earlier, still now: the window goes.
    expect(
      ownoopWindowCheck([
        ...minutes(30, (a) => second(a, activity: a > 300 ? 1 : 0)),
      ], now: now),
      OwnoopWindowCheck.go,
    );
  });

  test('nothing recent to go by: the window goes', () {
    expect(ownoopWindowCheck(const [], now: now), OwnoopWindowCheck.go);
    expect(
      ownoopWindowCheck([second(600, hr: 0)], now: now),
      OwnoopWindowCheck.go,
    );
  });

  test('the figures behind the answer go to the log', () {
    String? said;
    ownoopWindowCheck(
      [...minutes(30, second), second(10, activity: 1)],
      now: now,
      explain: (d) => said = d,
    );
    expect(said, contains('walk/run 1'));
    expect(said, contains('worn 60'));
    expect(said, contains('limit -5.03'));
  });
}
