import 'dart:math' as math;

import 'package:fjelia_core/services/course/course.dart' show CourseCheckpoint;
import 'package:fjelia_core/services/course/course_profile.dart';
import 'package:fjelia_core/utils/label_rows.dart';
import 'package:flutter/widgets.dart';

/// The course's elevation profile, each slice coloured by its grade, with
/// the checkpoints' names above and a dashed line down to a dot on the
/// profile; a line at [hoverKm]. The phone and the desktop draw it alike,
/// in their own sizes.
class CourseProfilePainter extends CustomPainter {
  CourseProfilePainter({
    required this.profile,
    required this.checkpoints,
    required this.hoverKm,
    required this.left,
    required this.bottom,
    required this.text,
    required this.line,
    this.labelSize = 10,
    this.rowHeight = 14,
    this.nameWidth = 120,
    this.dotRadius = 4,
  });
  final CourseProfile profile;
  final List<CourseCheckpoint> checkpoints;
  final double? hoverKm;
  final double left, bottom;
  final TextStyle text;
  final Color line;

  /// Axis and checkpoint label size, a checkpoint name row, the widest
  /// name, the checkpoint dot.
  final double labelSize, rowHeight, nameWidth, dotRadius;

  void _label(Canvas c, String s, Offset at, {bool right = false}) {
    final p = TextPainter(
      text: TextSpan(
        text: s,
        style: text.copyWith(fontSize: labelSize),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    p.paint(c, at - Offset(right ? p.width : p.width / 2, 0));
  }

  @override
  void paint(Canvas canvas, Size size) {
    final pts = profile.profile;
    if (pts.length < 2) return;
    final w = size.width - left, h = size.height - bottom;
    // Room above the profile for the checkpoint names, two rows.
    final band = checkpoints.isEmpty ? 0.0 : rowHeight * 2 + 4;
    // Rounded height range with some air above.
    final step = profile.maxEle - profile.minEle > 1000 ? 500.0 : 100.0;
    final lo = (profile.minEle / step).floor() * step;
    final hi = math.max(lo + step, (profile.maxEle / step).ceil() * step);
    double x(double km) => left + km / profile.distanceKm * w;
    double y(double ele) => h - (ele - lo) / (hi - lo) * (h - band) * 0.95;
    final grid = Paint()
      ..color = line
      ..strokeWidth = 0.5;
    for (var e = lo; e <= hi; e += step) {
      canvas.drawLine(Offset(left, y(e)), Offset(size.width, y(e)), grid);
      _label(canvas, '${e.round()} m', Offset(left - 4, y(e) - 6), right: true);
    }
    final kmStep = profile.distanceKm > 100
        ? 20
        : profile.distanceKm > 40
        ? 10
        : 5;
    for (var k = 0; k <= profile.distanceKm; k += kmStep) {
      _label(canvas, '$k km', Offset(x(k.toDouble()), h + 4));
    }
    // One slice per pixel column, coloured by its grade.
    final columns = w.ceil();
    var i = 0;
    for (var col = 0; col < columns; col++) {
      final km = col / columns * profile.distanceKm;
      while (i < pts.length - 1 && pts[i].km < km) {
        i++;
      }
      final p = pts[i];
      canvas.drawRect(
        Rect.fromLTRB(left + col, y(p.ele), left + col + 1.2, h),
        Paint()..color = Color(gradeArgb(p.grade)).withValues(alpha: .85),
      );
    }
    final outline = Path()..moveTo(x(pts.first.km), y(pts.first.ele));
    for (final p in pts.skip(1)) {
      outline.lineTo(x(p.km), y(p.ele));
    }
    canvas.drawPath(
      outline,
      Paint()
        ..color = text.color!.withValues(alpha: .7)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    // Each checkpoint: its name above the profile (rows shared by
    // placeLabels from fjelia_core), a dashed line down to a dot on it.
    final ink = text.color!;
    final marks = [...checkpoints]..sort((a, b) => a.km.compareTo(b.km));
    final names = [
      for (final c in marks)
        TextPainter(
          text: TextSpan(
            text: c.name,
            style: text.copyWith(fontSize: labelSize, color: ink),
          ),
          textDirection: TextDirection.ltr,
          maxLines: 1,
          ellipsis: '…',
        )..layout(maxWidth: nameWidth),
    ];
    final places = placeLabels(
      [
        for (final (i, c) in marks.indexed)
          (centre: x(c.km.clamp(0, profile.distanceKm)), width: names[i].width),
      ],
      left: left,
      right: size.width,
    );
    for (final (i, c) in marks.indexed) {
      final cx = x(c.km.clamp(0, profile.distanceKm));
      final at =
          pts[((c.km / profile.distanceKm) * (pts.length - 1)).round().clamp(
            0,
            pts.length - 1,
          )];
      final row = places[i].row;
      names[i].paint(canvas, Offset(places[i].x, row * rowHeight));
      final dash = Paint()
        ..color = ink.withValues(alpha: .7)
        ..strokeWidth = 1;
      final dot = y(at.ele);
      for (var d = row * rowHeight + rowHeight; d < dot - 4; d += 6) {
        canvas.drawLine(
          Offset(cx, d),
          Offset(cx, math.min(d + 3, dot - 4)),
          dash,
        );
      }
      canvas.drawCircle(
        Offset(cx, dot),
        dotRadius,
        Paint()..color = const Color(0xFFFFFFFF),
      );
      canvas.drawCircle(
        Offset(cx, dot),
        dotRadius,
        Paint()
          ..color = ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    }
    if (hoverKm case final km?) {
      canvas.drawLine(
        Offset(x(km), 0),
        Offset(x(km), h),
        Paint()
          ..color = text.color!
          ..strokeWidth = 1,
      );
    }
  }

  @override
  bool shouldRepaint(CourseProfilePainter old) =>
      old.profile != profile ||
      old.hoverKm != hoverKm ||
      old.checkpoints != checkpoints ||
      old.line != line ||
      old.text != text;
}
