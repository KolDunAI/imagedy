import 'package:flutter_test/flutter_test.dart';
import 'package:glass_ui/glass_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:multiedy/engine/adjustments.dart';
import 'package:multiedy/ui/curves_editor.dart';

final _locked = ValueNotifier<bool>(false);

void main() {
  testWidgets('curve point drags inside a scroll view', (tester) async {
    final curves = CurvesAdjustment.preset('S-Curve');
    var changes = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(GlassPalette.light),
        builder: (context, child) => GlassScope(
          palette: GlassPalette.of(context),
          child: MagneticPointerHost(child: child ?? const SizedBox.shrink()),
        ),
        home: Material(
          child: ValueListenableBuilder<bool>(
            valueListenable: _locked,
            builder: (context, locked, _) => SingleChildScrollView(
              physics: locked ? const NeverScrollableScrollPhysics() : null,
              // Align loosens the scroll view's tight cross-axis so the
              // editor really is 300px wide (SizedBox alone would be
              // stretched to the viewport width by tight constraints).
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 300,
                  child: CurvesEditor(
                    value: curves,
                    onChanged: () => changes++,
                    onDragActiveChanged: (a) => _locked.value = a,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final before = curves.points[2]; // Offset(0.5, 0.5) -> px (150, 85)
    expect(before, const Offset(0.5, 0.5));

    final editorTopLeft = tester.getTopLeft(find.byType(CurvesEditor));
    final center = editorTopLeft + const Offset(150, 85);
    final gesture = await tester.startGesture(center);
    await tester.pump();
    await gesture.moveTo(center + const Offset(0, -40));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    // Let the double-tap recognizer timer and magnetic spring settle.
    await tester.pump(const Duration(milliseconds: 500));

    // The middle point followed the finger (moved up => unit y grew),
    // and the panel did not just scroll instead.
    expect(changes, greaterThan(0));
    expect(curves.points[2].dy, greaterThan(0.6));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a new point lands under the finger at any height', (
    tester,
  ) async {
    final curves = CurvesAdjustment();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(GlassPalette.light),
        home: Material(
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 300,
              height: 200,
              child: CurvesEditor(value: curves, onChanged: () {}),
            ),
          ),
        ),
      ),
    );
    await tester.tapAt(const Offset(75, 50));
    await tester.pump(const Duration(milliseconds: 500));
    expect(curves.points[1].dx, closeTo(0.25, 1e-9));
    expect(curves.points[1].dy, closeTo(0.75, 1e-9));
  });
}
