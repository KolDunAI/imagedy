import 'package:material_ui/material_ui.dart' show Axis, Rect;
import 'package:flutter_test/flutter_test.dart';
import 'package:glass_ui/glass_ui.dart';

void main() {
  test('snap: nearest edge alignment, unreachable candidates skipped', () {
    // Горизонталь: B целиком внутри, A выходит за правый край на 10px.
    // Ближайшее чистое положение: правый край A на правый край вьюпорта
    // (Δ=10), а не за boundaries B (−30 недостижимо, 120/160 дальше).
    final target = computeSnapOffset(
      rects: const [
        Rect.fromLTWH(160, 100, 50, 40), // clipped at end (right 210)
        Rect.fromLTWH(120, 100, 50, 40), // fully inside
      ],
      viewportRect: Rect.fromLTWH(0, 0, 200, 400),
      axis: Axis.horizontal,
      currentPixels: 0,
      minExtent: 0,
      maxExtent: 100,
    );
    expect(target, 10);
  });

  test('snap: nothing clipped — no snap needed', () {
    final target = computeSnapOffset(
      rects: const [
        Rect.fromLTWH(0, 100, 50, 40),
        Rect.fromLTWH(60, 100, 50, 40),
      ],
      viewportRect: Rect.fromLTWH(0, 0, 200, 400),
      axis: Axis.horizontal,
      currentPixels: 0,
      minExtent: 0,
      maxExtent: 100,
    );
    expect(target, isNull);
  });

  test('snap: vertical container aligns bottom edge', () {
    final target = computeSnapOffset(
      rects: const [
        Rect.fromLTWH(10, 380, 180, 50), // bottom 430 > 400: clipped
        Rect.fromLTWH(10, 100, 180, 50), // inside
      ],
      viewportRect: Rect.fromLTWH(0, 0, 200, 400),
      axis: Axis.vertical,
      currentPixels: 0,
      minExtent: 0,
      maxExtent: 200,
    );
    expect(target, 30);
  });

  test('snap: unreachable-only candidates yield null, not a fake clean', () {
    // Элемент торчит за начало на 10px; оба выравнивания требуют
    // отрицательной прокрутки — недостижимы, снап не нужен (null).
    final target = computeSnapOffset(
      rects: const [Rect.fromLTWH(-10, 100, 50, 40)], // clipped at start
      viewportRect: Rect.fromLTWH(0, 0, 200, 400),
      axis: Axis.horizontal,
      currentPixels: 0,
      minExtent: 0,
      maxExtent: 100,
    );
    expect(target, isNull);
  });
}
