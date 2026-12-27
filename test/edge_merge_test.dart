import 'package:flutter_test/flutter_test.dart';
import 'package:glass_ui/glass_ui.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  const viewport = Rect.fromLTWH(0, 0, 300, 400);

  test('fully inside: unchanged rect and base radius', () {
    final eff = computeEdgeMerge(
      itemRect: const Rect.fromLTWH(10, 100, 200, 60),
      viewportRect: viewport,
      axis: Axis.vertical,
      baseRadius: 14,
    );
    expect(eff.rect, const Rect.fromLTWH(10, 100, 200, 60));
    expect(eff.radius, 14);
  });

  test('exiting top: shrinks toward top edge, radius capped by height', () {
    // 30 of 60px above the viewport: frac 0.5, squash in progress.
    final eff = computeEdgeMerge(
      itemRect: const Rect.fromLTWH(10, -30, 200, 60),
      viewportRect: viewport,
      axis: Axis.vertical,
      baseRadius: 14,
    );
    expect(eff.rect.top, 0); // anchored flat at the container edge
    expect(eff.rect.height, lessThan(30)); // visible 30px shrunk further
    expect(eff.rect.height, greaterThan(0));
    expect(eff.radius, lessThanOrEqualTo(eff.rect.height / 2));
    expect(eff.radius, greaterThan(0));
  });

  test('exiting bottom: anchored at bottom edge', () {
    final eff = computeEdgeMerge(
      itemRect: const Rect.fromLTWH(10, 370, 200, 60),
      viewportRect: viewport,
      axis: Axis.vertical,
      baseRadius: 14,
    );
    expect(eff.rect.bottom, 400);
    expect(eff.rect.height, lessThan(30));
  });

  test('approaching top edge from inside: full size until it exits', () {
    // No anticipatory squash: inside items keep their size (and radius)
    // however close to the edge, so the shrink always starts from the
    // normal size.
    final eff = computeEdgeMerge(
      itemRect: const Rect.fromLTWH(10, 10, 200, 60),
      viewportRect: viewport,
      axis: Axis.vertical,
      baseRadius: 14,
    );
    expect(eff.rect, const Rect.fromLTWH(10, 10, 200, 60));
    expect(eff.radius, 14);
  });

  test('flush at edge but fully inside: still full size', () {
    // Item resting against the scroll-start edge (offset 0) must NOT be
    // squashed: the ramp keys on actual exit, so scrolling away starts
    // from full size instead of jumping.
    final eff = computeEdgeMerge(
      itemRect: const Rect.fromLTWH(10, 0, 200, 60),
      viewportRect: viewport,
      axis: Axis.vertical,
      baseRadius: 14,
    );
    expect(eff.rect, const Rect.fromLTWH(10, 0, 200, 60));
    expect(eff.radius, 14);
  });

  test('flush at end edge but fully inside: still full size', () {
    final eff = computeEdgeMerge(
      itemRect: const Rect.fromLTWH(10, 340, 200, 60),
      viewportRect: viewport,
      axis: Axis.vertical,
      baseRadius: 14,
    );
    expect(eff.rect, const Rect.fromLTWH(10, 340, 200, 60));
    expect(eff.radius, 14);
  });

  test('exit ramp is smooth from full size, no jump', () {
    // First pixel out: barely any shrink (continuous with full size).
    final a = computeEdgeMerge(
      itemRect: const Rect.fromLTWH(10, -1, 200, 60),
      viewportRect: viewport,
      axis: Axis.vertical,
      baseRadius: 14,
    );
    // A few pixels out: visible part shrinks, but only slightly.
    final b = computeEdgeMerge(
      itemRect: const Rect.fromLTWH(10, -6, 200, 60),
      viewportRect: viewport,
      axis: Axis.vertical,
      baseRadius: 14,
    );
    // Halfway out: clearly shrinking, still present.
    final c = computeEdgeMerge(
      itemRect: const Rect.fromLTWH(10, -30, 200, 60),
      viewportRect: viewport,
      axis: Axis.vertical,
      baseRadius: 14,
    );
    expect(a.rect.height, greaterThan(58)); // ~59 visible, no extra squash
    expect(b.rect.height, lessThan(56));
    expect(c.rect.height, lessThan(b.rect.height));
    expect(c.rect.height, greaterThan(0));
    // Monotonic ramp: never grows back while exiting further.
    final d = computeEdgeMerge(
      itemRect: const Rect.fromLTWH(10, -50, 200, 60),
      viewportRect: viewport,
      axis: Axis.vertical,
      baseRadius: 14,
    );
    expect(d.rect.height, lessThanOrEqualTo(c.rect.height));
  });

  test('fully out: empty rect', () {
    final eff = computeEdgeMerge(
      itemRect: const Rect.fromLTWH(10, -80, 200, 60),
      viewportRect: viewport,
      axis: Axis.vertical,
      baseRadius: 14,
    );
    expect(eff.rect, Rect.zero);
  });

  test('horizontal exit left: mirrored - anchored at object inner edge', () {
    // 40 of 100px left of the viewport. Mirrored horizontally: the shape
    // stays anchored at its inner (right) side and recedes from the
    // container edge instead of dissolving into it.
    final eff = computeEdgeMerge(
      itemRect: const Rect.fromLTWH(-40, 100, 100, 48),
      viewportRect: viewport,
      axis: Axis.horizontal,
      baseRadius: 20,
    );
    expect(eff.rect.right, 60); // visible.right anchored, gap to edge grows
    expect(eff.rect.left, greaterThan(0));
    expect(eff.rect.width, lessThan(60));
  });

  test('fully inside: center anchor (no squash pivot offset)', () {
    final eff = computeEdgeMerge(
      itemRect: const Rect.fromLTWH(10, 100, 200, 60),
      viewportRect: viewport,
      axis: Axis.vertical,
      baseRadius: 14,
    );
    expect(eff.anchor, Alignment.center);
  });

  test('horizontal exit left: anchor at inner (right) edge', () {
    final eff = computeEdgeMerge(
      itemRect: const Rect.fromLTWH(-40, 100, 100, 48),
      viewportRect: viewport,
      axis: Axis.horizontal,
      baseRadius: 20,
    );
    expect(eff.anchor, const Alignment(1, 0));
  });

  test('vertical exit bottom: anchor at bottom edge', () {
    final eff = computeEdgeMerge(
      itemRect: const Rect.fromLTWH(10, 370, 200, 60),
      viewportRect: viewport,
      axis: Axis.vertical,
      baseRadius: 14,
    );
    expect(eff.anchor, const Alignment(0, 1));
  });

  testWidgets('edge items shrink proportionally, inner items untouched', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(GlassPalette.light),
        home: Material(
          child: Center(
            child: SizedBox(
              width: 80,
              height: 200,
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    for (var i = 0; i < 8; i++)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: EdgeMergeClip(
                          axis: Axis.vertical,
                          radius: 14,
                          child: SizedBox(
                            height: 40,
                            width: 40,
                            child: ColoredBox(color: Colors.blue),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    // Post-frame settle: edge state must apply right after mount, not
    // jump on an unrelated rebuild.
    await tester.pump();
    await tester.pump();

    double outerScale(Finder clip) {
      final t = tester.widget<Transform>(
        find.descendant(of: clip, matching: find.byType(Transform)).first,
      );
      final s = t.transform.storage;
      return s[0];
    }

    final first = find.byType(EdgeMergeClip).first;
    // Items are 44px apart in a 200px viewport: index 2 sits fully
    // inside (far from both edges), index 0+ is at the scroll-start end.
    final middle = find.byType(EdgeMergeClip).at(2);
    // At rest (scroll extent start) the first item is fully visible:
    // no squash transform at all.
    expect(
      find.descendant(of: first, matching: find.byType(Transform)),
      findsNothing,
    );
    expect(
      find.descendant(of: middle, matching: find.byType(Transform)),
      findsNothing,
    );

    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -25));
    await tester.pumpAndSettle();

    // First item now exits the top: whole button (fill + symbol) shrinks
    // proportionally around its top edge — the icon stays centered in
    // the squashed shape instead of being clipped off-center.
    expect(outerScale(first), lessThan(0.9));
    expect(outerScale(first), greaterThan(0.0));
    // A middle item is untouched: no clip, no transform.
    expect(
      find.descendant(of: middle, matching: find.byType(Transform)),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  test('horizontal exit right: mirrored - anchored at object left edge', () {
    final eff = computeEdgeMerge(
      itemRect: const Rect.fromLTWH(260, 100, 100, 48),
      viewportRect: viewport,
      axis: Axis.horizontal,
      baseRadius: 20,
    );
    expect(eff.rect.left, 260);
    expect(eff.rect.right, lessThan(300));
    expect(eff.rect.width, lessThan(40));
    // Past the threshold the button also shrinks in height and vanishes.
    expect(eff.rect.height, lessThan(30));
    expect(eff.rect.center.dy, closeTo(124, 1)); // shrink toward centre
  });
}
