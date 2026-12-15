import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fjelia_core/models/garmin_data.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

void main() {
  final start = DateTime.utc(2026, 12, 1, 8);
  // 1 km north in 11 points; a sample every 100 m.
  final route = [for (var i = 0; i <= 10; i++) LatLng(52.3 + i * .0009, 9.8)];
  final ride = GarminActivity(
    id: 'r',
    name: 'Ride <Deister> & back',
    type: 'cycling',
    startTime: start,
    duration: const Duration(minutes: 2),
    route: route,
    samples: [
      for (var i = 0; i <= 10; i++)
        ActivitySample(
          distanceMeters: i * 100.0,
          heartRate: 130.0 + i,
          speed: 8,
          elevation: 100.0 + i,
          power: 200.0 + i,
          cadence: 90,
          timestamp: start.add(Duration(seconds: 12 * i)),
        ),
    ],
  );

  test('GPX: the route with time, elevation, heart rate, cadence, power', () {
    final gpx = activityGpx(ride);
    expect(gpx, startsWith('<?xml'));
    expect('<trkpt'.allMatches(gpx), hasLength(11));
    expect(gpx, contains('<name>Ride &lt;Deister&gt; &amp; back</name>'));
    expect(gpx, contains('<trkpt lat="52.3" lon="9.8"><ele>100</ele>'));
    expect(gpx, contains('<time>2026-12-01T08:00:00.000Z</time>'));
    expect(gpx, contains('<power>200</power>'));
    expect(
      gpx,
      contains('<gpxtpx:hr>130</gpxtpx:hr><gpxtpx:cad>90</gpxtpx:cad>'),
    );
    expect(gpx, contains('<time>2026-12-01T08:02:00.000Z</time>'));
  });

  test('GPX of a route without samples: the places alone', () {
    final bare = GarminActivity(
      id: 'w',
      name: 'Walk',
      type: 'walking',
      startTime: start,
      duration: const Duration(minutes: 10),
      route: route,
    );
    final gpx = activityGpx(bare);
    expect('<trkpt'.allMatches(gpx), hasLength(11));
    expect(gpx, isNot(contains('<extensions>')));
  });

  test('KML: the line in 3D; CSV: a row a sample', () {
    final kml = activityKml(ride);
    expect(kml, contains('<altitudeMode>absolute</altitudeMode>'));
    expect(kml, contains('9.8,52.3,100 '));
    final csv = activityCsv(ride).trim().split('\n');
    expect(csv, hasLength(12));
    expect(csv.first, startsWith('time,seconds,distance_m,heart_rate'));
    expect(csv[1], '2026-12-01T08:00:00.000Z,0,0,130,8,28.8,100,200,90,');
  });

  test('a file name of the day and the name, safe on every disk', () {
    expect(
      exportFileName(ride, ActivityExportFormat.gpx),
      '2026-12-01 Ride-Deister-back.gpx',
    );
  });

  test(
    'many activities as files: those with a route, each its own name',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      Future<void> act(String id, {bool withRoute = true}) => db
          .into(db.activityRecords)
          .insert(
            ActivityRecordsCompanion.insert(
              activityId: id,
              name: 'Morning Run',
              type: 'running',
              startDate: start,
              durationSeconds: 600,
              gpxJson: Value(
                withRoute
                    ? jsonEncode([
                        {'lat': 52.3, 'lng': 9.8},
                        {'lat': 52.31, 'lng': 9.8},
                      ])
                    : null,
              ),
            ),
          );
      await act('a');
      await act('b');
      await act('gym', withRoute: false);
      final files = await exportActivities(db, [
        'a',
        'gym',
        'b',
        'gone',
      ], ActivityExportFormat.gpx);
      expect(
        [for (final f in files) f.name],
        ['2026-12-01 Morning-Run.gpx', '2026-12-01 Morning-Run (2).gpx'],
      );
      expect(files.first.content, contains('<trkpt'));
    },
  );
}
