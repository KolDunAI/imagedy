import 'dart:ui' show PointerDeviceKind;

import 'package:flutter_test/flutter_test.dart';
import 'package:glass_ui/glass_ui.dart'
    show GlassCard, GlassSlider, StretchDock;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:multiedy/ui/app_icons.dart';
import 'package:multiedy/engine/compositor.dart';
import 'package:multiedy/engine/preview.dart';
import 'package:multiedy/main.dart';
import 'package:multiedy/model/document.dart';
import 'package:multiedy/state/editor_controller.dart';
import 'package:multiedy/ui/color_swatches.dart';
import 'package:multiedy/ui/composite_feed.dart';
import 'package:multiedy/ui/controls.dart';
import 'package:multiedy/ui/curves_editor.dart';
import 'package:multiedy/ui/layer_dock.dart';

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
final _options = find.byKey(const ValueKey('addLayerOptions'));
final _addButton = find.byKey(const ValueKey('addLayerButton'));
final _solo = find.byKey(const ValueKey('soloControl'));
final _soloValue = find.byKey(const ValueKey('soloValue'));

/// While a control is dragged no panel covers the picture: the only glass
/// is the small piece with the current value.
void _expectBareSolo(WidgetTester tester, String value) {
  expect(
    find.descendant(of: _solo, matching: find.byType(GlassCard)),
    findsOneWidget,
  );
  final size = tester.getSize(_soloValue);
  expect(size.width, lessThan(110));
  expect(size.height, lessThan(40));
  expect(
    find.descendant(of: _soloValue, matching: find.text(value)),
    findsOneWidget,
  );
}

Finder _slider(String label) => find.descendant(
  of: find.byWidgetPredicate((w) => w is LabeledSlider && w.label == label),
  matching: find.byType(GlassSlider),
);

/// Opacity of the menu around [inside].
double _menuOpacity(WidgetTester tester, Finder inside) => tester
    .widget<AnimatedOpacity>(
      find
          .ancestor(
            of: inside,
            matching: find.byKey(const ValueKey('soloFade')),
          )
          .first,
    )
    .opacity;

PhotoDocument _doc(int size) => PhotoDocument(
  width: size,
  height: size,
  layers: [
    PhotoLayer(
      id: 'a',
      name: 'a',
      image: img.Image(width: size, height: size, numChannels: 4)
        ..clear(img.ColorRgba8(100, 100, 100, 255)),
    ),
    PhotoLayer.adjustmentLayer(),
  ],
);

