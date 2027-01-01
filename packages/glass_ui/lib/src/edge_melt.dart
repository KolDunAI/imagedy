import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'glass.dart' show GlassScope;

/// Блок горизонтального списка, который не обрезается краем контейнера.
///
/// Пока блок пересекает край, он раскладывается уже — ровно по видимой
/// части, поэтому его скруглённый конец остаётся целым, а подпись уходит в
/// прозрачность. Когда не помещается и значок ([minWidth]), блок с анимацией
/// сливается со стенкой контейнера, как капля; при обратной прокрутке
/// вытекает из неё.
///
/// Работает внутри ленивого горизонтального списка (`ListView`). Место блока
/// в списке не меняется, поэтому прокрутка не дёргается. Ребёнок должен
/// уметь сужаться до [minWidth] (`GlassButton` с `labelOverflow: fade`).
class EdgeMelt extends StatefulWidget {
  const EdgeMelt({
    super.key,
    required this.viewportExtent,
    required this.minWidth,
    required this.color,
    this.inset = 6,
    required this.child,
  });

  /// Ширина видимой области списка (из `LayoutBuilder`).
  final double viewportExtent;

  /// Наименьшая ширина, при которой значок ещё помещается.
  final double minWidth;

  /// Цвет капли — заливка блока.
  final Color color;

  /// Зазор между концом блока и стенкой контейнера.
  final double inset;
  final Widget child;

  @override
  State<EdgeMelt> createState() => _EdgeMeltState();
}

class _EdgeMeltState extends State<EdgeMelt>
    with SingleTickerProviderStateMixin {
  late final AnimationController _melt = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
  );
  ScrollPosition? _position;
  bool _still = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _position = Scrollable.of(context).position;
    _still =
        MediaQuery.disableAnimationsOf(context) || GlassScope.lightOf(context);
  }

  @override
  void dispose() {
    _melt.dispose();
    super.dispose();
  }

  void _onFits(bool fits, bool animate) {
    if (!mounted) return;
    final to = fits ? 0.0 : 1.0;
    if (!animate || _still) {
      _melt.value = to;
    } else {
      _melt.animateTo(to, curve: Curves.easeInOut);
    }
  }

  @override
  Widget build(BuildContext context) => _EdgeMeltBox(
    position: _position!,
    melt: _melt,
    viewportExtent: widget.viewportExtent,
    minWidth: widget.minWidth,
    inset: widget.inset,
    color: widget.color,
    onFits: _onFits,
    child: widget.child,
  );
}

class _EdgeMeltBox extends SingleChildRenderObjectWidget {
  const _EdgeMeltBox({
    required this.position,
    required this.melt,
    required this.viewportExtent,
    required this.minWidth,
    required this.inset,
    required this.color,
    required this.onFits,
    super.child,
  });

  final ScrollPosition position;
  final Animation<double> melt;
  final double viewportExtent, minWidth, inset;
  final Color color;
  final void Function(bool fits, bool animate) onFits;

  @override
  RenderEdgeMelt createRenderObject(BuildContext context) =>
      RenderEdgeMelt(position, melt, onFits)
        ..viewportExtent = viewportExtent
        ..minWidth = minWidth
        ..inset = inset
        ..color = color;

  @override
  void updateRenderObject(BuildContext context, RenderEdgeMelt renderObject) {
    renderObject
      ..position = position
      ..viewportExtent = viewportExtent
      ..minWidth = minWidth
      ..inset = inset
      ..color = color
      ..checkAfterFrame();
  }
}

class RenderEdgeMelt extends RenderProxyBox {
  RenderEdgeMelt(this._position, this._melt, this._onFits);

  ScrollPosition _position;
  set position(ScrollPosition v) {
    if (v == _position) return;
    if (attached) {
      _position.removeListener(_check);
      v.addListener(_check);
    }
    _position = v;
  }

  final Animation<double> _melt;
  final void Function(bool fits, bool animate) _onFits;
  double viewportExtent = 0, minWidth = 48, inset = 6;
  Color _color = const Color(0x00000000);
  set color(Color v) {
    if (v == _color) return;
    _color = v;
    markNeedsPaint();
  }

  /// Сколько срезано слева и справа — с этим разложен ребёнок.
  double _cutLeft = 0, _cutRight = 0;

  /// Стенки контейнера в координатах блока.
  double _wallLeft = 0, _wallRight = 0;

