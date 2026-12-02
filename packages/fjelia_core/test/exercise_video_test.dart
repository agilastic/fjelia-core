import 'dart:convert';

import 'package:fjelia_core/services/strength/exercise_video.dart';
import 'package:test/test.dart';

/// A search page as YouTube serves it, cut down to what is read.
String _page(List<Object> items) =>
    '<html><script>var ytInitialData = ${jsonEncode({
      'contents': {
        'twoColumnSearchResultsRenderer': {
          'primaryContents': {
            'sectionListRenderer': {
              'contents': [
                {
                  'itemSectionRenderer': {'contents': items},
                },
              ],
            },
          },
        },
      },
    })};</script></html>';

Map<String, Object> _lockup(String id, String title, {String? type}) => {
  'lockupViewModel': {
    'contentId': id,
    'contentType': type ?? 'LOCKUP_CONTENT_TYPE_VIDEO',
    'metadata': {
      'lockupMetadataViewModel': {
        'title': {'content': title},
      },
    },
  },
};

void main() {
  test('the search sends the exercise\'s name and nothing else', () {
    final uri = youtubeSearchUri('Bench press');
    expect(uri.host, 'www.youtube.com');
    expect(uri.queryParameters, {
      'search_query': 'Bench press exercise technique',
    });
  });

  test('the first three videos, in order, shorts and playlists passed '
      'over', () {
    final videos = exerciseVideosIn(
      _page([
        {
          'gridShelfViewModel': {'contents': []},
        },
        _lockup('a1', 'How to goblet squat'),
        _lockup('pl', 'A playlist', type: 'LOCKUP_CONTENT_TYPE_PLAYLIST'),
        {
          'videoRenderer': {
            'videoId': 'b2',
            'title': {
              'runs': [
                {'text': 'Goblet squat form'},
              ],
            },
          },
        },
        _lockup('a1', 'How to goblet squat'),
        _lockup('c3', 'Goblet squat mistakes'),
        _lockup('d4', 'One too many'),
      ]),
    );
    expect(
      [for (final v in videos) (v.id, v.title)],
      [
        ('a1', 'How to goblet squat'),
        ('b2', 'Goblet squat form'),
        ('c3', 'Goblet squat mistakes'),
      ],
    );
    expect(
      videos.first.watchUri.toString(),
      'https://www.youtube.com/watch?v=a1',
    );
    expect(
      videos.first.thumbnailUri.toString(),
      'https://i.ytimg.com/vi/a1/mqdefault.jpg',
    );
  });

  test('a page that cannot be read gives none', () {
    expect(exerciseVideosIn('<html>consent</html>'), isEmpty);
    expect(exerciseVideosIn('var ytInitialData = {broken;</script>'), isEmpty);
    expect(exerciseVideosIn(_page([])), isEmpty);
  });

  test('each exercise is looked up once; a failed look again', () async {
    final asked = <String>[];
    var fail = true;
    final finder = ExerciseVideoFinder((uri) async {
      asked.add(uri.queryParameters['search_query']!);
      if (fail) throw Exception('offline');
      return _page([_lockup('a1', 'Squat')]);
    });
    expect(await finder.find('Squat'), isEmpty);
    fail = false;
    expect((await finder.find('Squat')).single.id, 'a1');
    expect((await finder.find('Squat')).single.id, 'a1');
    expect(asked, hasLength(2));
  });
}
