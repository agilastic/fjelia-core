import 'package:fjelia_core/services/briefing_check.dart';
import 'package:fjelia_core/services/briefing_lines.dart';
import 'package:test/test.dart';

const _facts = BriefingFacts(
  period: 'morning',
  verdict: 'off',
  markers: [
    BriefingFactMarker(
      id: 'hrv',
      value: 26,
      low: 33,
      high: 46,
      usual: 39,
      unit: 'ms',
      digits: 0,
    ),
  ],
  today: [BriefingSession('strength', 45)],
  tip: 'calmDay',
);

void main() {
  const good =
      'Deine HRV liegt heute unter deinem Normalbereich.\n'
      'HRV 26 ms, normal sind für dich 33–46 ms.\n'
      'Heute steht Kraft 45 min im Plan.\n'
      'Plane heute Pausen ein und iss und trink ausreichend.';

  test('four lines from the facts are shown', () {
    expect(briefingLinesRejection(good, _facts, languageCode: 'de'), isNull);
  });

  test('numbering and labels are no lines of their own', () {
    expect(briefingLinesOf('1. Eins\n\n2) Zwei\n- Drei\nZeile 4: Vier'), [
      'Eins',
      'Zwei',
      'Drei',
      'Vier',
    ]);
  });

  test('a paragraph is not four lines', () {
    expect(
      briefingLinesRejection(
        good.replaceAll('\n', ' '),
        _facts,
        languageCode: 'de',
      ),
      'lines:1',
    );
  });

  test('a diagnosis, a colour or a plan change is turned down', () {
    String? reject(String line) => briefingLinesRejection(
      good.replaceFirst(
        'Plane heute Pausen ein und iss und trink ausreichend.',
        line,
      ),
      _facts,
      languageCode: 'de',
    );
    expect(reject('Das zeigt funktionelle Überlastung an.'), 'banned:überlast');
    expect(reject('Die Werte sind heute gelb.'), 'banned:gelb');
    expect(
      reject('Reduziere das Volumen im Krafttraining.'),
      'banned:reduzier',
    );
    expect(reject('Dein TSB liegt im grünen Bereich.'), 'banned:tsb');
  });

  test('a figure that is not in the facts is turned down', () {
    expect(
      briefingLinesRejection(
        good.replaceFirst('26 ms', '52 ms'),
        _facts,
        languageCode: 'de',
      ),
      'unknown_figure:52',
    );
  });
}
