// An activity as a file for other apps: GPX (route with time, elevation,
// heart rate, cadence and power), KML (the route in 3D) and CSV (every
// sample). The same on the phone and the computer. Pure computation.
import 'package:fjelia_core/models/garmin_data.dart';
import 'package:fjelia_core/services/activity_decoder.dart'
    show decodeActivityRecord;
import 'package:fjelia_data/database.dart';
import 'package:fjelia_core/services/activity_kind.dart';

import 'activities.dart' show ActivitySeries;
import 'activity_route.dart';

/// The formats an activity can be saved as.
enum ActivityExportFormat { gpx, kml, csv }

/// The file ending of [f].
String exportExtension(ActivityExportFormat f) => f.name;

String _xml(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

String _num(double v, [int digits = 1]) => v
    .toStringAsFixed(digits)
    .replaceFirst(RegExp(r'\.0+$'), '')
    .replaceFirst(RegExp(r'(\.\d*?)0+$'), r'$1');

/// When the route's points were passed: the samples' times, which start
/// with the first sample.
DateTime _origin(GarminActivity a) =>
    a.samples.map((s) => s.timestamp).whereType<DateTime>().firstOrNull ??
    a.startTime;

/// [a] as GPX 1.1: its route with each point's time, elevation, and heart
/// rate and cadence (Garmin's TrackPointExtension) and power, where the
/// samples have them ([activityRouteTrace]).
String activityGpx(GarminActivity a) {
  final trace = activityRouteTrace(a, activityKind(a.type));
  final origin = _origin(a);
  final points = trace.isNotEmpty
      ? trace
      : [for (final p in a.route) RouteTracePoint(lat: p.lat, lng: p.lng)];
  final b = StringBuffer()
    ..write('<?xml version="1.0" encoding="UTF-8"?>\n')
    ..write(
      '<gpx version="1.1" creator="Fjelia" '
      'xmlns="http://www.topografix.com/GPX/1/1" '
      'xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1">\n',
    )
    ..write('<metadata><name>${_xml(a.name)}</name>')
    ..write(
      '<time>${a.startTime.toUtc().toIso8601String()}</time></metadata>\n',
    )
    ..write(
      '<trk><name>${_xml(a.name)}</name><type>${_xml(a.type)}</type><trkseg>\n',
    );
  for (final p in points) {
    b.write('<trkpt lat="${p.lat}" lon="${p.lng}">');
    if (p.values[ActivitySeries.elevation] case final e?) {
      b.write('<ele>${_num(e)}</ele>');
    }
    if (p.seconds case final s?) {
      final t = origin.add(Duration(milliseconds: (s * 1000).round()));
      b.write('<time>${t.toUtc().toIso8601String()}</time>');
    }
    final hr = p.values[ActivitySeries.heartRate];
    final cad = p.values[ActivitySeries.cadence];
    final power = p.values[ActivitySeries.power];
    final temp = p.values[ActivitySeries.temperature];
    if (hr != null || cad != null || power != null || temp != null) {
      b.write('<extensions>');
      if (power != null) b.write('<power>${power.round()}</power>');
      if (hr != null || cad != null || temp != null) {
        b.write('<gpxtpx:TrackPointExtension>');
        if (temp != null) {
          b.write('<gpxtpx:atemp>${_num(temp)}</gpxtpx:atemp>');
        }
        if (hr != null) b.write('<gpxtpx:hr>${hr.round()}</gpxtpx:hr>');
        if (cad != null) b.write('<gpxtpx:cad>${cad.round()}</gpxtpx:cad>');
        b.write('</gpxtpx:TrackPointExtension>');
      }
      b.write('</extensions>');
    }
    b.write('</trkpt>\n');
  }
  b.write('</trkseg></trk>\n</gpx>\n');
  return b.toString();
}

/// [a]'s route as KML: a line in 3D (absolute altitude) where the samples
/// have elevation, else on the ground.
String activityKml(GarminActivity a) {
  final trace = activityRouteTrace(a, activityKind(a.type));
  final points = trace.isNotEmpty
      ? trace
      : [for (final p in a.route) RouteTracePoint(lat: p.lat, lng: p.lng)];
  final has3d = points.any(
    (p) => p.values.containsKey(ActivitySeries.elevation),
  );
  final coords = [
    for (final p in points)
      [
        p.lng,
        p.lat,
        if (has3d) _num(p.values[ActivitySeries.elevation] ?? 0),
      ].join(','),
  ].join(' ');
  return '<?xml version="1.0" encoding="UTF-8"?>\n'
      '<kml xmlns="http://www.opengis.net/kml/2.2"><Document>'
      '<name>${_xml(a.name)}</name><Placemark><name>${_xml(a.name)}</name>'
      '<LineString><tessellate>1</tessellate>'
      '<altitudeMode>${has3d ? 'absolute' : 'clampToGround'}</altitudeMode>'
      '<coordinates>$coords</coordinates></LineString></Placemark>'
      '</Document></kml>\n';
}

/// [a]'s samples as CSV, one a row: time, seconds since the start,
/// distance (m), heart rate, speed (m/s and km/h), elevation (m), power
/// (W), cadence, temperature (°C); empty where a sample has none.
String activityCsv(GarminActivity a) {
  final origin = _origin(a);
  String cell(double? v, [int digits = 1]) => v == null ? '' : _num(v, digits);
  final rows = [
    'time,seconds,distance_m,heart_rate,speed_ms,speed_kmh,elevation_m,'
        'power_w,cadence,temperature_c',
    for (final s in a.samples)
      [
        s.timestamp?.toUtc().toIso8601String() ?? '',
        s.timestamp == null
            ? ''
            : _num(s.timestamp!.difference(origin).inMilliseconds / 1000),
        cell(s.distanceMeters),
        cell(s.heartRate, 0),
        cell(s.speed, 2),
        cell(s.speed == null ? null : s.speed! * 3.6, 1),
        cell(s.elevation),
        cell(s.power, 0),
        cell(s.cadence, 0),
        cell(s.temperature),
      ].join(','),
  ];
  return '${rows.join('\n')}\n';
}

/// [a] in [format].
String activityExport(GarminActivity a, ActivityExportFormat format) =>
    switch (format) {
      ActivityExportFormat.gpx => activityGpx(a),
      ActivityExportFormat.kml => activityKml(a),
      ActivityExportFormat.csv => activityCsv(a),
    };

/// A file name for [a] in [format]: its day and name, safe on every disk.
String exportFileName(GarminActivity a, ActivityExportFormat format) {
  final d = a.startTime;
  String two(int v) => v.toString().padLeft(2, '0');
  final name = a.name
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  return '${d.year}-${two(d.month)}-${two(d.day)}'
      '${name.isEmpty ? '' : ' $name'}.${exportExtension(format)}';
}

/// The activities [ids] as files in [format], in that order: a name and
/// the content each. Activities without what the format needs (a route for
/// GPX and KML, samples for CSV) are left out.
Future<List<({String name, String content})>> exportActivities(
  AppDatabase db,
  List<String> ids,
  ActivityExportFormat format,
) async {
  final out = <({String name, String content})>[];
  final names = <String>{};
  for (var i = 0; i < ids.length; i += 20) {
    final part = ids.sublist(i, i + 20 > ids.length ? ids.length : i + 20);
    final rows = {
      for (final r in await (db.select(
        db.activityRecords,
      )..where((t) => t.activityId.isIn(part))).get())
        r.activityId: r,
    };
    for (final id in part) {
      final row = rows[id];
      if (row == null) continue;
      final a = decodeActivityRecord(row);
      final usable = format == ActivityExportFormat.csv
          ? a.samples.isNotEmpty
          : a.route.length >= 2;
      if (!usable) continue;
      // Two of one day and name: the second gets its number.
      var name = exportFileName(a, format);
      final ext = '.${exportExtension(format)}';
      final stem = name.substring(0, name.length - ext.length);
      for (var n = 2; !names.add(name); n++) {
        name = '$stem ($n)$ext';
      }
      out.add((name: name, content: activityExport(a, format)));
    }
  }
  return out;
}