  /// За какую сторону блок уходил последним.
  bool _atLeft = false;
  bool? _fits;
  bool _scheduled = false;
  final _opacity = LayerHandle<OpacityLayer>();

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _position.addListener(_check);
    _melt.addListener(markNeedsPaint);
    checkAfterFrame();
  }

  @override
  void detach() {
    _position.removeListener(_check);
    _melt.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void dispose() {
    _opacity.layer = null;
    super.dispose();
  }

  /// Места соседей известны только после раскладки списка.
  void checkAfterFrame() {
    if (_scheduled) return;
    _scheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (attached) _check();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  /// Начало блока в координатах прокрутки; null — ещё не разложен.
  double? get _start {
    RenderObject? node = this;
    while (node != null) {
      final data = node.parentData;
      final up = node.parent;
      if (data is SliverMultiBoxAdaptorParentData && up is RenderSliver) {
        final at = data.layoutOffset;
        return at == null ? null : at + up.constraints.precedingScrollExtent;
      }
      node = up;
    }
    return null;
  }

  void _check() {
    if (!hasSize || !_position.hasPixels) return;
    final start = _start;
    if (start == null) return;
    final x = start - _position.pixels;
    final left = math.max(0.0, inset - x);
    final right = math.max(0.0, x + size.width - (viewportExtent - inset));
    // Блок, который целиком помещается, может чуть заходить на зазор.
    final fits =
        size.width - left - right >= math.min(minWidth, size.width) - 4;
    _wallLeft = -x;
    _wallRight = viewportExtent - x;
    if (left > 0 || right > 0) _atLeft = left > 0;
    if (_melt.value > 0 && _melt.value < 1) markNeedsPaint();
    if (fits != _fits) {
      final first = _fits == null;
      _fits = fits;
      _onFits(fits, !first);
    }
    if (left != _cutLeft || right != _cutRight) {
      _cutLeft = left;
      _cutRight = right;
      markNeedsLayout();
    }
  }

  @override
  void performLayout() {
    final child = this.child!;
    child.layout(constraints, parentUsesSize: true);
    size = constraints.constrain(child.size);
    final natural = child.size.width;
    final room = natural - _cutLeft - _cutRight;
    if (room < natural) {
      final w = math.max(room, math.min(minWidth, natural));
      child.layout(
        constraints.copyWith(minWidth: 0, maxWidth: w),
        parentUsesSize: true,
      );
    }
  }

  /// Левый край ребёнка: блок прижат к той стороне, за которую уходит.
  double get _childX {
    if (_cutLeft <= 0 && _cutRight <= 0) return 0;
    return _atLeft ? _cutLeft : size.width - _cutRight - child!.size.width;
  }

  /// Доля размера блока при слиянии: не больше оставшегося места, чтобы
  /// не наезжать на соседа при быстрой прокрутке.
  double get _scale {
    final t = _melt.value;
    if (t == 0) return 1;
    final room = math.max(0.0, size.width - _cutLeft - _cutRight);
    return math.min(1 - t, (room + inset) / child!.size.width).clamp(0.0, 1.0);
  }

  Matrix4 get _childTransform {
    final s = _scale;
    final w = child!.size.width, h = child!.size.height;
    final ax = _atLeft ? _childX : _childX + w;
    // к стенке: по мере слияния закрывается и зазор
    final pull = (_atLeft ? -inset : inset) * _melt.value;
    return Matrix4.translationValues(ax + pull, h / 2, 0)
      ..multiply(Matrix4.diagonal3Values(s, s, 1))
      ..multiply(Matrix4.translationValues(_childX - ax, -h / 2, 0));
  }

  @override
  void applyPaintTransform(RenderObject child, Matrix4 transform) {
    // Слитый блок не рисуется; прокрутка к нему (фокус, экранный диктор)
    // должна вести на его настоящее место, а не к стенке.
    if (_melt.value < 1) transform.multiply(_childTransform);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    if (_melt.value > 0.3) return false;
    return result.addWithPaintOffset(
      offset: Offset(_childX, 0),
      position: position,
      hitTest: (r, p) => child!.hitTest(r, position: p),
    );
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (_fits ?? true) super.visitChildrenForSemantics(visitor);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final t = _melt.value;
    if (t == 0) {
      _opacity.layer = null;
      context.paintChild(child!, offset + Offset(_childX, 0));
      return;
    }
    if (t >= 1) {
      _opacity.layer = null;
      return;
    }
    _paintDrop(context.canvas, offset, t);
    final alpha = ((1 - t * 1.5).clamp(0.0, 1.0) * 255).round();
    if (alpha == 0) {
      _opacity.layer = null;
      return;
    }
    _opacity.layer = context.pushOpacity(
      offset,
      alpha,
      (c, o) => c.pushTransform(
        needsCompositing,
        o,
        _childTransform,
        (c, o) => c.paintChild(child!, o),
      ),
      oldLayer: _opacity.layer,
    );
  }

  /// Капля: полукруглый конец блока, который вогнутыми плечами растекается
  /// по стенке и уходит в неё.
  void _paintDrop(Canvas canvas, Offset offset, double t) {
    final dir = _atLeft ? 1.0 : -1.0;
    final wall = _atLeft ? _wallLeft : _wallRight;
    // блок уже отъехал от стенки: капля тянется за ним и рвётся
    final gap = math.max(
      0.0,
      (_atLeft ? _childX - wall : wall - _childX - child!.size.width) - inset,
    );
    final reach = (child!.size.width + inset) * _scale + gap;
    if (reach < 0.5) return;
    final cy = size.height / 2;
    final spread = Curves.easeOut.transform(math.min(1, t * 2));
    final foot = 14 + 10 * spread; // половина основания у стенки
    final neck = 18 * (1 - 0.45 * t); // половина высоты тела
    final tip = math.min(reach, neck);
    Offset at(double dx, double dy) =>
        offset + Offset(wall + dir * dx, cy + dy);
    void cubic(Path p, Offset a, Offset b, Offset c) =>
        p.cubicTo(a.dx, a.dy, b.dx, b.dy, c.dx, c.dy);
    final body = reach - tip;
    final path = Path()..moveTo(at(0, -foot).dx, at(0, -foot).dy);
    cubic(path, at(0, -neck), at(body * 0.4, -neck), at(body, -neck));
    cubic(
      path,
      at(body + tip * 0.55, -neck),
      at(reach, -neck * 0.55),
      at(reach, 0),
    );
    cubic(
      path,
      at(reach, neck * 0.55),
      at(body + tip * 0.55, neck),
      at(body, neck),
    );
    cubic(path, at(body * 0.4, neck), at(0, neck), at(0, foot));
    path.close();
    // проступает, пока гаснет сам блок, и растворяется в стенке
    final a =
        math.min(1.0, t * 4) * (1 - t * t * t) * (1 - gap / 40).clamp(0.0, 1.0);
    if (a <= 0) return;
    canvas.drawPath(
      path,
      Paint()..color = _color.withValues(alpha: _color.a * a),
    );
  }
}
