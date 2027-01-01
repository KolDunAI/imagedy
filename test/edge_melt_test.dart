import 'package:flutter_test/flutter_test.dart';
import 'package:glass_ui/glass_ui.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  late ScrollController scroll;
  late List<int> taps;

  Future<void> pump(WidgetTester t, {required bool labels}) async {
    scroll = ScrollController();
    taps = [];
    addTearDown(scroll.dispose);
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(GlassPalette.light),
        builder: (context, child) =>
            GlassScope(palette: GlassPalette.light, child: child!),
        home: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 400,
            height: 58,
            child: Material(
              child: ListView.builder(
                controller: scroll,
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                itemCount: 20,
                itemBuilder: (_, i) => EdgeMelt(
                  viewportExtent: 400,
                  minWidth: labels ? 66 : 44,
                  color: const Color(0xFFFFFFFF),
                  child: GlassButton(
                    key: ValueKey(i),
                    icon: Icons.add,
                    tooltip: 'b$i',
                    label: labels ? 'Button $i' : null,
                    labelOverflow: TextOverflow.fade,
                    small: true,
                    onPressed: () => taps.add(i),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Rect rect(WidgetTester t, int i) => t.getRect(find.byKey(ValueKey(i)));

  testWidgets('a button crossing an edge gets narrower, not cut', (t) async {
    await pump(t, labels: true);
    final full = rect(t, 0).width;
    final second = rect(t, 1).left;
    scroll.jumpTo(40);
    await t.pump();
    expect(rect(t, 0).left, 6);
    expect(rect(t, 0).right, closeTo(8 + full - 40, 0.01));
    // the neighbours scroll as usual
    expect(rect(t, 1).left, closeTo(second - 40, 0.01));
    // every position of the list: nothing sticks out, no overflow errors
    for (var x = 0.0; x < 400; x += 7) {
      scroll.jumpTo(x);
      await t.pump();
      await t.pumpAndSettle();
      for (final e in find.byType(GlassButton).evaluate()) {
        final r = t.getRect(find.byWidget(e.widget));
        // melted into the wall: not painted
        final seen = r.right.clamp(6, 394) - r.left.clamp(6, 394);
        if (seen < 62) continue;
        expect(r.left, greaterThanOrEqualTo(1.9), reason: 'scroll $x');
        expect(r.right, lessThanOrEqualTo(398.1), reason: 'scroll $x');
      }
    }
    expect(t.takeException(), isNull);
  });

  testWidgets('without room for the icon it melts into the wall and comes '
      'back', (t) async {
    await pump(t, labels: false);
    scroll.jumpTo(30);
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    final half = rect(t, 0).width;
    expect(half, lessThan(48));
    expect(half, greaterThan(0));
    await t.pumpAndSettle();
    await t.tapAt(const Offset(10, 29));
    expect(taps, isEmpty);
    // scrolling to a melted button leads to its real place
    final far = find.byKey(const ValueKey(9), skipOffstage: false);
    await t.ensureVisible(far);
    await t.pumpAndSettle();
    expect(scroll.offset, closeTo(8 + 9 * 48, 1));
    scroll.jumpTo(0);
    await t.pumpAndSettle();
    expect(rect(t, 0).width, greaterThanOrEqualTo(48));
    await t.tapAt(const Offset(32, 29));
    expect(taps, [0]);
  });
}
