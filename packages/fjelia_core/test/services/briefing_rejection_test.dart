import 'package:fjelia_core/services/briefing_brief.dart';
import 'package:test/test.dart';

/// 22 Dec 2026: every cloud briefing fell back to Fjelia's own text and the
/// log said only "unusable_reply". The rule that turned a reply down is now
/// named, and "zur Erholung" no longer reads as "no training today".
void main() {
  test('an easy session "zur Erholung" is training, not a day off', () {
    const text =
        'Heute steht eine lockere Ausfahrt von 33 Minuten zur Erholung an.';
    expect(briefingDenialOf(text), isNull);
    expect(briefingDeniesTraining(text), isFalse);
    expect(briefingDenialOf('Heute ist ein Ruhetag.'), 'ruhetag');
  });

  test('each rule says its name, never the text', () {
    expect(briefingRejection('  ', languageCode: 'de'), 'empty');
    expect(
      briefingRejection(List.filled(300, 'Wort').join(' '), languageCode: 'de'),
      'too_long:300',
    );
    expect(
      briefingRejection(
        'Deine Readiness ist heute gut, fahr locker.',
        languageCode: 'de',
      ),
      'echo:readiness',
    );
    expect(
      briefingRejection(
        'HRV 30, Puls 46, Schlaf 7,5 h, Last 43, Tiefschlaf 80, REM 100, '
        'Wach 7 Minuten.',
        languageCode: 'de',
      ),
      'numbers:7',
    );
    expect(
      briefingRejection(
        'Du hast gut geschlafen. Heute steht eine lockere Ausfahrt an. '
        'Trink genug und iss vorher etwas.',
        languageCode: 'de',
      ),
      isNull,
    );
  });

  test('a cloud briefing may weave in up to twelve figures (23 Dec 2026)', () {
    const text =
        'Dein Stress von gestern lag mit 44 über deinem Schnitt von 22. '
        'Du hast 7 Stunden geschlafen, 0,9 weniger als deine 7,8. Dein '
        'Ruhepuls lag bei 48, die HRV bei 31 und die Atmung bei 15 pro '
        'Minute.';
    expect(briefingRejection(text, languageCode: 'de'), 'numbers:8');
    expect(
      briefingRejection(
        text,
        languageCode: 'de',
        maxFigures: briefingCloudMaxFigures,
      ),
      isNull,
    );
  });
}
