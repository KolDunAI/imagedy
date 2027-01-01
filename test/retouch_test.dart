import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size;

import 'package:flutter/gestures.dart'
    show PointerDeviceKind, PointerHoverEvent, kPrimaryStylusButton;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart' show ValueKey;
import 'package:multiedy/ui/app_icons.dart';
import 'package:multiedy/engine/paint_ops.dart';
import 'package:multiedy/engine/retouch.dart';
import 'package:multiedy/engine/selection.dart';
import 'package:multiedy/main.dart';
import 'package:multiedy/model/document.dart';
import 'package:multiedy/state/brush_prefs.dart';
import 'package:multiedy/state/editor_controller.dart';
import 'package:multiedy/ui/color_swatches.dart';
import 'package:shared_preferences/shared_preferences.dart';

img.Image _noise(int w, int h, {bool softEdge = false}) {
  final random = math.Random(3);
  final m = img.Image(width: w, height: h, numChannels: 4);
  for (final p in m) {
    p.setRgba(
      random.nextInt(256),
      (p.x * 4 + random.nextInt(30)).clamp(0, 255),
      random.nextBool() ? 0 : 255,
      softEdge ? (p.x * 8).clamp(0, 255) : 255,
    );
  }
  return m;
}

EditorController _controller(img.Image image) => EditorController(
  initial: PhotoDocument(
    width: image.width,
    height: image.height,
    title: 't',
    layers: [PhotoLayer(id: 'photo', name: 'Photo', image: image)],
  ),
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    BrushPrefs.instance
      ..pressureSize = true
      ..pressureOpacity = true
      ..tiltWidth = false
      ..penOnly = false
      ..aboveFinger = false;
  });

  group('frequency separation', () {
    test(
      'tone and texture together are the original, pixel by pixel',
      () async {
        final c = _controller(_noise(48, 40, softEdge: true));
        addTearDown(c.dispose);
        final before = compositeDocument(c.doc);
        final group = await c.separateActiveLayer(6);
        expect([for (final l in group!.children!) l.name], ['Tone', 'Texture']);
        expect(c.activeLayer!.name, 'Tone');
        expect(c.doc.layerById('photo')!.visible, isFalse);
        final after = compositeDocument(c.doc);
        for (final p in before) {
          final q = pixelAt(after, p.x, p.y);
          expect(q.a, p.a);
          if (p.a < 8) continue; // colour of almost clear pixels is rounded
          expect((q.r - p.r).abs(), lessThanOrEqualTo(1), reason: '$p $q');
          expect((q.g - p.g).abs(), lessThanOrEqualTo(1));
          expect((q.b - p.b).abs(), lessThanOrEqualTo(1));
        }
        c.undo();
        expect(c.doc.layers.single.visible, isTrue);
      },
    );

    test('keeps opacity and mask of the layer', () async {
      final c = _controller(_noise(30, 30));
      addTearDown(c.dispose);
      c.activeLayer!.opacity = 0.5;
      c.setSelection(
        SelectionMask.rectangle(30, 30, const Rect.fromLTWH(0, 0, 15, 30)),
      );
      c.addLayerMask(c.activeLayer!, fromSelection: true);
      final before = compositeDocument(c.doc);
      await c.separateActiveLayer(4);
      final after = compositeDocument(c.doc);
      for (final (x, y) in [(3, 3), (10, 20), (20, 10)]) {
        final a = pixelAt(before, x, y), b = pixelAt(after, x, y);
        expect((a.r - b.r).abs(), lessThanOrEqualTo(1));
        expect((a.a - b.a).abs(), lessThanOrEqualTo(1));
      }
    });
  });

  group('clone stamp', () {
    test('copies from the shifted place, evenly, inside the selection', () {
      final source = _noise(60, 40);
      final target = img.Image.from(source);
      cloneStroke(
        target,
        source,
        const [Offset(40, 20), Offset(46, 20), Offset(40, 20)],
        delta: const Offset(30, 0),
        radius: 6,
        hardness: 0.9,
        opacity: 0.5,
        mask: SelectionMask.rectangle(
          60,
          40,
          const Rect.fromLTWH(0, 0, 60, 21),
        ),
      );
      final want = (pixelAt(source, 12, 20).r + pixelAt(source, 42, 20).r) / 2;
      expect(pixelAt(target, 42, 20).r, closeTo(want, 1.5));
      expect(pixelAt(target, 42, 23), pixelAt(source, 42, 23));
      expect(pixelAt(target, 20, 20), pixelAt(source, 20, 20));
    });

    test('nothing happens where the sample leaves the picture', () {
      final source = _noise(30, 30);
      final target = img.Image.from(source);
      cloneStroke(
        target,
        source,
        const [Offset(5, 5)],
        delta: const Offset(20, 0),
        radius: 4,
        hardness: 1,
        opacity: 1,
      );
      expect(target.getBytes(), source.getBytes());
    });

    test('aligned sample keeps its distance between strokes', () {
      final c = _controller(_noise(60, 40));
      addTearDown(c.dispose);
      c.setStampSource(const Offset(10, 10));
      expect(c.commitCloneStroke(const [Offset(30, 10)], const []), isTrue);
      expect(c.stampDeltaAt(const Offset(50, 30)), const Offset(20, 0));
      c.setStampAligned(false);
      expect(c.stampDeltaAt(const Offset(50, 30)), const Offset(40, 20));
    });
  });

  group('on the canvas', () {
    Future<EditorController> boot(WidgetTester tester) async {
      tester.view.physicalSize = const Size(412, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const MultiedyApp(editorOnly: true));
      await _settle(tester);
      return tester
          .widget<ColorSwatches>(find.byType(ColorSwatches))
          .controller;
    }

    Offset at(EditorController c, Offset doc) =>
        doc * c.viewScale + c.viewOffset;
    Offset middle(EditorController c) =>
        Offset(c.doc.width / 2, c.doc.height / 2);

    testWidgets('one finger moves the picture without a tool', (tester) async {
      final c = await boot(tester);
      c.cancelTool();
      await _settle(tester);
      final before = c.viewOffset;
      final g = await tester.startGesture(at(c, middle(c)));
      await g.moveBy(const Offset(30, 40));
      await g.up();
      expect(c.viewOffset - before, const Offset(30, 40));
    });

    test('a lift saved by 1.0.0+13 is ignored, a chosen one is kept', () async {
      SharedPreferences.setMockInitialValues({
        'multiedy.brush.aboveFinger': true,
      });
      await BrushPrefs.instance.load();
      expect(BrushPrefs.instance.aboveFinger, isFalse);
      BrushPrefs.instance.aboveFinger = true;
      await BrushPrefs.instance.save();
      BrushPrefs.instance.aboveFinger = false;
      await BrushPrefs.instance.load();
      expect(BrushPrefs.instance.aboveFinger, isTrue);
    });

    testWidgets('the stamp samples and paints exactly under the finger', (
      tester,
    ) async {
      final c = await boot(tester);
      c.setTool(ToolType.cloneStamp);
      await _settle(tester);
      final layer = c.addBlankLayer();
      final from = middle(c) + const Offset(-60, -40);
      stampDab(
        layer.image,
        from,
        radius: 60,
        hardness: 1,
        color: (r: 255, g: 0, b: 0, a: 255),
        opacity: 1,
      );
      c.brushSize = 16;
      c.brushHardness = 1;
      // zoomed and moved, so a wrong transform would show
      c.viewScale *= 1.7;
      c.viewOffset += const Offset(-90, -130);
      await _settle(tester);
      await tester.tapAt(at(c, from));
      await _settle(tester);
      expect((c.stampSource! - from).distance, lessThan(0.01));
      final a = middle(c) + const Offset(60, 40);
      final b = a + const Offset(30, 0);
      final g = await tester.startGesture(at(c, a));
      for (var i = 1; i <= 6; i++) {
        await g.moveTo(at(c, Offset.lerp(a, b, i / 6)!));
      }
      await g.up();
      await _settle(tester);
      // the painted patch: exactly the stroke, in all four directions
      var x0 = 1 << 30, y0 = 1 << 30, x1 = -1, y1 = -1;
      for (final p in c.activeLayer!.image) {
        if (p.a < 128 || (Offset(p.x + .5, p.y + .5) - from).distance < 62) {
          continue;
        }
        x0 = math.min(x0, p.x);
        x1 = math.max(x1, p.x + 1);
        y0 = math.min(y0, p.y);
        y1 = math.max(y1, p.y + 1);
      }
      expect(x0, closeTo(a.dx - 8, 1.5));
      expect(x1, closeTo(b.dx + 8, 1.5));
      expect(y0, closeTo(a.dy - 8, 1.5));
      expect(y1, closeTo(a.dy + 8, 1.5));
    });

    testWidgets('stamp by finger with the brush above it: sample, paint', (
      tester,
    ) async {
      BrushPrefs.instance.aboveFinger = true;
      final c = await boot(tester);
      c.setTool(ToolType.cloneStamp);
      await _settle(tester);
      final layer = c.addBlankLayer();
      stampDab(
        layer.image,
        middle(c),
        radius: 30,
        hardness: 1,
        color: (r: 255, g: 0, b: 0, a: 255),
        opacity: 1,
      );
      c.brushSize = 20;
      c.brushHardness = 1;
      await _settle(tester);
      expect(c.stampNeedsSample, isTrue);
      // the brush floats above the finger
      final lift = Offset(0, math.max(56, 10 * c.viewScale + 36));
      await tester.tapAt(at(c, middle(c)) + lift);
      await _settle(tester);
      expect((c.stampSource! - middle(c)).distance, lessThan(0.01));
      final spot = middle(c) + const Offset(100, 0);
      await tester.tapAt(at(c, spot) + lift);
      await _settle(tester);
      expect(pixelAt(c.activeLayer!.image, spot.dx.round(), spot.dy.round()), (
        r: 255,
        g: 0,
        b: 0,
        a: 255,
      ));
      expect(tester.takeException(), isNull);
      await tester.tap(find.byIcon(AppIcons.stampSample).first);
      await _settle(tester);
      expect(c.stampNeedsSample, isTrue);
    });

    testWidgets('the palm neither paints nor zooms next to the pen', (
      tester,
    ) async {
      final c = await boot(tester);
      c.setTool(ToolType.brush);
      await _settle(tester);
      final layer = c.addBlankLayer();
      final scale = c.viewScale;
      final centre = at(c, middle(c));
      final palm = await tester.startGesture(centre + const Offset(60, 60));
      final pen = await tester.startGesture(
        centre,
        kind: PointerDeviceKind.stylus,
      );
      final palm2 = await tester.startGesture(centre + const Offset(60, 90));
      await palm.moveBy(const Offset(10, 10));
      await pen.moveBy(const Offset(-40, 0));
      await pen.up();
      await palm.up();
      await palm2.up();
      await _settle(tester);
      expect(c.viewScale, scale);
      final x = middle(c).dx.round(), y = middle(c).dy.round();
      expect(pixelAt(layer.image, x - 10, y).a, greaterThan(0));
      expect(
        pixelAt(
          layer.image,
          x + (60 / scale).round(),
          y + (60 / scale).round(),
        ).a,
        0,
      );
    });

    testWidgets('fingers paint again after the pen was near', (tester) async {
      final c = await boot(tester);
      c.setTool(ToolType.brush);
      await _settle(tester);
      final layer = c.addBlankLayer();
      final centre = at(c, middle(c));
      await tester.sendEventToBinding(
        PointerHoverEvent(position: centre, kind: PointerDeviceKind.stylus),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 600)),
      );
      await tester.tapAt(centre);
      await _settle(tester);
      final p = middle(c);
      expect(
        pixelAt(layer.image, p.dx.round(), p.dy.round()).a,
        greaterThan(0),
      );
    });

    testWidgets('pen button takes the sample, only the pen paints', (
      tester,
    ) async {
      final c = await boot(tester);
      c.setTool(ToolType.cloneStamp);
      await _settle(tester);
      final pen = await tester.startGesture(
        at(c, middle(c)),
        kind: PointerDeviceKind.stylus,
        buttons: kPrimaryStylusButton,
      );
      await pen.up();
      expect((c.stampSource! - middle(c)).distance, lessThan(0.01));
      c.setBrushPrefs((b) => b.penOnly = true);
      final before = c.viewOffset;
      final finger = await tester.startGesture(at(c, middle(c)));
      await finger.moveBy(const Offset(25, 0));
      await finger.up();
      expect(c.viewOffset.dx - before.dx, 25);
      await _settle(tester);
    });

    testWidgets('brush settings and separation dialog fit a phone', (
      tester,
    ) async {
      final c = await boot(tester);
      c.setTool(ToolType.cloneStamp);
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('toolSettingsToggle')));
      await _settle(tester);
      final toggle = find.byKey(const ValueKey('penOnly'));
      await tester.ensureVisible(toggle);
      await _settle(tester);
      await tester.tap(toggle);
      expect(BrushPrefs.instance.penOnly, isTrue);
      await _settle(tester);
      final menu = find.byKey(const ValueKey('menu.Image'));
      await tester.ensureVisible(menu);
      await _settle(tester);
      await tester.tap(menu);
      await _settle(tester);
      await tester.tap(find.text('Frequency separation…').last);
      await _settle(tester);
      expect(find.byKey(const ValueKey('filterPreview')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
