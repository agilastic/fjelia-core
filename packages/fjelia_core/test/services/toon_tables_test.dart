import 'package:fjelia_core/services/toon_tables.dart';
import 'package:test/test.dart';

void main() {
  test('dated lines with the same fields become one table', () {
    const toon =
        '[Activities:last 60 days]\n'
        '- [D:2026-11-25,Type:running,Dur:38.5m,AvgHR:134]\n'
        '- [D:2026-11-23,Type:cycling,Dur:60m,AvgHR:121]\n'
        '- [D:2026-11-21,Type:running,Dur:45m,AvgHR:140]\n'
        '[Sleep:Latest:2026-12-03]';
    expect(
      tabulateToon(toon),
      '[Activities:last 60 days]\n'
      '- [Rows:D|Type|Dur|AvgHR]\n'
      '  2026-11-25|running|38.5m|134\n'
      '  2026-11-23|cycling|60m|121\n'
      '  2026-11-21|running|45m|140\n'
      '[Sleep:Latest:2026-12-03]',
    );
  });

  test('short runs, other fields and values with | stay as lines', () {
    const toon =
        '- [D:2026-11-20,Left:63kg,Right:60kg]\n'
        '- [D:2026-11-10,Left:63kg,Right:64kg]\n'
        '- [D:2026-11-25,Type:a|b,Dur:3m]\n'
        '- [D:2026-11-24,Type:run,Dur:3m]\n'
        '- [D:2026-11-23,Type:run,Dur:3m,Load:5]';
    expect(tabulateToon(toon), toon);
  });

  test('values keep their own colons and plus signs', () {
    const toon =
        '- [D:2026-11-25,HRZones:Z1:30%/Z2:20%,Steps:warmup/10m+interval/5m]\n'
        '- [D:2026-11-24,HRZones:Z1:10%/Z2:90%,Steps:rest/2m]\n'
        '- [D:2026-11-23,HRZones:Z1:50%/Z2:50%,Steps:step]';
    expect(
      tabulateToon(toon).split('\n'),
      [
        '- [Rows:D|HRZones|Steps]',
        '  2026-11-25|Z1:30%/Z2:20%|warmup/10m+interval/5m',
        '  2026-11-24|Z1:10%/Z2:90%|rest/2m',
        '  2026-11-23|Z1:50%/Z2:50%|step',
      ],
    );
  });
}
