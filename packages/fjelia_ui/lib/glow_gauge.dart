import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// The ring at the top of the phone's Status, three quarters round in its
/// gradient, shared with the desktop. When it appears the arc sweeps in, a
/// glint runs along it to the value and the glow breathes twice before it
/// settles; once, so the page comes to rest.
class GlowGauge extends StatefulWidget {
  const GlowGauge({
    super.key,
    required this.label,
    required this.fraction,
    required this.text,
    required this.colors,
    required this.trackColor,
    required this.unitColor,
    this.unit = '',
    this.labelColors,
    this.size = 92,
    this.animate = true,
  });

  final String label;

  /// How full, 0–1; null when there is no value (an empty ring, "—").
  final double? fraction;

  /// The value as shown in the middle.
  final String text;

  /// Under the value: "%", "TRIMP".
  final String unit;

  /// The ring's gradient, start to end.
  final List<Color> colors;

  /// The label's gradient; [colors] when null (deepen them on a light look).
  final List<Color>? labelColors;

  /// The empty ring and the unit.
  final Color trackColor, unitColor;

  final double size;

  /// False: the value and the glow at once (reduced motion, tests).
  final bool animate;

  @override
  State<GlowGauge> createState() => _GlowGaugeState();
}

class _GlowGaugeState extends State<GlowGauge>
    with SingleTickerProviderStateMixin {
  late final _run = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2600),
  );

  double get _fraction => (widget.fraction ?? 0).clamp(0, 1).toDouble();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_run.isDismissed) _play();
  }

  @override
  void didUpdateWidget(GlowGauge old) {
    super.didUpdateWidget(old);
    if (old.fraction != widget.fraction) _play();
  }

  void _play() {
    if (!widget.animate ||
        (MediaQuery.maybeDisableAnimationsOf(context) ?? false)) {
      _run.value = 1;
    } else {
      _run.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _run.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scale = widget.size / 92;
    return Semantics(
      label: '${widget.label}: ${widget.text} ${widget.unit}',
      excludeSemantics: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox.square(
            dimension: widget.size,
            // The figure and its unit are sized to the ring (scale): text
            // scaling on top made them spill out of it.
            child: MediaQuery.withNoTextScaling(
              child: AnimatedBuilder(
                animation: _run,
                builder: (context, child) {
                  final t = _run.value;
                  // The arc in the first 40 %, then a glint runs along it
                  // from the start to the value.
                  final fill = Curves.easeOutCubic.transform(
                    (t / .4).clamp(0, 1),
                  );
                  final glint = t > .38 && t < .78
                      ? Curves.easeInOut.transform((t - .38) / .4)
                      : null;
                  // Two breaths of light, fading to a glow above rest.
                  final breath = t <= .4
                      ? fill
                      : 1 +
                            .6 *
                                math.sin((t - .4) / .6 * 2 * math.pi).abs() *
                                (1 - (t - .4) / .6);
                  return CustomPaint(
                    painter: GlowGaugePainter(
                      _fraction * fill,
                      widget.colors,
                      track: widget.trackColor,
                      glow: breath,
                      glint: glint == null ? null : _fraction * glint,
                      scale: scale,
                    ),
                    child: child,
                  );
                },
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.fraction == null ? '—' : widget.text,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 23 * scale,
                          height: 1.1,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      // The unit centred below the number; every gauge keeps
                      // the same height so the numbers line up.
                      SizedBox(
                        height: 11 * scale,
                        child: Text(
                          widget.fraction == null ? '' : widget.unit,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 9 * scale,
                            fontWeight: FontWeight.w600,
                            color: widget.unitColor,
                            letterSpacing: .6,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          SizedBox(height: 2 * scale),
          ShaderMask(
            blendMode: BlendMode.srcIn,
            shaderCallback: LinearGradient(
              colors: widget.labelColors ?? widget.colors,
            ).createShader,
            child: Text(
              widget.label.toUpperCase(),
              style: TextStyle(
                fontSize: 10 * scale,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.4,
                color: const Color(0xFFFFFFFF),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The ring of [GlowGauge]: an empty track, the arc to [value] with a wide
/// halo and a tight glow, a light at its end and, while it runs, a glint.
class GlowGaugePainter extends CustomPainter {
  GlowGaugePainter(
    this.value,
    this.colors, {
    required this.track,
    this.glow = 1,
    this.glint,
    this.scale = 1,
  });
  final double value;
  final List<Color> colors;
  final Color track;

  /// How strong the light is: 1 at rest, more while it breathes.
  final double glow;

  /// Where the running glint is, as a share of the ring; null when done.
  final double? glint;

  /// The size against the phone's 92 points.
  final double scale;

  static const _start = math.pi * .75;
  static const _sweep = math.pi * 1.5;

  Offset _at(Rect rect, double share) {
    final angle = _start + _sweep * share;
    return rect.center +
        Offset(math.cos(angle), math.sin(angle)) * (rect.width / 2);
  }

  @override
  void paint(Canvas c, Size s) {
    final inset = 7 * scale;
    final rect = Rect.fromLTWH(
      inset,
      inset,
      s.width - 2 * inset,
      s.height - 2 * inset,
    );
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 8 * scale
      ..strokeCap = StrokeCap.round
      ..color = track;
    c.drawArc(rect, _start, _sweep, false, p);
    if (value <= 0) return;
    // Round the whole circle, so the rounded start cap just before the
    // first angle takes the first colour, not the last.
    final shader = SweepGradient(
      colors: [colors.first, colors.last, colors.last, colors.first],
      stops: const [0, .75, .85, 1],
      transform: const GradientRotation(_start),
    ).createShader(rect);
    final sweep = _sweep * value;
    Paint light(double width, double blur, double alpha) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width * scale
      ..strokeCap = StrokeCap.round
      ..shader = shader
      ..color = const Color(0xFFFFFFFF).withValues(alpha: alpha.clamp(0, 1))
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, blur * scale);
    // A wide halo, a tight glow, then the sharp arc on top.
    c.drawArc(rect, _start, sweep, false, light(16, 14 * glow, .45 * glow));
    c.drawArc(rect, _start, sweep, false, light(10, 6, .9 * glow));
    c.drawArc(rect, _start, sweep, false, p..shader = shader);
    final tip = _at(rect, value);
    c.drawCircle(
      tip,
      (7 + 3 * (glow - 1)) * scale,
      Paint()
        ..color = colors.last.withValues(alpha: (.7 * glow).clamp(0, 1))
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, 6 * scale),
    );
    c.drawCircle(tip, 3 * scale, Paint()..color = const Color(0xFFFFFFFF));
    if (glint case final g?) {
      final at = _at(rect, g);
      c.drawCircle(
        at,
        9 * scale,
        Paint()
          ..color = const Color(0x8CFFFFFF)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, 7 * scale),
      );
      c.drawCircle(at, 2.5 * scale, Paint()..color = const Color(0xFFFFFFFF));
    }
  }

  @override
  bool shouldRepaint(covariant GlowGaugePainter old) =>
      old.value != value ||
      old.colors != colors ||
      old.track != track ||
      old.glow != glow ||
      old.glint != glint ||
      old.scale != scale;
}

/// An accent colour as text or line on a light background: deepened so pale
/// tones (lime, yellow, cyan) stay readable on white; as the phone's
/// LightFjelia does.
Color accentOnLight(Color c) {
  final hsl = HSLColor.fromColor(c);
  return hsl
      .withLightness((hsl.lightness * .72).clamp(0, .42))
      .withSaturation((hsl.saturation * 1.05).clamp(0, 1))
      .toColor();
}
