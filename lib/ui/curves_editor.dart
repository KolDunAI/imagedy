import 'dart:math' as math;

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
        final p = GlassScope.paletteOf(context);
        Widget curve({bool bare = false}) => CustomPaint(
          size: size,
          painter: _CurvesPainter(
            widget.value.clone(),
            _dragIndex,
            p.textMuted,
            p.accent,
            bare: bare,
          ),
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
        Positioned.fill(child: SoloShade(child: curve)),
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

class _CurvesPainter extends CustomPainter {
  _CurvesPainter(
    this.curves,
    this.dragIndex,
    this.gridColor,
    this.accent, {
    this.bare = false,
  });
  final CurvesAdjustment curves;
  final int dragIndex;
  final Color gridColor;
  final Color accent;

  /// Only the curve and its points.
  final bool bare;

  @override
  void paint(Canvas canvas, Size size) {
    if (!bare) _paintGrid(canvas, size);
    // Curve from LUT.
    final lut = curves.buildLut();
    final path = Path();
    for (var i = 0; i < 256; i++) {
      final x = i / 255 * size.width;
      final y = (1 - lut[i] / 255) * size.height;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..color = accent,
    );
    // Points.
    for (var i = 0; i < curves.points.length; i++) {
      final pt = curves.points[i];
      final c = Offset(pt.dx * size.width, (1 - pt.dy) * size.height);
      canvas.drawCircle(
        c,
        i == dragIndex ? 11 : 9,
        Paint()..color = i == dragIndex ? accent : Colors.white,
      );
      canvas.drawCircle(
        c,
        i == dragIndex ? 11 : 9,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = accent,
      );
    }
  }

  void _paintGrid(Canvas canvas, Size size) {
    final gridPaint = Paint()
      ..color = gridColor.withValues(alpha: 0.25)
      ..strokeWidth = 1;
    for (var i = 1; i < 4; i++) {
      final x = size.width * i / 4;
      final y = size.height * i / 4;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), gridPaint);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }
    final border = Paint()
      ..style = PaintingStyle.stroke
      ..color = gridColor.withValues(alpha: 0.6)
      ..strokeWidth = 1.5;
    canvas.drawRect(Offset.zero & size, border);
    // Diagonal reference.
    final diag = Paint()
      ..color = gridColor.withValues(alpha: 0.35)
      ..strokeWidth = 1;
    canvas.drawLine(Offset.zero, Offset(size.width, size.height), diag);
  }

  @override
  bool shouldRepaint(_CurvesPainter old) =>
      old.curves != curves || old.dragIndex != dragIndex;
}
