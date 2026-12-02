/// The YouTube search for an exercise: only its name is sent, and only when
/// the athlete asks. Nothing is embedded or fetched by the apps.
Uri youtubeSearchUri(String exerciseName) => Uri.https(
  'www.youtube.com',
  '/results',
  {'search_query': '$exerciseName exercise technique'},
);
