import 'package:fjelia_core/services/briefing_brief.dart';
import 'package:test/test.dart';

void main() {
  test('a briefing written in lower case is not usable', () {
    // As Apple Intelligence wrote it on 13 Dec 2026.
    const lower =
        'heute war das training beendet und die belastung war hoch trotz '
        'ausreichender ruhe. die energie war deutlich unter dem üblichen '
        'niveau. morgen ist eine ausdauerbelastung geplant.';
    expect(briefingLacksCapitals(lower, languageCode: 'de'), isTrue);
    expect(briefingIsUsable(lower, languageCode: 'de'), isFalse);
  });

  test('properly written briefings pass, German and English', () {
    const de =
        'Heute war das Training hart und die Belastung hoch. Die Energie '
        'lag unter dem üblichen Niveau. Morgen ist ein lockerer Lauf geplant.';
    const en =
        'Today was a hard session and the load was high. Tomorrow an easy '
        'run is planned; keep it relaxed and sleep eight hours tonight.';
    expect(briefingLacksCapitals(de, languageCode: 'de'), isFalse);
    expect(briefingLacksCapitals(en, languageCode: 'en'), isFalse);
    expect(briefingIsUsable(de, languageCode: 'de'), isTrue);
  });

  test('German sentences starting right but nouns in lower case fail', () {
    const nouns =
        'Heute war das training hart und die belastung hoch trotz guter '
        'ruhe in der nacht. Morgen ist ein lockerer lauf über eine stunde '
        'geplant und danach etwas dehnen.';
    expect(briefingLacksCapitals(nouns, languageCode: 'de'), isTrue);
  });
}
