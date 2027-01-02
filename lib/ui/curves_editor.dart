import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../engine/adjustments.dart';

import 'package:glass_ui/glass_ui.dart';

import 'solo.dart';

/// Interactive tone-curve editor. Tap empty space to add a point (max 12),
/// drag points to reshape, double-tap a point to remove it. Endpoints
/// move only vertically.
class CurvesEditor extends StatefulWidget {
  const CurvesEditor({
    super.key,
    required this.value,
    required this.onChanged,
    this.onDragActiveChanged,
  });

  final CurvesAdjustment value;
  final VoidCallback onChanged;

  /// True от нажатия на точку до отпускания: родитель (скролл-панель)
  /// блокирует свою прокрутку, иначе вертикальный скролл уводит точку.
  final ValueChanged<bool>? onDragActiveChanged;

  @override
  State<CurvesEditor> createState() => _CurvesEditorState();
}

class _CurvesEditorState extends State<CurvesEditor> {
  final _solo = GlobalKey<SoloState>();
  int _dragIndex = -1;
  Size _size = const Size(300, 170);
  // Старт драга в глобальных координатах: движение точки считаем от
  // дельты пальца, а не от локальной позиции — иначе прокрутка панели
  // под пальцем уводит точку мимо (локальные координаты плывут).
  Offset _dragStartGlobal = Offset.zero;
  Offset _dragStartUnit = Offset.zero;

  Offset _toUnit(Offset local, Size size) => Offset(
    (local.dx / size.width).clamp(0.0, 1.0),
    1 - (local.dy / size.height).clamp(0.0, 1.0),
  );

  Offset _toPx(Offset unit, Size size) =>
      Offset(unit.dx * size.width, (1 - unit.dy) * size.height);

  int _nearest(Offset local, Size size) {
    var best = -1;
    var bestDist = 1e9;
    for (var i = 0; i < widget.value.points.length; i++) {
      final p = _toPx(widget.value.points[i], size);
      final d = (p - local).distance;
      if (d < bestDist) {
        bestDist = d;
        best = i;
      }
    }
    return bestDist < 44 ? best : -1;
  }

  void _clampPoint(int i, Offset unit) {
    final pts = widget.value.points;
    final isEnd = i == 0 || i == pts.length - 1;
    final fixedX = isEnd ? pts[i].dx : null;
    final x = (fixedX ?? unit.dx).clamp(0.0, 1.0);
    var y = unit.dy.clamp(0.0, 1.0);
    // Keep x strictly between neighbours to avoid degenerate segments.
    if (!isEnd && pts.length > 2) {
      final sorted = [...pts]..sort((a, b) => a.dx.compareTo(b.dx));
      final idx = sorted.indexOf(pts[i]);
      if (idx > 0 && idx < sorted.length - 1) {
        final lo = sorted[idx - 1].dx + 0.01;
        final hi = sorted[idx + 1].dx - 0.01;
        y = unit.dy.clamp(0.0, 1.0);
        pts[i] = Offset(x.clamp(lo, hi), y);
        return;
      }
    }
    pts[i] = Offset(x, y);
  }

  void _onDown(PointerDownEvent e) {
    final size = _size;
    final near = _nearest(e.localPosition, size);
    if (near >= 0) {
      _dragIndex = near;
    } else if (widget.value.points.length < 12) {
      final u = _toUnit(e.localPosition, size);
      if (u.dx > 0.02 && u.dx < 0.98) {
        widget.value.points.add(u);
        widget.value.points.sort((a, b) => a.dx.compareTo(b.dx));
        _dragIndex = widget.value.points.indexOf(u);
      }
    }
    if (_dragIndex >= 0) {
      _dragStartGlobal = e.position;
      _dragStartUnit = widget.value.points[_dragIndex];
      widget.onDragActiveChanged?.call(true);
    }
    setState(() {});
    widget.onChanged();
  }

  void _onMove(PointerMoveEvent e) {
    if (_dragIndex < 0) return;
    final d = e.position - _dragStartGlobal;
    // a plain tap (new point) does not hide the menu
    if (d.distance > 2) _solo.currentState?.begin();
    final unit = Offset(
      _dragStartUnit.dx + d.dx / _size.width,
      _dragStartUnit.dy - d.dy / _size.height,
    );
    _clampPoint(_dragIndex, unit);
    setState(() {});
    widget.onChanged();
  }

