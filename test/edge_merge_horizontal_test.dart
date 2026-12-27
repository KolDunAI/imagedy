import 'package:flutter_test/flutter_test.dart';
import 'package:glass_ui/glass_ui.dart';
import 'package:material_ui/material_ui.dart';

// Регресс горизонтального контейнера: иконки (абзац-иконка не считается
// текстом) сжимаются у края при прокрутке и убираются в стабильном
// состоянии; внутренний оставшийся растёт в освободившийся слем.
void main() {
  testWidgets('horizontal: icons squash at edges during drag and get '
      'removed on settle', (tester) async {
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
              height: 60,
              child: GlassEdgeScroll(
                axis: Axis.horizontal,
                content: Row(
                  children: [
                    for (var i = 0; i < 10; i++)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: EdgeMergeClip(
                          axis: Axis.horizontal,
                          radius: 14,
                          child: SizedBox(
                            height: 48,
                            width: 48,
                            child: Center(
                              child: Icon(
                                Icons.brush,
                                size: 20,
                                color: Colors.white,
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

    double scaleX(int i) {
      final tr = find.descendant(
        of: find.byType(EdgeMergeClip).at(i),
        matching: find.byType(Transform),
      );
      if (tr.evaluate().isEmpty) return 1;
      return tester.widget<Transform>(tr.first).transform.storage[0];
    }

    // Драг без отпускания: нестабильное состояние — крайняя видимая
    // иконка сжата (не гаснута полностью и не убрана).
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(GlassEdgeScroll)),
    );
    await gesture.moveBy(const Offset(-60, 0));
    await tester.pump(const Duration(milliseconds: 50));
    final squashed = [for (var i = 0; i < 10; i++) scaleX(i)];
    expect(
      squashed.any((s) => s < 0.95 && s > 0.05),
      isTrue,
      reason: 'edge icons squash during drag: $squashed',
    );
    // Кнопка, скользящая по левому краю (индекс 1), сжата, но не убрана.
    expect(squashed[1], greaterThan(0.3), reason: 'not removed yet');

    // Отпускание: доводка + стабильное состояние.
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    final after = [for (var i = 0; i < 10; i++) scaleX(i)];
    // После отпускания ничего «на полпрозрачности»: элементы либо
    // обычны/спасены (сплющивание < половины не прячем), либо убраны
    // только если не влезли даже после закрытия промежутков.
    expect(
      after.every((s) => s < 0.05 || s > 0.5),
      isTrue,
      reason: 'no sub-half squashed elements: $after',
    );
    expect(tester.takeException(), isNull);
  });
}