void main() {
  for (final size in const [Size(1400, 900), Size(411, 900)]) {
    final label = size.width < 600 ? 'narrow' : 'wide';

    testWidgets('$label: opacity is dragged alone on screen and can be typed', (
      tester,
    ) async {
      final c = await _boot(tester, size);
      await tester.tap(_tiles.last);
      await _settle(tester);
      final layer = c.activeLayer!;
      final slider = _slider('Opacity');
      final rect = tester.getRect(slider);
      expect(rect.width, greaterThan(270));
      expect(rect.left, greaterThan(0));

      final drag = await tester.startGesture(rect.center);
      for (var i = 0; i < 4; i++) {
        await drag.moveBy(const Offset(-15, 0));
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(layer.opacity, inInclusiveRange(0.2, 0.45));
      expect(_menuOpacity(tester, _addButton), 0);
      expect(_solo, findsOneWidget);
      _expectBareSolo(tester, '${(layer.opacity * 100).round()}%');
      expect(
        find.descendant(of: _solo, matching: find.text('Opacity')),
        findsNothing,
      );
      // the slider shown alone is exactly over the one being dragged
      expect(
        tester.getRect(
          find.descendant(of: _solo, matching: find.byType(GlassSlider)).last,
        ),
        rect,
      );
      expect(c.liveEdit, isTrue);
      await drag.up();
      await _settle(tester);
      expect(_menuOpacity(tester, _addButton), 1);
      expect(_solo, findsNothing);
      expect(c.liveEdit, isFalse);

      final value = find.byKey(const ValueKey('value.Opacity'));
      await tester.tap(value);
      await tester.pump();
      await tester.enterText(
        find.descendant(of: value, matching: find.byType(TextField)),
        '37',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _settle(tester);
      expect(layer.opacity, closeTo(0.37, 1e-9));
      expect(find.text('37%'), findsOneWidget);
      // too much is limited, a tap elsewhere applies it, words are ignored
      for (final (typed, result) in [('250', 1.0), ('abc', 1.0)]) {
        await tester.tap(value);
        await tester.pump();
        await tester.enterText(
          find.descendant(of: value, matching: find.byType(TextField)),
          typed,
        );
        await tester.tap(find.text('Opacity'));
        await _settle(tester);
        expect(layer.opacity, result);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('$label: adjustment changes apply without a button', (
      tester,
    ) async {
      final c = await _boot(tester, size);
      final layer = c.addAdjustmentLayer();
      await _settle(tester);
      await tester.tap(_tiles.first);
      await _settle(tester);
      await tester.ensureVisible(find.text('Adjustment…'));
      await tester.tap(find.text('Adjustment…'));
      await _settle(tester);

      // the layer's own controls do not cover the picture meanwhile
      expect(find.byKey(const ValueKey('layerControls')), findsNothing);
      final revision = c.revision;
      final drag = await tester.startGesture(
        tester.getCenter(_slider('Brightness')),
      );
      for (var i = 0; i < 3; i++) {
        await drag.moveBy(const Offset(15, 0));
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(layer.adjustment!.tone.brightness, greaterThan(0.1));
      expect(c.revision, greaterThan(revision));
      // the dialog shows the new value, and only the slider is visible
      expect(
        tester.widget<GlassSlider>(_slider('Brightness').first).value,
        layer.adjustment!.tone.brightness,
      );
      expect(_menuOpacity(tester, find.text('Done')), 0);
      expect(_solo, findsOneWidget);
      _expectBareSolo(
        tester,
        layer.adjustment!.tone.brightness.toStringAsFixed(2),
      );
      await drag.up();
      await _settle(tester);
      expect(_menuOpacity(tester, find.text('Done')), 1);

      await tester.tap(find.text('Curves'));
      await _settle(tester);
      final curve = await tester.startGesture(
        tester.getCenter(find.byType(CurvesEditor)),
      );
      await tester.pump();
      expect(_solo, findsNothing); // a tap only adds a point
      for (var i = 0; i < 3; i++) {
        await curve.moveBy(const Offset(0, -12));
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(layer.adjustment!.curvesIdentity, isFalse);
      expect(_menuOpacity(tester, find.text('Done')), 0);
      expect(_solo, findsOneWidget);
      final point = layer.adjustment!.curves.points[1];
      _expectBareSolo(
        tester,
        '${(point.dx * 255).round()} → ${(point.dy * 255).round()}',
      );
      // above the finger, and on the screen
      final shown = tester.getRect(_soloValue);
      final finger = tester.getCenter(find.byType(CurvesEditor)).dy - 36;
      expect(shown.bottom, lessThan(finger - 20));
      expect(shown.top, greaterThan(0));
      await curve.up();
      await _settle(tester);
      expect(_menuOpacity(tester, find.text('Done')), 1);
      expect(_solo, findsNothing);
      await tester.tap(find.text('Done'));
      await _settle(tester);
      expect(find.byKey(const ValueKey('layerControls')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$label: one add button, a tap pins its options', (
      tester,
    ) async {
      final c = await _boot(tester, size);
      expect(_options, findsNothing);
      await tester.tap(_addButton);
      await _settle(tester);
      final rect = tester.getRect(_options);
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(tester.getRect(_addButton).left));
      final count = c.doc.layers.length;
      await tester.tap(
        find.descendant(of: _options, matching: find.byIcon(AppIcons.groupAdd)),
      );
      await _settle(tester);
      expect(c.doc.layers.length, count + 1);
      expect(_options, findsOneWidget); // still pinned
      await tester.tap(_addButton);
      await _settle(tester);
      expect(_options, findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('the add options follow the mouse', (tester) async {
    await _boot(tester, const Size(1400, 900));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(600, 500));
    await mouse.moveTo(tester.getCenter(_addButton));
    await _settle(tester);
    expect(_options, findsOneWidget);
    await mouse.moveTo(tester.getCenter(_options));
    await _settle(tester);
    expect(_options, findsOneWidget);
    await mouse.moveTo(const Offset(600, 500));
    await _settle(tester);
    expect(_options, findsNothing);
    await mouse.removePointer();
  });

  testWidgets('the layers use the height down to the edge', (tester) async {
    final c = await _boot(tester, const Size(1400, 900));
    for (var i = 0; i < 25; i++) {
      c.addBlankLayer();
    }
    await _settle(tester);
    final list = find.descendant(
      of: find.descendant(
        of: find.byType(LayerDock),
        matching: find.byType(StretchDock),
      ),
      matching: find.byType(SingleChildScrollView),
    );
    expect(tester.getRect(list).bottom, greaterThan(885));
  });

  test('a reduced picture has the same colours', () {
    final doc = _doc(9);
    doc.layers.last.adjustment!.tone.brightness = 0.3;
    final full = compositeDocument(doc);
    final small = PreviewCompositor().render(doc, 2);
    expect((small.width, small.height), (5, 5));
    expect(small.getPixel(4, 4).r, full.getPixel(8, 8).r);
    expect(small.getPixel(4, 4).r, greaterThan(100));
  });

  testWidgets('pictures keep coming while the value changes, the last one is '
      'full size', (tester) async {
    await tester.runAsync(() async {
      final doc = _doc(700);
      final tone = doc.layers.last.adjustment!.tone;
      final feed = CompositeFeed();
      var shown = 0;
      feed.addListener(() => shown++);
      var revision = 0;
      // a change every 4 ms: faster than a picture can be made
      for (var i = 0; i < 100; i++) {
        tone.brightness = i / 200;
        feed.sync(doc, ++revision, live: true);
        await Future<void>.delayed(const Duration(milliseconds: 4));
      }
      expect(shown, greaterThan(2));
      feed.addListener(() => feed.sync(doc, revision));
      feed.sync(doc, revision);
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(feed.image!.width, 700);
      feed.dispose();
    });
  });
}
