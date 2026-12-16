import 'dart:convert';

import 'package:fjelia_core/services/course/course.dart';
import 'package:fjelia_core/services/race_library.dart';
import 'package:test/test.dart';

/// Sharing a course with races.fjelia.com: only the file and checkpoints go
/// out, cut-offs as time after the start, the answer read as an outcome.
void main() {
  final start = DateTime(2027, 3, 16, 7);
  const gpx = '<gpx><trk><trkseg><trkpt lat="1" lon="2"/></trkseg></trk></gpx>';

  test('the request: the file, checkpoints, nothing about the user', () async {
    late Uri sentTo;
    late Map<String, dynamic> sent;
    final library = RaceLibrary(
      (_) async => (status: 404, body: <int>[]),
      post: (url, body) async {
        sentTo = url;
        sent = jsonDecode(body) as Map<String, dynamic>;
        return (status: 202, body: utf8.encode('{"status":"published"}'));
      },
    );
    final outcome = await library.shareCourse(
      'race/42',
      gpx,
      checkpoints: [
        CourseCheckpoint(
          name: 'Hütte',
          km: 21.5,
          cutoff: start.add(const Duration(hours: 4, minutes: 5)),
        ),
        const CourseCheckpoint(name: 'Bridge', km: 30, aid: false),
      ],
      startAt: start,
    );
    expect(outcome, CourseShare.published);
    expect(sentTo.toString(),
        'https://races.fjelia.com/v1/races/race%2F42/course');
    expect(sent.keys.toSet(),
        {'gpx', 'checkpoints', 'submitter_role', 'licence_accepted'});
    expect(sent['licence_accepted'], isTrue);
    expect(sent['checkpoints'], [
      {'name': 'Hütte', 'km': 21.5, 'cutoff_after': '4:05', 'aid': true},
      {'name': 'Bridge', 'km': 30.0, 'aid': false},
    ]);
  });

  test('without the start no cut-offs go out', () async {
    late Map<String, dynamic> sent;
    final library = RaceLibrary(
      (_) async => (status: 404, body: <int>[]),
      post: (url, body) async {
        sent = jsonDecode(body) as Map<String, dynamic>;
        return (status: 202, body: utf8.encode('{"status":"queued"}'));
      },
    );
    final outcome = await library.shareCourse('r', gpx, checkpoints: [
      CourseCheckpoint(name: 'A', km: 5, cutoff: start),
    ]);
    expect(outcome, CourseShare.queued);
    expect((sent['checkpoints'] as List).single, isNot(contains('cutoff_after')));
  });

  test('answers read as outcomes; no way to post is a failure', () async {
    Future<CourseShare> answer(int status) => RaceLibrary(
          (_) async => (status: 404, body: <int>[]),
          post: (url, body) async => (status: status, body: <int>[]),
        ).shareCourse('r', gpx);
    expect(await answer(404), CourseShare.unknownRace);
    expect(await answer(422), CourseShare.refused);
    expect(await answer(429), CourseShare.tooMany);
    expect(await answer(500), CourseShare.failed);
    expect(
      await RaceLibrary((_) async => (status: 404, body: <int>[]))
          .shareCourse('r', gpx),
      CourseShare.failed,
    );
  });
}
