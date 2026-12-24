import 'package:fjelia_core/models/activity_location.dart';
import 'package:fjelia_core/services/auto_pause.dart';
import 'package:test/test.dart';

void main() {
  final start = DateTime.utc(2026, 12, 24, 10);

  /// One fix a second at each of [speeds]; [measured] false leaves the
  /// GPS's own speed out. Returns the seconds of each change.
  List<(int, bool)> run(
    AutoPause auto,
    List<double> speeds, {
    bool measured = true,
    double accuracy = 5,
    Set<int> lost = const {},
  }) {
    final out = <(int, bool)>[];
    var metres = 0.0;
    for (final (i, v) in speeds.indexed) {
      metres += v;
      if (lost.contains(i)) continue;
      final change = auto.observe(
        ActivityLocation(
          at: start.add(Duration(seconds: i)),
          latitude: 52 + metres / 111195,
          longitude: 9,
          accuracy: accuracy,
          speed: measured ? v : null,
        ),
      );
      if (change != null) out.add((i, change));
    }
    return out;
  }

  List<double> at(double v, int seconds) => List.filled(seconds, v);

  test('pauses at the light and goes on with the first steps', () {
    final changes = run(AutoPause('running'), [
      ...at(3, 20),
      ...at(0, 30),
      ...at(3, 10),
    ]);
    expect(changes.map((c) => c.$2), [true, false]);
    expect(changes.first.$1, inInclusiveRange(24, 26));
    expect(changes.last.$1, inInclusiveRange(51, 53));
  });
  test('the same without a speed from the GPS', () {
    final changes = run(AutoPause('running'), [
      ...at(3, 20),
      ...at(0, 30),
      ...at(3, 10),
    ], measured: false);
    expect(changes.map((c) => c.$2), [true, false]);
  });
  test('a short stop and a steep, slow climb do not pause', () {
    expect(
      run(AutoPause('running'), [...at(3, 9), ...at(0, 4), ...at(3, 9)]),
      isEmpty,
    );
    expect(run(AutoPause('running'), at(.55, 60)), isEmpty);
    expect(run(AutoPause('walking'), at(.8, 60)), isEmpty);
  });
  test('no signal is not standing still', () {
    final changes = run(
      AutoPause('running'),
      at(3, 90),
      lost: {for (var i = 20; i < 60; i++) i},
    );
    expect(changes, isEmpty);
    expect(run(AutoPause('running'), at(0, 60), accuracy: 60), isEmpty);
  });
  test('a phone that only wanders stays paused', () {
    final auto = AutoPause('walking');
    run(auto, at(0, 10));
    expect(auto.paused, isTrue);
    for (var i = 0; i < 20; i++) {
      // Jumps of a metre, with a speed the GPS makes up.
      auto.observe(
        ActivityLocation(
          at: start.add(Duration(seconds: 10 + i)),
          latitude: 52 + (i.isEven ? 1 : 0) / 111195,
          longitude: 9,
          accuracy: 8,
          speed: .9,
        ),
      );
    }
    expect(auto.paused, isTrue);
  });
}
