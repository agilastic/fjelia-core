import 'package:fjelia_core/services/briefing_brief.dart';
import 'package:fjelia_core/services/briefing_figures.dart';
import 'package:test/test.dart';

/// A context in the shape Fjelia sends: sleep in hours, a stress trend, the
/// night's values.
const _context =
    '[Context:V4][Today:2026-12-23,Weekday:Wed,TimeNow:07:59]\n'
    '[Sleep:Latest:2026-12-23,Dur:6.93h,Deep:1.2h,REM:1.6h,Score:na,'
    'Need:7.8h]\n'
    '[Stress:7dTrend:[17,21,14,16,20,25,44]]\n'
    '[Night:RHR:48,HRV:30.8,SpO2:96.7,Resp:14.9,SkinDelta:0.3]\n'
    '[Activities:Yesterday:cycling_road,Dur:61min,AvgHR:118]';

/// 23 Dec 2026, 07:59: a cloud briefing with six figures, every one right.
const _good =
    'Dein gestriger Stresswert von 44 liegt deutlich über deinem '
    '7-Tage-Durchschnitt von 22, und dein Schlaf von nur 7 Stunden war 0,9 '
    'Stunden kürzer als dein Bedarf von 7,8 Stunden. Heute ist ein geplanter '
    'Ruhetag.';

void main() {
  test('every figure of a good briefing comes from the context', () {
    expect(briefingUnknownFigures(_good, _context), isEmpty);
    expect(
      briefingRejection(_good, languageCode: 'de', context: _context),
      isNull,
    );
  });

  test('rounded, converted and derived figures are known', () {
    // 30.8 → 31, 14.9, 96.7 → 97 %, 61 min → 1 hour, 7.8 h → 468 min,
    // 48 vs 44 → +9 %.
    expect(
      briefingUnknownFigures(
        'Deine HRV lag bei 31 ms, die Atmung bei 14,9, SpO2 bei 97 %. '
        'Dein Bedarf sind 468 Minuten. Der Ruhepuls liegt 9 % über 44.',
        _context,
      ),
      isEmpty,
    );
  });

  test('everyday wording is not data: counts, times, dates, days', () {
    expect(
      briefingUnknownFigures(
        'Am 23. Dezember: 2 Einheiten, um 18 Uhr oder ab 07:30, '
        'seit 14 Tagen, Ziel 2027.',
        _context,
      ),
      isEmpty,
    );
  });

  test('an invented value turns the briefing down and is named', () {
    const invented = 'Deine HRV lag bei 52 ms, dein Ruhepuls bei 48.';
    expect(briefingUnknownFigures(invented, _context), ['52']);
    expect(
      briefingRejection(invented, languageCode: 'de', context: _context),
      'unknown_figure:52',
    );
  });
}
