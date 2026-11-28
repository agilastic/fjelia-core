/// A coach's report on one athlete as a PDF: where they stand today and the
/// last weeks planned against done. The app puts it into words
/// ([AthleteReportTexts]) and gives the fonts, as for the crew card.
library;

import 'dart:typed_data';

import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'insights.dart' show RosterWeek;
import 'roster.dart' show AthleteSummary;

abstract interface class AthleteReportTexts {
  String title(String athlete);
  String made(String day, String coach);
  String get today;
  String form(int value, AthleteSummary summary);
  String? readiness(AthleteSummary summary);
  List<String> alerts(AthleteSummary summary);
  String? nextGoal(AthleteSummary summary);
  String get weeks;
  String get week;
  String get load;
  String get minutes;
  String get sessions;
  String get compliance;
  String plannedDone(String planned, String done);
}

/// The report, one A4 page.
Future<Uint8List> athleteReportPdf({
  required AthleteSummary summary,
  required List<RosterWeek> weeks,
  required String coach,
  required AthleteReportTexts texts,
  required ByteData regular,
  required ByteData bold,
  DateTime? now,
  String? locale,
}) async {
  final font = pw.Font.ttf(regular), heavy = pw.Font.ttf(bold);
  final body = pw.TextStyle(font: font, fontSize: 10);
  final small = pw.TextStyle(font: font, fontSize: 9, color: PdfColors.grey700);
  final head = pw.TextStyle(font: heavy, fontSize: 9);
  final day = DateFormat.yMMMd(locale);
  final doc = pw.Document(title: texts.title(summary.name), creator: 'Fjelia');
  final notes = [
    texts.form(summary.form.round(), summary),
    ?texts.readiness(summary),
    ?texts.nextGoal(summary),
    ...texts.alerts(summary),
  ];
  doc.addPage(
    pw.Page(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(36),
      build: (_) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
            texts.title(summary.name),
            style: pw.TextStyle(font: heavy, fontSize: 20),
          ),
          pw.Text(
            texts.made(day.format(now ?? DateTime.now()), coach),
            style: small,
          ),
          pw.SizedBox(height: 18),
          pw.Text(texts.today, style: pw.TextStyle(font: heavy, fontSize: 12)),
          pw.SizedBox(height: 4),
          for (final n in notes) pw.Bullet(text: n, style: body),
          pw.SizedBox(height: 18),
          pw.Text(texts.weeks, style: pw.TextStyle(font: heavy, fontSize: 12)),
          pw.SizedBox(height: 6),
          pw.TableHelper.fromTextArray(
            headerStyle: head,
            cellStyle: body,
            headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
            cellAlignments: {
              for (var i = 1; i < 5; i++) i: pw.Alignment.centerRight,
            },
            headers: [
              texts.week,
              texts.load,
              texts.minutes,
              texts.sessions,
              texts.compliance,
            ],
            data: [
              for (final w in weeks)
                [
                  day.format(w.start),
                  texts.plannedDone(
                    '${w.plannedLoad.round()}',
                    '${w.doneLoad.round()}',
                  ),
                  texts.plannedDone('${w.plannedMinutes}', '${w.doneMinutes}'),
                  texts.plannedDone(
                    '${w.plannedSessions}',
                    '${w.completedSessions}',
                  ),
                  switch (w.compliance) {
                    null => '–',
                    final c => '${c.round()} %',
                  },
                ],
            ],
          ),
        ],
      ),
    ),
  );
  return doc.save();
}
