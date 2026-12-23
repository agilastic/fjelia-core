import 'package:fjelia_core/services/wear_timeline.dart';
import 'package:test/test.dart';

void main() {
  final day = DateTime(2026, 12, 23);
  DateTime at(int h, [int m = 0]) => DateTime(2026, 12, 23, h, m);

  test('worn slots from heart rate, of that day only', () {
    final worn = wearSlots([
      ('garmin_api', at(17)),
      ('garmin_api', at(17, 20)),
      ('whoop', at(0, 5)),
      ('whoop', DateTime(2026, 12, 24, 0, 5)),
    ], day);
    expect(worn['garmin_api'], {68, 69});
    expect(worn['whoop'], {0});
  });

  test('a band all day and a watch for the run: the run is not counted '
      'twice and the day is not cut to the run', () {
    // The band: 100 steps a slot all day, 1,600 a slot in the 40-min run.
    final band = {
      for (var s = 0; s < wearSlotsPerDay; s++)
        s: s >= 68 && s < 71 ? 1600.0 : 100.0,
    };
    final r = stitchDaySteps(
      slotSteps: {'whoop': band},
      // The watch gives a day total only, worn for the run.
      totals: {'whoop': 14100, 'garmin_api': 5100},
      worn: {
        'whoop': {for (var s = 0; s < wearSlotsPerDay; s++) s},
        'garmin_api': {68, 69, 70},
      },
    )!;
    // 93 slots of the band, three of the run at the watch's 1,700 each.
    expect(r.total, 93 * 100 + 3 * 1700);
    expect(r.mainSource, 'whoop');
    expect(r.bySource, {'whoop': 9300, 'garmin_api': 5100});
  });

  test('a watch in the morning, a band in the afternoon: both halves', () {
    final r = stitchDaySteps(
      totals: {'garmin_api': 4000, 'whoop': 6000},
      worn: {
        'garmin_api': {for (var s = 28; s < 48; s++) s},
        'whoop': {for (var s = 52; s < 80; s++) s},
      },
    )!;
    expect(r.total, 10000);
    expect(r.mainSource, 'whoop');
  });

  test('a device not placed in time: the day is at least its total', () {
    final r = stitchDaySteps(
      totals: {'polar': 9000, 'whoop': 3000},
      worn: {
        'whoop': {for (var s = 40; s < 50; s++) s},
      },
    )!;
    expect(r.total, 9000);
    expect(r.mainSource, 'polar');
  });

  test('same steps in a slot: the priority decides', () {
    final r = stitchDaySteps(
      totals: {'a': 1000, 'b': 1000},
      worn: {
        'a': {10},
        'b': {10},
      },
      priority: ['b', 'a'],
    )!;
    expect((r.total, r.mainSource), (1000, 'b'));
  });

  test('no steps: null', () {
    expect(stitchDaySteps(totals: const {}), isNull);
  });
}
