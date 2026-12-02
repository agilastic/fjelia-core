import 'dart:convert';

/// The YouTube search for an exercise: only its name is sent.
Uri youtubeSearchUri(String exerciseName) => Uri.https(
  'www.youtube.com',
  '/results',
  {'search_query': '$exerciseName exercise technique'},
);

/// A video found for an exercise.
class ExerciseVideo {
  const ExerciseVideo(this.id, this.title);
  final String id, title;

  Uri get watchUri => Uri.https('www.youtube.com', '/watch', {'v': id});

  /// YouTube's medium still, 320 × 180.
  Uri get thumbnailUri => Uri.https('i.ytimg.com', '/vi/$id/mqdefault.jpg');
}

/// The first [max] videos of a YouTube search page (the page
/// [youtubeSearchUri] opens), in its order; shorts, shelves and ads are
/// passed over. Empty when the page cannot be read.
List<ExerciseVideo> exerciseVideosIn(String page, {int max = 3}) {
  const start = 'var ytInitialData = ';
  final at = page.indexOf(start);
  if (at < 0) return const [];
  final end = page.indexOf(';</script>', at);
  if (end < 0) return const [];
  Object? data;
  try {
    data = jsonDecode(page.substring(at + start.length, end));
  } on FormatException {
    return const [];
  }
  final results = _at(data, [
    'contents',
    'twoColumnSearchResultsRenderer',
    'primaryContents',
    'sectionListRenderer',
    'contents',
  ]);
  final found = <ExerciseVideo>[];
  final seen = <String>{};
  for (final section in results is List ? results : const []) {
    final items = _at(section, ['itemSectionRenderer', 'contents']);
    for (final item in items is List ? items : const []) {
      if (item is! Map) continue;
      final video = _videoOf(item);
      if (video == null || !seen.add(video.id)) continue;
      found.add(video);
      if (found.length == max) return found;
    }
  }
  return found;
}

/// A result as YouTube writes it now (a lockup) or did before (a renderer).
ExerciseVideo? _videoOf(Map item) {
  if (item['lockupViewModel'] case final Map lockup
      when lockup['contentType'] == 'LOCKUP_CONTENT_TYPE_VIDEO') {
    final id = lockup['contentId'];
    final title = _at(lockup, [
      'metadata',
      'lockupMetadataViewModel',
      'title',
      'content',
    ]);
    if (id is String && title is String) return ExerciseVideo(id, title);
  }
  if (item['videoRenderer'] case final Map renderer) {
    final id = renderer['videoId'];
    final title = _at(renderer, ['title', 'runs', 0, 'text']);
    if (id is String && title is String) return ExerciseVideo(id, title);
  }
  return null;
}

Object? _at(Object? o, List<Object> path) {
  for (final p in path) {
    o = switch ((o, p)) {
      (final Map m, final String k) => m[k],
      (final List l, final int i) when i < l.length => l[i],
      _ => null,
    };
  }
  return o;
}
