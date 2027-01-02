import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:glass_ui/glass_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:multiedy/main.dart';
import 'package:multiedy/state/editor_controller.dart';

/// Lenses exist only on Impeller: flutter test --enable-impeller.
void main() {
  testWidgets(
    'the glass of the editor takes one snapshot of the canvas',
    (t) async {
      t.view.physicalSize = const Size(1080, 2340);
      t.view.devicePixelRatio = 2.8125;
      addTearDown(t.view.reset);
      await t.runAsync(LiquidGlassShader.initialize);
      await t.pumpWidget(const MultiedyApp(editorOnly: true));
      for (var i = 0; i < 12; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(RenderLiquidSurface.debugSnapshots, 1);
    },
    skip: !ui.ImageFilter.isShaderFilterSupported,
  );

  test('pan and zoom do not notify the listeners of the editor', () {
    final c = EditorController();
    addTearDown(c.dispose);
    var editor = 0, canvas = 0;
    c
      ..addListener(() => editor++)
      ..view.addListener(() => canvas++);
    c
      ..viewOffset += const Offset(5, 5)
      ..pingView();
    expect((editor, canvas), (0, 1));
  });
}
