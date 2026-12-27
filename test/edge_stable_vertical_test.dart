import 'package:flutter_test/flutter_test.dart';
import 'package:glass_ui/glass_ui.dart';
import 'package:material_ui/material_ui.dart';

// Регрессия вертикального контейнера: после отпускания и доводки гаснут
// ТОЛЬКО обрезанные краями элементы (и полностью вышедшие за край), а
// самый внутренний оставшийся у края растёт в освободившийся слем;
// центральные элементы не трогаются.
void main() {
  testWidgets('vertical settle: edge rows removed, inner row fills, '
      'center untouched', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(GlassPalette.dark),
        builder: (context, child) => GlassScope(
          palette: GlassPalette.of(context),
          child: MagneticPointerHost(child: child ?? const SizedBox.shrink()),
        ),
        home: Material(
          child: Center(
            child: SizedBox(
              width: 200,
              height: 200,
              child: GlassEdgeScroll(
                axis: Axis.vertical,
                content: Column(
                  children: [
                    for (var i = 0; i < 10; i++)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: EdgeMergeClip(
                          radius: 14,
                          child: SizedBox(
                            height: 40,
                            width: 180,
                            child: ColoredBox(
                              color: Colors.teal,
                              child: Center(
                                child: Text(
                                  'row $i',
                                  textDirection: TextDirection.ltr,
                                ),
                              ),
                            ),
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
    await tester.pump();
    await tester.pump();

    // Середина списка: края обрезаны с двух сторон.
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(GlassEdgeScroll)),
    );
    await gesture.moveBy(const Offset(0, -100));
    await tester.pump();
    await gesture.up();
    // Доводка (снап) + стабильное состояние + анимации убирания/заполнения.
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    double scaleX(int i) {
      final tr = find.descendant(
        of: find.byType(EdgeMergeClip).at(i),
        matching: find.byType(Transform),
      );
      if (tr.evaluate().isEmpty) return 1;
      return tester.widget<Transform>(tr.first).transform.storage[0];
    }

    double scaleY(int i) {
      final tr = find.descendant(
        of: find.byType(EdgeMergeClip).at(i),
        matching: find.byType(Transform),
      );
      if (tr.evaluate().isEmpty) return 1;
      return tester.widget<Transform>(tr.first).transform.storage[5];
    }

    // Сжатые больше чем на половину убраны.
    for (final i in [0, 1, 7, 8, 9]) {
      expect(scaleX(i), lessThan(0.01), reason: 'row $i removed');
    }
    // Меньше половины сжатия — не прячем: упёрся в границу и сжат по
    // поперечной оси (в узком вертикальном контейнере — ширине); высота
    // не тронута; центральные элементы не тронуты вовсе.
    for (final i in [2, 3, 4, 5, 6]) {
      expect(scaleY(i), 1.0, reason: 'row $i height untouched');
    }
    expect(scaleX(2), greaterThan(0.5), reason: 'edge row kept ≥ half');
    expect(scaleX(2), lessThan(0.999), reason: 'edge row squeezed');
    for (final i in [3, 4, 5, 6]) {
      expect(scaleX(i), 1.0, reason: 'row $i untouched');
    }
    expect(tester.takeException(), isNull);
  });
}
