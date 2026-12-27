import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:glass_ui/glass_ui.dart';

void main() {
  testWidgets('GlassSlider drag and tap set value', (tester) async {
    var value = 50.0;
    await tester.pumpWidget(
      MaterialApp(
        home: GlassScope(
          palette: GlassPalette.light,
          child: Material(
            child: Center(
              child: SizedBox(
                width: 300,
                child: StatefulBuilder(
                  builder: (context, setLocal) => GlassSlider(
                    value: value,
                    min: 0,
                    max: 100,
                    onChanged: (v) => setLocal(() => value = v),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final center = tester.getCenter(find.byType(GlassSlider));
    // Tap near the right end jumps close to max.
    await tester.tapAt(center + const Offset(110, 0));
    await tester.pump();
    expect(value, greaterThan(85));

    // Drag leftwards decreases the value.
    final before = value;
    await tester.drag(find.byType(GlassSlider), const Offset(-60, 0));
    await tester.pump();
    expect(value, lessThan(before));
    expect(tester.takeException(), isNull);
  });
}
