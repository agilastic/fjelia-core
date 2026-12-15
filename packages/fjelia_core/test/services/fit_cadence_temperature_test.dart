import 'dart:typed_data';

import 'package:fit_sdk/fit_sdk.dart' as fit;
import 'package:fjelia_core/services/activity_decoder.dart';
import 'package:fjelia_core/models/plan_views.dart';
import 'package:fjelia_core/services/fit_activity_data.dart';
import 'package:fjelia_core/services/gpx_parser.dart';
import 'package:test/test.dart';

/// A one-minute FIT activity of [sport] with a record a second: cadence
/// 85.5 and 21 °C.
Uint8List _fit(int sport, {int? temperature = 21}) {
  final encoder = fit.Encode()..open();
  String? last;
  void write(fit.Mesg m) {
    m.localNum = 0;
    final def = fit.MesgDefinition.fromMesg(m);
    final sig = '${m.num}:${m.fields.map((f) => '${f.num}:${f.getSize()}')}';
    if (sig != last) {
      encoder.writeMesgDefinition(def);
      last = sig;
    }
    encoder.writeMesg(m, def);
  }

  const start = 1100000000;
  write(
    fit.FileIdMesg()
      ..setFieldValue(fit.FileIdMesg.fieldType, fit.File.activity)
      ..setFieldValue(
        fit.FileIdMesg.fieldManufacturer,
        fit.Manufacturer.development,
      )
      ..setFieldValue(fit.FileIdMesg.fieldTimeCreated, start),
  );
  for (var i = 0; i <= 60; i++) {
    final r = fit.RecordMesg()
      ..setFieldValue(fit.RecordMesg.fieldTimestamp, start + i)
      ..setFieldValue(fit.RecordMesg.fieldHeartRate, 140)
      ..setFieldValue(fit.RecordMesg.fieldDistance, i * 3.0)
      ..setFieldValue(fit.RecordMesg.fieldCadence, 85)
      ..setFieldValue(fit.RecordMesg.fieldFractionalCadence, .5);
    if (temperature != null) {
      r.setFieldValue(fit.RecordMesg.fieldTemperature, temperature);
    }
    write(r);
  }
  write(
    fit.SessionMesg()
      ..setFieldValue(fit.SessionMesg.fieldTimestamp, start + 60)
      ..setFieldValue(fit.SessionMesg.fieldStartTime, start)
      ..setFieldValue(fit.SessionMesg.fieldSport, sport)
      ..setFieldValue(fit.SessionMesg.fieldTotalTimerTime, 60.0)
      ..setFieldValue(fit.SessionMesg.fieldTotalDistance, 180.0),
  );
  return encoder.close();
}

void main() {
  test('a run keeps its cadence in steps a minute and its temperature', () {
    final data = parseFitActivity(_fit(fit.Sport.running))!;
    expect(data.samples, hasLength(61));
    expect(data.samples.first['cad'], 171);
    expect(data.samples.first['tmp'], 21);
  });

  test('a ride keeps its cadence as the crank turns', () {
    final data = parseFitActivity(_fit(fit.Sport.cycling))!;
    expect(data.samples.first['cad'], 85.5);
  });

  test('a record without temperature has none', () {
    final data = parseFitActivity(_fit(fit.Sport.cycling, temperature: null))!;
    expect(data.samples.first.containsKey('tmp'), isFalse);
  });

  test('a GPX track point keeps its air temperature, below zero too', () {
    String point(int s, String t) =>
        '<trkpt lat="47.0" lon="${8 + s / 10000}"><time>2026-12-01T10:00:'
        '${s.toString().padLeft(2, '0')}Z</time><extensions>'
        '<gpxtpx:TrackPointExtension><gpxtpx:atemp>$t</gpxtpx:atemp>'
        '<gpxtpx:hr>130</gpxtpx:hr></gpxtpx:TrackPointExtension>'
        '</extensions></trkpt>';
    final track = parseGpx(
      '<gpx><trk><trkseg>${point(0, '-3.5')}${point(10, '2')}</trkseg></trk></gpx>',
    )!;
    expect([for (final s in track.samples) s['tmp']], [-3.5, 2]);
  });

  test('the stored temperature reads back as the sample temperature', () {
    final s = decodeActivityRecord(
      _Row('[{"t":1700000000000,"d":0,"tmp":18.5,"cad":170}]'),
    ).samples;
    expect(s.single.temperature, 18.5);
    expect(s.single.cadence, 170);
  });
}

class _Row implements ActivityView {
  _Row(this.metricsJson);
  @override
  final String metricsJson;
  @override
  String get activityId => 'a';
  @override
  String get name => 'Run';
  @override
  String get type => 'running';
  @override
  DateTime get startDate => DateTime.utc(2026, 12, 1);
  @override
  int get durationSeconds => 60;
  @override
  dynamic noSuchMethod(Invocation i) => null;
}
