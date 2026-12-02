import 'package:fjelia_core/services/strength/exercise_video.dart';
import 'package:test/test.dart';

void main() {
  test('the search sends the exercise\'s name and nothing else', () {
    final uri = youtubeSearchUri('Bench press');
    expect(uri.host, 'www.youtube.com');
    expect(uri.queryParameters, {
      'search_query': 'Bench press exercise technique',
    });
  });
}
