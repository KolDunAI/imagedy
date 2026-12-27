import 'package:flutter_test/flutter_test.dart';
import 'package:glass_ui/glass_ui.dart';
import 'package:material_ui/material_ui.dart';

class _Harness extends StatefulWidget {
  const _Harness();
  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  int tool = 0;
  void pick(int i) => setState(() => tool = i);

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < 4; i++) ...[
            if (i > 0) const SizedBox(width: 3),
            GlassButton(
              icon: Icons.brush,
              tooltip: 'T$i',
              flat: true,
              active: tool == i,
              onPressed: () => pick(i),
            ),
          ],
        ],
      ),
    );
  }
}

/// Альфа внешнего свечения первой кнопки (первая тень в списке).
double _glowAlpha(WidgetTester tester, int index) {
  final boxes = find.descendant(
    of: find.byType(GlassButton).at(index),
    matching: find.byType(DecoratedBox),
  );
  for (final e in tester.widgetList<DecoratedBox>(boxes)) {
    final d = e.decoration;
    if (d is BoxDecoration && d.boxShadow != null && d.boxShadow!.isNotEmpty) {
      return d.boxShadow!.first.color.a;
    }
  }
  return 0;
}

void main() {
  testWidgets('deselection glow fades smoothly, no single-frame pop', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(GlassPalette.dark),
        builder: (context, child) => GlassScope(
          palette: GlassPalette.of(context),
          child: MagneticPointerHost(child: child ?? const SizedBox.shrink()),
        ),
        home: const Material(child: _Harness()),
      ),
    );
    await tester.pump(const Duration(seconds: 1));

    expect(_glowAlpha(tester, 0), 0.55, reason: 'active glow baseline');

    final alphas = <double>[];
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(GlassButton).at(1)),
    );
    for (var f = 0; f < 30; f++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (f == 8) await gesture.up();
      alphas.add(_glowAlpha(tester, 0));
    }
    await tester.pump(const Duration(seconds: 1));
    expect(_glowAlpha(tester, 0), 0, reason: 'glow fully gone after settle');

    // Fade must pass through intermediate values (a real animation, not
    // a cut): BoxShadow.scale keeps color alpha, so a list-based shadow
    // swap popped 0.55 -> 0 in one frame (the visible "blink" on tool
    // switch). Require a smooth ramp: every step loses at most a third
    // of the previous alpha and several mid-fade frames exist.
    var prev = alphas.first;
    var midFrames = 0;
    for (final a in alphas) {
      expect(prev - a, lessThanOrEqualTo(0.35), reason: 'pop in fade ramp');
      if (a > 0.1 && a < 0.5) midFrames++;
      prev = a;
    }
    expect(midFrames, greaterThanOrEqualTo(3));
    expect(tester.takeException(), isNull);
  });
}
