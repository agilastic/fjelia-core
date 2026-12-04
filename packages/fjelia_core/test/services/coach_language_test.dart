import 'package:fjelia_core/services/ai_coach_rules.dart';
import 'package:fjelia_core/services/coach_language.dart';
import 'package:test/test.dart';

void main() {
  test('the coach is told only the form of address of the app language', () {
    final english = coachAddressRuleFor('en');
    expect(english, contains('"you"'));
    expect(english, isNot(contains('du')));
    expect(coachAddressRuleFor('de'), contains('du, never Sie'));
    expect(coachAddressRuleFor('fr'), contains('tu, never vous'));
    expect(coachAddressRuleFor('de'), isNot(contains('tu,')));
    // Every coach prompt carries it with the language.
    expect(coachLanguageDirectiveFor('en'), contains('"you"'));
    expect(coachLanguageDirectiveFor('de'), contains('du, never Sie'));
  });

  test('the rules name no other language\'s form of address', () {
    for (final rules in [coachBriefingRules, coachBriefingRulesShort]) {
      expect(rules, isNot(contains('German du')));
      expect(rules, isNot(contains('never Sie')));
    }
    expect(coachBriefingRules, contains('second person singular'));
  });
}