  void _onUp(PointerEvent e) {
    if (_dragIndex >= 0) widget.onDragActiveChanged?.call(false);
    _solo.currentState?.end();
    _dragIndex = -1;
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        // the height the parent gives; points are placed by the same size
        // as they are drawn
        final size = box.constrain(Size(box.maxWidth, 170));
        _size = size;
        // Сырой Listener вместо GestureDetector-пана: пан внутри
        // скролл-панели проигрывал арену прокрутке (точка уезжала
        // вместе с контентом). Listener получает события мимо арены,
        // а родитель на время драга блокирует свой скролл
        // (onDragActiveChanged). Двойной тап остался на детекторе.
        Widget curve({bool bare = false}) => GlassCurve(
          size: size,
          curves: widget.value,
          dragIndex: _dragIndex,
          bare: bare,
        );
        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: _onDown,
          onPointerMove: _onMove,
          onPointerUp: _onUp,
          onPointerCancel: _onUp,
          child: GestureDetector(
            // wins the drag over a scroll view around the editor
            onVerticalDragStart: (_) {},
            onHorizontalDragStart: (_) {},
            onDoubleTapDown: (d) {
              final near = _nearest(d.localPosition, size);
              if (near > 0 && near < widget.value.points.length - 1) {
                widget.value.points.removeAt(near);
                setState(() {});
                widget.onChanged();
              }
            },
            child: Solo(
              key: _solo,
              copy: _alone(curve(bare: true), size),
              child: curve(),
            ),
          ),
        );
      },
    );
  }

  /// What stays over the picture during a drag: the curve without its grid,
  /// and the dragged point's levels (input → output) above the finger.
  Widget _alone(Widget curve, Size size) {
    if (_dragIndex < 0 || _dragIndex >= widget.value.points.length) {
      return curve;
    }
    const width = 104.0;
    final unit = widget.value.points[_dragIndex];
    final at = _toPx(unit, size);
    int level(double v) => (v * 255).round();
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(child: curve),
        Positioned(
          left: (at.dx - width / 2).clamp(
            0.0,
            math.max(0.0, size.width - width),
          ),
          top: math.max(at.dy - 56 - SoloValue.height, -48),
          child: SoloValue(
            '${level(unit.dx)} → ${level(unit.dy)}',
            width: width,
          ),
        ),
      ],
    );
  }
}

/// The curve as a thin glowing white line with a drop of liquid glass on
/// every point. [bare] leaves the grid out.
class GlassCurve extends StatelessWidget {
  const GlassCurve({
    super.key,
    required this.size,
    required this.curves,
    this.dragIndex = -1,
    this.bare = false,
  });

  final Size size;
  final CurvesAdjustment curves;
  final int dragIndex;
  final bool bare;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final y = curves.evaluator();
    final steps = math.max(48, (size.width / 3).round());
    final line = [
      for (var i = 0; i <= steps; i++)
        Offset(i / steps * size.width, (1 - y(i / steps)) * size.height),
    ];
    final path = Path()..addPolygon(line, false);
    final drops = [
      for (final (i, pt) in curves.points.indexed)
        (
          at: Offset(pt.dx * size.width, (1 - pt.dy) * size.height),
          r: i == dragIndex ? 16.0 : 12.0,
          active: i == dragIndex,
        ),
    ];
    final circles = Path();
    for (final d in drops) {
      circles.addOval(Rect.fromCircle(center: d.at, radius: d.r));
    }
    // light mode has no backdrop effects at all
    final plain = GlassScope.lightOf(context);
    final body = CustomPaint(
      size: size,
      painter: _DropsPainter(drops, p.accent),
    );

    return SizedBox.fromSize(
      size: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          if (!bare)
            Positioned.fill(
              child: CustomPaint(painter: _GridPainter(p.textMuted)),
            ),
          Positioned.fill(child: CustomPaint(painter: _LinePainter(path))),
          Positioned.fill(child: CustomPaint(painter: _Shade(circles))),
          // one filter for all drops: they show the line under them
          Positioned.fill(
            child: ClipPath(
              clipper: _PathClipper(circles),
              child: plain ? body : BackdropFilter(filter: _lens, child: body),
            ),
          ),
        ],
      ),
    );
  }

  /// Bends the picture inside a drop: a slightly softened copy of what
  /// lies a little lower.
  static final _lens = ui.ImageFilter.compose(
    outer: ui.ImageFilter.matrix(
      (Matrix4.identity()..setTranslationRaw(0, -7, 0)).storage,
    ),
    inner: ui.ImageFilter.blur(sigmaX: 1.2, sigmaY: 1.2),
  );
}

