/// Whether a model's four-line briefing can be shown: it says what the
/// [BriefingFacts] say and nothing else. The facts are decided by
/// [BriefingCheck]; the model only phrases them, so anything beyond them is
/// a reason to write the lines without it. Pure computation.
library;

import 'briefing_brief.dart';
import 'briefing_check.dart';
import 'briefing_figures.dart';

/// The most words four short lines take.
const briefingLinesMaxWords = 90;

/// [text] as four lines: list markers, numbering, "Line 1:" labels,
/// markdown and blank lines taken out.
List<String> briefingLinesOf(String text) => [
  for (final raw
      in text
          .replaceAll(RegExp(r'```[\s\S]*?```'), ' ')
          .split(RegExp(r'[\r\n  ]+')))
    if (raw
            .replaceAll(RegExp(r'[*`#>_]+'), '')
            .replaceFirst(
              RegExp(
                r'^\s*(?:[-•·–]|\d+[.):]|(?:line|zeile)\s*\d+\s*[:.)-]?)\s*',
                caseSensitive: false,
              ),
              '',
            )
            .trim()
        case final line when line.isNotEmpty)
      line,
];

/// Words a briefing must not use: diagnoses it cannot make, the screen's
/// colours, load jargon, and advice to change the plan (a separate function
/// does that). Matched at word starts, in the app languages that write them.
const _banned = [
  // Diagnoses (23 Dec 2026: "funktionelle Überlastung" from one night).
  'überlast', 'übertrain', 'overreach', 'overtrain', 'overload',
  'surentraîn', 'surmenage', 'sovrallen', 'sobreentren', 'sobrecarga',
  'overbelast', 'ylikuorm', 'przetren', 'pretrénov',
  // The screen's colours.
  'gelb', 'yellow', 'jaune', 'giall', 'amarill', 'amarel', 'groc', 'geel',
  'keltai', 'żółt', 'žlt', 'gul',
  // Load jargon, as whole words ("atlet" is Danish for athlete).
  'tsb\$', 'atl\$', 'ctl\$',
  // Changing the plan.
  'reduzier', 'auslass', 'streich', 'verschieb', 'verkürz', 'skip',
  'reduce', 'cut back', 'shorten', 'postpone',
];

/// Why [text] cannot be shown for [facts], or null when it can: `lines:<n>`,
/// `too_long:<words>`, `banned:<word>`, `unknown_figure:<figure>`,
/// `denies_training:<phrase>`, `wrong_language`, `no_capitals` or
/// `echo:<word>`. For the log: it names the rule, never the text.
String? briefingLinesRejection(
  String text,
  BriefingFacts facts, {
  required String languageCode,
}) {
  final lines = briefingLinesOf(text);
  if (lines.length != 4) return 'lines:${lines.length}';
  final joined = lines.join('\n');
  final words = joined.split(RegExp(r'\s+')).length;
  if (words > briefingLinesMaxWords) return 'too_long:$words';
  final lower = joined.toLowerCase();
  for (final entry in _banned) {
    final whole = entry.endsWith(r'$');
    final w = whole ? entry.substring(0, entry.length - 1) : entry;
    if (RegExp(
      '(?<![\\p{L}])${RegExp.escape(w)}${whole ? '(?![\\p{L}])' : ''}',
      unicode: true,
    ).hasMatch(lower)) {
      return 'banned:$w';
    }
  }
  for (final e in const ['line 1', 'verdict', 'facts', 'brieffacts']) {
    if (lower.contains(e)) return 'echo:$e';
  }
  final unknown = briefingUnknownFigures(joined, facts.toModelText());
  if (unknown.isNotEmpty) return 'unknown_figure:${unknown.first}';
  if (!facts.evening && facts.today.isNotEmpty && facts.away == null) {
    final denial = briefingDenialOf(joined);
    if (denial != null) return 'denies_training:$denial';
  }
  if (looksWrongLanguage(joined, languageCode)) return 'wrong_language';
  if (briefingLacksCapitals(joined, languageCode: languageCode)) {
    return 'no_capitals';
  }
  return null;
}
