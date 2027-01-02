import 'package:flutter_test/flutter_test.dart';
import 'package:glass_ui/glass_ui.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('custom activeFill via copyWith survives overlay and lerp', () {
    const pink = Color(0xFF00C48C);
    final custom = GlassPalette.dark.copyWith(activeFill: pink);
    expect(custom.activeFill, pink);
    expect(GlassPalette.dark.activeFill, isNot(pink));
    expect(custom.overlay().activeFill, pink);
    expect(custom.lerp(GlassPalette.light, 0).activeFill, pink);
    expect(GlassPalette.light.activeFill, const Color(0xFFC9A1E5));
    expect(GlassPalette.dark.activeFill, const Color(0xFFC9A1E5));
  });

  testWidgets('segmented selected uses palette activeFill with glow', (
    tester,
  ) async {
    const pink = Color(0xFFFF4D8D);
    final palette = GlassPalette.light.copyWith(activeFill: pink);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(palette),
        builder: (context, child) => GlassScope(
          palette: GlassPalette.of(context),
          child: child ?? const SizedBox.shrink(),
        ),
        home: Material(
          child: Center(
            child: GlassSegmented<int>(
              value: 0,
              items: const [
                (value: 0, icon: Icons.one_k, label: 'One', showLabel: true),
                (value: 1, icon: Icons.two_k, label: 'Two', showLabel: true),
              ],
              onChanged: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final selected = tester
        .renderObjectList<RenderLiquidSurface>(
          find.byElementPredicate((e) => e.renderObject is RenderLiquidSurface),
        )
        .where((s) => s.debugHalo > 0)
        .toSet()
        .single;
    // pink, but see-through
    expect(selected.debugFill.withValues(alpha: 1), pink);
    expect(selected.debugFill.a, lessThan(0.8));
    expect(tester.takeException(), isNull);
  });
}
