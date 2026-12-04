/// The language the coach answers in, named for the model, for the app
/// language [code].
String coachLanguageNameFor(String code) => switch (code) {
  'de' => 'German',
  'fr' => 'French',
  'it' => 'Italian',
  'es' => 'Spanish',
  'ca' => 'Catalan',
  'nb' => 'Norwegian Bokmål',
  'sk' => 'Slovak',
  'fi' => 'Finnish',
  'da' => 'Danish',
  _ => 'British English',
};

/// The locale tag handed to Apple Intelligence, e.g. `de_DE`.
String coachLocaleTagFor(String code) => switch (code) {
  'en' => 'en_GB',
  'de' => 'de_DE',
  'fr' => 'fr_FR',
  'it' => 'it_IT',
  'es' => 'es_ES',
  'ca' => 'ca_ES',
  'nb' => 'nb_NO',
  'sk' => 'sk_SK',
  'fi' => 'fi_FI',
  'da' => 'da_DK',
  final other => other,
};

/// How the coach addresses the person in the app language [code]: only that
/// language's informal form. A list of every language's form made the small
/// on-device model write "Du" into English briefings.
String coachAddressRuleFor(String code) {
  final form = switch (code) {
    'de' => 'du, never Sie',
    'fr' => 'tu, never vous',
    'es' => 'tú, never usted',
    'it' => 'tu, never Lei',
    'ca' => 'tu, never vostè',
    'nb' || 'da' => 'du',
    'fi' => 'sinä',
    'sk' || 'pl' => 'ty',
    'nl' => 'jij',
    'pt' => 'tu',
    _ => null,
  };
  return form == null
      ? 'Address the person directly as "you". '
      : 'Address the person informally in ${coachLanguageNameFor(code)}: $form. ';
}

/// Added to every coach prompt. The app language is the person's choice, so
/// it wins over the language of the data and of these instructions.
String coachLanguageDirectiveFor(String code, {bool chat = false}) {
  final language = coachLanguageNameFor(code);
  return '\n\nLANGUAGE: Write your whole reply in $language, the language '
      'the person chose in the app, even though the data and these '
      'instructions are in English. '
      '${coachAddressRuleFor(code)}'
      '${chat ? 'Only if the person writes in another language, answer in that language. ' : ''}'
      'Keep numbers, units and metric abbreviations (HRV, TRIMP, CTL, ATL, TSB) as they are.';
}

/// Today, from the phone clock. A record dated earlier is never "today".
String coachTodayLine([DateTime? now]) {
  final t = now ?? DateTime.now();
  const days = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];
  final date =
      '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
  return 'Today is ${days[t.weekday - 1]} $date. ';
}
