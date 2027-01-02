import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../engine/selection.dart';
import '../state/editor_controller.dart';

/// Shows which area the AI is filling: a pulsing tint with a light band
/// running over exactly the pixels of [EditorController.fillArea]. Lies
/// over the canvas in its own repaint layer (the canvas itself is not
/// repainted for the animation), lets all pointers through and follows
/// pan, zoom and moves of the layer.
class AiFillOverlay extends StatefulWidget {
  const AiFillOverlay({
    super.key,
    required this.controller,
    required this.color,
  });

  final EditorController controller;
  final Color color;

  @override
  State<AiFillOverlay> createState() => _AiFillOverlayState();
}

class _AiFillOverlayState extends State<AiFillOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );
  SelectionMask? _area;
  ui.Image? _mask;
  Rect _bounds = Rect.zero;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _anim.stop();
      _anim.value = 0.5;
    } else if (!_anim.isAnimating) {
      _anim.repeat();
    }
    _loadMask();
  }

  @override
  void didUpdateWidget(AiFillOverlay old) {
    super.didUpdateWidget(old);
    _loadMask();
  }

  /// The area as an alpha image (its bounds only, at most 1024 px).
  void _loadMask() {
    final area = widget.controller.fillArea;
    if (area == null || identical(area, _area)) return;
    _area = area;
    final b = area.bounds;
    if (b == null) return;
    final x0 = b.left.floor(), y0 = b.top.floor();
    final w = b.right.ceil() - x0, h = b.bottom.ceil() - y0;
    final step = math.max(1, (math.max(w, h) / 1024).ceil());
    final mw = (w / step).ceil(), mh = (h / step).ceil();
    final px = Uint8List(mw * mh * 4);
    for (var y = 0; y < mh; y++) {
      for (var x = 0; x < mw; x++) {
        final a = area.alphaAt(x0 + x * step, y0 + y * step);
        // premultiplied white
        px.fillRange((y * mw + x) * 4, (y * mw + x) * 4 + 4, a);
      }
    }
    ui.decodeImageFromPixels(px, mw, mh, ui.PixelFormat.rgba8888, (image) {
      if (!mounted || !identical(area, _area)) {
        image.dispose();
        return;
      }
      setState(() {
        _mask?.dispose();
        _mask = image;
        _bounds = Rect.fromLTWH(
          x0.toDouble(),
          y0.toDouble(),
          (mw * step).toDouble(),
          (mh * step).toDouble(),
        );
      });
    });
  }

  @override
  void dispose() {
    _anim.dispose();
    _mask?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: CustomPaint(
        painter: _AiFillPainter(
          widget.controller,
          _anim,
          _mask,
          _bounds,
          widget.color,
        ),
      ),
    ),
  );
}

class _AiFillPainter extends CustomPainter {
  _AiFillPainter(this.c, this.anim, this.mask, this.bounds, this.color)
    : super(repaint: Listenable.merge([c, c.view, anim]));

  final EditorController c;
  final Animation<double> anim;
  final ui.Image? mask;
  final Rect bounds;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final image = mask;
    final m = c.fillAreaMatrix;
    if (image == null || m == null) return;
    canvas.clipRect(Offset.zero & size);
    canvas.translate(c.viewOffset.dx, c.viewOffset.dy);
    canvas.scale(c.viewScale);
    canvas.clipRect(
      Rect.fromLTWH(0, 0, c.doc.width.toDouble(), c.doc.height.toDouble()),
    );
    canvas.transform(
      Float64List.fromList([
        m[0], m[3], 0, m[6], //
        m[1], m[4], 0, m[7], //
        0, 0, 1, 0, //
        m[2], m[5], 0, m[8], //
      ]),
    );
    final t = anim.value;
    final pulse = 0.5 - 0.5 * math.cos(t * 2 * math.pi);
    // the band enters and leaves fully outside the area
    final c0 = -1.6 + 3.2 * t;
    final tint = color.withValues(alpha: 0.35 + 0.2 * pulse);
    canvas.saveLayer(bounds, Paint());
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      bounds,
      Paint()..filterQuality = FilterQuality.low,
    );
    canvas.drawRect(
      bounds,
      Paint()
        ..blendMode = ui.BlendMode.srcIn
        ..shader = LinearGradient(
          begin: Alignment(c0 - 0.6, -0.6),
          end: Alignment(c0 + 0.6, 0.6),
          colors: [tint, Colors.white.withValues(alpha: 0.85), tint],
        ).createShader(bounds),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_AiFillPainter old) =>
      old.mask != mask || old.color != color || old.bounds != bounds;
}
