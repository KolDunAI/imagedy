import 'package:flutter_test/flutter_test.dart';
import 'package:glass_ui/glass_ui.dart' show GlassButton, GlassSlider;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:multiedy/engine/color_grade.dart';
import 'package:multiedy/main.dart';
import 'package:multiedy/state/editor_controller.dart';
import 'package:multiedy/ui/color_swatches.dart';
import 'package:multiedy/ui/controls.dart';
import 'package:multiedy/ui/solo.dart';

Future<EditorController> _boot(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const MultiedyApp(editorOnly: true));
  await _settle(tester);
  return tester.widget<ColorSwatches>(find.byType(ColorSwatches)).controller;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

final _tiles = find.byWidgetPredicate(
  (w) =>
      w.key is ValueKey<String> &&
      (w.key as ValueKey<String>).value.startsWith('layerTile.'),
);

Finder _slider(String label) => find.descendant(
  of: find.byWidgetPredicate((w) => w is LabeledSlider && w.label == label),
  matching: find.byType(GlassSlider),
);

void main() {
  for (final size in const [Size(1400, 900), Size(411, 900)]) {
    final label = size.width > 600 ? 'wide' : 'narrow';
    testWidgets('$label: single colours and tonal ranges', (tester) async {
      final c = await _boot(tester, size);
      final a = c.addAdjustmentLayer().adjustment!;
      await _settle(tester);
      await tester.tap(_tiles.first);
      await _settle(tester);
      await tester.ensureVisible(find.text('Adjustment…'));
      await tester.tap(find.text('Adjustment…'));
      await _settle(tester);

      Future<void> tap(String key) async {
        await tester.ensureVisible(find.byKey(ValueKey(key)));
        await tester.tap(find.byKey(ValueKey(key)));
        await _settle(tester);
      }

      Future<void> drag(String slider) async {
        await tester.ensureVisible(_slider(slider));
        await tester.drag(_slider(slider), const Offset(50, 0));
        await _settle(tester);
      }

      // while a value is dragged the editor is not rebuilt, but the value
      // above the picture follows; the end of the drag reaches everything
      var told = 0;
      void count() => told++;
      await tester.ensureVisible(_slider('Shadows'));
      final finger = await tester.startGesture(
        tester.getCenter(_slider('Shadows')),
      );
      for (var i = 0; i < 5; i++) {
        await finger.moveBy(const Offset(8, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(c.liveEdit, isTrue);
      c.addListener(count);
      final before = a.tone.shadows;
      await finger.moveBy(const Offset(10, 0));
      await tester.pump(const Duration(milliseconds: 16));
      expect(a.tone.shadows, greaterThan(before));
      expect(told, 0);
      expect(
        find.descendant(
          of: find.byType(SoloValue),
          matching: find.text(a.tone.shadows.toStringAsFixed(2)),
        ),
        findsOneWidget,
      );
      await finger.up();
      await _settle(tester);
      expect(told, greaterThan(0));
      expect(c.liveEdit, isFalse);
      c.removeListener(count);

      await drag('Highlights');
      expect(a.tone.shadows, greaterThan(0));
      expect(a.tone.highlights, greaterThan(0));

      await tap('adjustmentTab.colors');
      await tap('colorBand.blue');
      for (final s in ['Hue', 'Saturation', 'Brightness', 'Contrast']) {
        await drag(s);
      }
      final blue = a.colors[ColorBand.blue];
      expect(blue.hue, greaterThan(0));
      expect(blue.saturation, greaterThan(1));
      expect(blue.brightness, greaterThan(0));
      expect(blue.contrast, greaterThan(0));
      expect(a.colors[ColorBand.red].isIdentity, isTrue);
      final reset = find.byWidgetPredicate(
        (w) => w is GlassButton && w.tooltip == 'Reset Blues',
      );
      await tester.ensureVisible(reset);
      await tester.tap(reset);
      await _settle(tester);
      expect(a.colors.isIdentity, isTrue);

      // pick the group in the picture: a grey does not count, a green does
      final image = c.doc.layers.first.image;
      img.fillRect(
        image,
        x1: 0,
        y1: 0,
        x2: image.width,
        y2: image.height,
        color: img.ColorRgba8(60, 170, 60, 255),
      );
      img.fillRect(
        image,
        x1: 0,
        y1: 0,
        x2: image.width,
        y2: image.height ~/ 2,
        color: img.ColorRgba8(128, 128, 128, 255),
      );
      final picker = find.byKey(const ValueKey('colorBandPicker'));
      Offset onScreen(double y) =>
          c.viewOffset +
          Offset(c.doc.width / 2, c.doc.height * y) * c.viewScale;
      await tap('pickColorBand');
      expect(picker, findsOneWidget);
      await tester.tapAt(onScreen(0.2));
      await _settle(tester);
      expect(picker, findsOneWidget);
      await tester.tapAt(onScreen(0.6));
      await _settle(tester);
      expect(picker, findsNothing);
      expect(find.text('Greens'), findsOneWidget);
      await tap('pickColorBand');
      await tester.tap(find.text('Cancel'));
      await _settle(tester);
      expect(picker, findsNothing);
      expect(find.text('Greens'), findsOneWidget);

      await tap('adjustmentTab.grading');
      await tap('toneRange.highlights');
      for (final s in ['Hue', 'Saturation', 'Brightness']) {
        await drag(s);
      }
      final light = a.grading[ToneRange.highlights];
      expect(light.hue, greaterThan(0));
      expect(light.saturation, greaterThan(0));
      expect(light.brightness, greaterThan(0));
      expect(a.grading[ToneRange.shadows].isIdentity, isTrue);
      expect(tester.takeException(), isNull);
    });
  }
}
