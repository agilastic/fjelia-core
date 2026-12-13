import 'package:fjelia_core/services/toon_compact.dart';
import 'package:test/test.dart';

void main() {
  const activities =
      '[Activities:]\n'
      '- [D:2026-12-10,Type:running,Dur:45min,AvgHR:142,Src:garmin]\n'
      '- [D:2026-12-11,Type:cycling,Dur:90min,AvgHR:128,Src:garmin,'
      'Note:legs heavy]\n'
      '- [D:2026-12-12,Type:running,Dur:30min,AvgHR:150,Src:garmin]\n'
      '[TodayWorkout:Status:planned]';

  test('dated lines become one table: fields once, a constant in the '
      'header, the year once, an empty cell where an entry has none', () {
    expect(
      compactToon(activities),
      '[Activities:]\n'
      '- [Rows:D|Type|Dur|AvgHR|Note|Year=2026|Src=garmin]\n'
      '  12-10|running|45min|142|\n'
      '  12-11|cycling|90min|128|legs heavy\n'
      '  12-12|running|30min|150|\n'
      '[TodayWorkout:Status:planned]',
    );
  });

  test('the table turns back into the same entries', () {
    final back = expandToon(compactToon(activities)).split('\n');
    expect(back.first, '[Activities:]');
    expect(back.last, '[TodayWorkout:Status:planned]');
    expect(
      back[2],
      '- [D:2026-12-11,Type:cycling,Dur:90min,AvgHR:128,Note:legs heavy,'
      'Src:garmin]',
    );
    expect(back, hasLength(5));
  });

  test('what a table cannot hold, or does not make shorter, stays', () {
    // A value with the table's separator.
    const pipe =
        '- [D:2026-12-10,Note:a|b]\n'
        '- [D:2026-12-11,Note:c]';
    expect(compactToon(pipe), pipe);
    // A field present but empty would read as missing.
    const empty =
        '- [D:2026-12-10,Note:]\n'
        '- [D:2026-12-11,Note:x]';
    expect(compactToon(empty), empty);
    // One entry alone.
    const one = '- [D:2026-12-10,Type:run]';
    expect(compactToon(one), one);
    // Dates of two years keep their year.
    final years = compactToon(
      '- [D:2026-12-31,Type:run,Dur:45min]\n'
      '- [D:2027-01-01,Type:run,Dur:30min]\n'
      '- [D:2027-01-02,Type:bike,Dur:60min]',
    );
    expect(years, contains('2026-12-31|run|45min'));
    expect(years, isNot(contains('Year=')));
  });

  test('indented runs stay apart from those at another indent', () {
    const nested =
        '[Schedule:]\n'
        '  - [D:2026-12-14,Type:run,Dur:45min]\n'
        '  - [D:2026-12-15,Type:bike,Dur:60min]\n'
        '- [D:2026-12-16,Type:swim,Dur:30min]';
    final c = compactToon(nested);
    expect(c, startsWith('[Schedule:]\n  - [Rows:D|Type|Dur|Year=2026]\n'));
    expect(c.split('\n').last, '- [D:2026-12-16,Type:swim,Dur:30min]');
    expect(expandToon(c), nested);
  });
}
