import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:fjelia_views/fjelia_views.dart';
import 'package:test/test.dart';

class _Texts implements AthleteReportTexts {
  @override
  String title(String athlete) => 'Report: $athlete';
  @override
  String made(String day, String coach) => '$day, $coach';
  @override
  String get today => 'Today';
  @override
  String form(int value, AthleteSummary summary) => 'Form $value';
  @override
  String? readiness(AthleteSummary summary) => null;
  @override
  List<String> alerts(AthleteSummary summary) => [
    for (final a in summary.alerts) a.name,
  ];
  @override
  String? nextGoal(AthleteSummary summary) => summary.nextGoal?.name;
  @override
  String get weeks => 'Weeks';
  @override
  String get week => 'Week';
  @override
  String get load => 'Load';
  @override
  String get minutes => 'Minutes';
  @override
  String get sessions => 'Sessions';
  @override
  String get compliance => 'Done';
  @override
  String plannedDone(String planned, String done) => '$done / $planned';
}

void main() {
  test('a report of one athlete is a PDF', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final now = DateTime(2026, 11, 28, 9);
    ByteData font(String name) => ByteData.sublistView(
      File('fonts/NotoSans-$name.ttf').readAsBytesSync(),
    );
    final pdf = await athleteReportPdf(
      summary: await loadAthleteSummary(db, 'Ana', now: now),
      weeks: await loadPlannedVsDone(db, now: now),
      coach: 'Kim',
      texts: _Texts(),
      regular: font('Regular'),
      bold: font('Bold'),
      now: now,
    );
    expect(String.fromCharCodes(pdf.take(5)), '%PDF-');
    expect(pdf.length, greaterThan(1000));
  });
}