typedef _Drop = ({Offset at, double r, bool active});

class _PathClipper extends CustomClipper<Path> {
  const _PathClipper(this.path);
  final Path path;

  @override
  Path getClip(Size size) => path;

  @override
  bool shouldReclip(_PathClipper old) => old.path != path;
}

/// Shadow of a glass [shape], only around it: under the glass it would look
/// dirty. It also keeps clear glass visible on a white picture.
class _Shade extends CustomPainter {
  const _Shade(this.shape);
  final Path shape;

  @override
  void paint(Canvas canvas, Size size) => canvas
    ..save()
    ..clipPath(
      Path.combine(
        PathOperation.difference,
        Path()..addRect((Offset.zero & size).inflate(32)),
        shape,
      ),
    )
    ..drawPath(
      shape.shift(const Offset(0, 1.5)),
      Paint()
        ..color = const Color(0x80000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
    )
    ..restore();

  @override
  bool shouldRepaint(_Shade old) => old.shape != shape;
}

class _GridPainter extends CustomPainter {
  const _GridPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = color.withValues(alpha: 0.25)
      ..strokeWidth = 1;
    for (var i = 1; i < 4; i++) {
      final x = size.width * i / 4;
      final y = size.height * i / 4;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..style = PaintingStyle.stroke
        ..color = color.withValues(alpha: 0.6)
        ..strokeWidth = 1.5,
    );
    // "no change" reference
    canvas.drawLine(
      Offset(0, size.height),
      Offset(size.width, 0),
      Paint()
        ..color = color.withValues(alpha: 0.35)
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_GridPainter old) => old.color != color;
}

/// A thin white line with a white glow. The wide dark haze below it is seen
/// only on a light picture, where white alone would be lost.
class _LinePainter extends CustomPainter {
  const _LinePainter(this.line);
  final Path line;

  @override
  void paint(Canvas canvas, Size size) {
    Paint stroke(Color color, double width, [double blur = 0]) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..strokeWidth = width
      ..color = color
      ..maskFilter = blur == 0 ? null : MaskFilter.blur(BlurStyle.normal, blur);
    canvas
      ..drawPath(line, stroke(const Color(0x73000000), 9, 5))
      ..drawPath(line, stroke(const Color(0x8CFFFFFF), 7, 5))
      ..drawPath(line, stroke(const Color(0xB3FFFFFF), 3, 1.5))
      ..drawPath(line, stroke(Colors.white, 1.6));
  }

  @override
  bool shouldRepaint(_LinePainter old) => old.line != line;
}

/// Glass drops on the points: clear, with a glint on two opposite sides;
/// the dragged one is larger and tinted.
class _DropsPainter extends CustomPainter {
  const _DropsPainter(this.drops, this.accent);
  final List<_Drop> drops;
  final Color accent;

  static const _glint = SweepGradient(
    // starts at the right, goes clockwise: brightest at the upper left
    colors: [
      Color(0x59FFFFFF),
      Color(0xCCFFFFFF),
      Color(0x59FFFFFF),
      Color(0xFFFFFFFF),
      Color(0x59FFFFFF),
    ],
    stops: [0, 0.125, 0.35, 0.625, 1],
  );

  @override
  void paint(Canvas canvas, Size size) {
    for (final d in drops) {
      final box = Rect.fromCircle(center: d.at, radius: d.r);
      canvas
        ..drawOval(
          box,
          Paint()
            ..color = d.active
                ? accent.withValues(alpha: 0.4)
                : Colors.white.withValues(alpha: 0.16),
        )
        // soft light along the edge: the glass is thicker there
        ..drawCircle(
          d.at,
          d.r - 2,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 4
            ..color = const Color(0x24FFFFFF),
        )
        ..drawCircle(
          d.at,
          d.r - 0.9,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.8
            ..shader = _glint.createShader(box),
        );
    }
  }

  @override
  bool shouldRepaint(_DropsPainter old) =>
      !listEquals(old.drops, drops) || old.accent != accent;
}
