import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glass_ui/glass_ui.dart' show GlassButton, LiquidSurface;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:multiedy/main.dart';
import 'package:multiedy/model/document.dart';
import 'package:multiedy/state/editor_controller.dart';
import 'package:multiedy/ui/color_swatches.dart';
import 'package:multiedy/ui/layer_dock.dart' show ThumbPainter;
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

Finder _tile(PhotoLayer l) => find.byKey(ValueKey('layerTile.${l.id}'));
Finder _name(PhotoLayer l) => find.byKey(ValueKey('layerName.${l.id}'));

/// A button of the layer dock: the tools panel has some of the same commands.
Finder _tip(String s) => find.descendant(
  of: find.byType(LayerDock),
  matching: find.byWidgetPredicate((w) => w is GlassButton && w.tooltip == s),
);
final _controls = find.byKey(const ValueKey('layerControls'));
final _field = find.byKey(const ValueKey('layerNameField'));

/// The picture at the right end of the row.
Offset _thumb(WidgetTester tester, PhotoLayer l) =>
    tester.getRect(_tile(l)).centerRight - const Offset(24, 0);

Future<void> _open(WidgetTester tester, PhotoLayer l) async {
  await tester.tapAt(_thumb(tester, l));
  await _settle(tester);
  expect(_controls, findsOneWidget);
}

Future<void> _doubleTap(WidgetTester tester, Offset at) async {
  await tester.tapAt(at);
  await tester.pump(const Duration(milliseconds: 100));
  await tester.tapAt(at);
  await _settle(tester);
}

List<String> _names(List<PhotoLayer> l) => [for (final x in l) x.name];

/// Background, A, B, C (bottom to top).
Future<EditorController> _stack(WidgetTester tester, Size size) async {
  final c = await _boot(tester, size);
  c.doc.layers.single.name = 'Bg';
  for (final n in ['A', 'B', 'C']) {
    c.addBlankLayer();
    c.renameLayer(c.activeLayerId, n);
  }
  await _settle(tester);
  return c;
}

Future<TestGesture> _lift(
  WidgetTester tester,
  PhotoLayer l, {
  PointerDeviceKind kind = PointerDeviceKind.touch,
}) async {
  final g = await tester.startGesture(_thumb(tester, l), kind: kind);
  if (kind == PointerDeviceKind.touch) {
    await tester.pump(const Duration(milliseconds: 500));
  }
  await g.moveBy(const Offset(0, 10));
  await tester.pump();
  await g.moveBy(const Offset(0, 2));
  await tester.pump();
  return g;
}

Future<void> _drop(WidgetTester tester, TestGesture g, Offset at) async {
  await g.moveTo(at);
  await tester.pump();
  await g.up();
  await _settle(tester);
}

void main() {
  const sizes = {
    'phone': Size(360, 800),
    'large phone': Size(440, 960),
    'wide': Size(1400, 900),
  };
  for (final MapEntry(key: label, value: size) in sizes.entries) {
    testWidgets('$label: commands fill the row, the rest goes below', (
      tester,
    ) async {
      final c = await _stack(tester, size);
      final l = c.doc.layers[2]..name = 'Layer 5';
      await _open(tester, l);
      final row = tester.getRect(_tile(l));
      final panel = tester.getRect(_controls);
      final name = tester.getRect(_name(l));
      const order = [
        'Lock layer',
        'Clipping mask: show only inside the layer / group below',
        'Duplicate layer',
        'Delete layer',
        'Merge down',
        'Add mask (from the selection if there is one)',
        'Move up',
        'Move down',
      ];
      var inRow = 0;
      var below = false;
      for (final tip in order) {
        final r = tester.getRect(_tip(tip));
        if (row.contains(r.center)) {
          expect(below, isFalse, reason: '$tip is out of order');
          expect(r.center.dx + 17, lessThan(name.left), reason: tip);
          inRow++;
        } else {
          below = true;
          expect(panel.contains(r.topLeft), isTrue, reason: tip);
          expect(panel.contains(r.bottomRight), isTrue, reason: tip);
        }
      }
      expect(inRow, greaterThanOrEqualTo(size.width < 400 ? 2 : 5));
      expect(find.byTooltip('Rename layer (double tap)'), findsNothing);

      // a command in the row does its work and does not close the layer
      await tester.tap(_tip('Lock layer'));
      await _settle(tester);
      expect(l.locked, isTrue);
      await tester.tap(_tip('Hide layer'));
      await _settle(tester);
      expect(l.visible, isFalse);
      expect(_controls, findsOneWidget);
      await tester.tap(_tip('Show layer'));
      await tester.tap(_tip('Unlock layer'));
      l.effects.stroke.enabled = true;
      c.notifyLayerPropertyChanged();
      await _settle(tester);

      // the highlighted Layer style button stays inside its panel
      final style = find.byKey(const ValueKey('layerStyleButton'));
      expect(find.text('Layer style · on'), findsOneWidget);
      final scales = tester.widgetList<AnimatedScale>(
        find.descendant(of: style, matching: find.byType(AnimatedScale)),
      );
      expect(scales.map((s) => s.scale), everyElement(1.0));
      final b = tester.getRect(style);
      expect(b.left, greaterThan(panel.left));
      expect(b.right, lessThan(panel.right));
      expect(tester.takeException(), isNull);
    });
  }

  for (final (w, h) in [(300, 100), (160, 90), (100, 100), (90, 160)]) {
    testWidgets('thumbnail of a $w x $h picture: same shape, no margins', (
      tester,
    ) async {
      final c = await _boot(tester, const Size(1400, 900));
      c.doc = PhotoDocument.blank(w * 4, h * 4);
      final l = c.doc.layers.single;
      c.activeLayerId = l.id;
      img.fill(l.image, color: img.ColorRgba8(255, 0, 0, 255));
      l.version++;
      c.notifyLayerPropertyChanged();
      await tester.pump();
      final thumb = find.descendant(
        of: _tile(l),
        matching: find.byWidgetPredicate(
          (x) => x is CustomPaint && x.painter is ThumbPainter,
        ),
      );
      ThumbPainter painter() =>
          tester.widget<CustomPaint>(thumb).painter! as ThumbPainter;
      await tester.runAsync(() async {
        for (var i = 0; i < 50 && painter().image == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump();
        }
      });
      final size = tester.getSize(thumb);
      expect(size.width / size.height, closeTo(w / h, 0.05));
      final image = painter().image!;
      expect(image.width / image.height, closeTo(w / h, 0.05));
      final data = await tester.runAsync(image.toByteData);
      final rgba = data!.buffer.asUint8List();
      for (var i = 3; i < rgba.length; i += 4) {
        if (rgba[i] != 255) fail('empty margin at pixel ${i ~/ 4}');
      }
    });
  }

  testWidgets('a hovered layer shows its commands, they act on it', (
    tester,
  ) async {
    final c = await _stack(tester, const Size(1400, 900));
    final a = c.doc.layers[1], top = c.doc.layers[3];
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(700, 500));
    await mouse.moveTo(_thumb(tester, a));
    await _settle(tester);
    expect(_controls, findsNothing);
    final row = tester.getRect(_tile(a));
    Finder inRow(String tip) =>
        find.descendant(of: _tile(a), matching: _tip(tip));
    for (final tip in ['Hide layer', 'Lock layer', 'Delete layer']) {
      expect(row.contains(tester.getCenter(inRow(tip))), isTrue, reason: tip);
    }
    final at = tester.getCenter(inRow('Delete layer'));
    await mouse.moveTo(at);
    await _settle(tester);
    await mouse.down(at);
    await mouse.up();
    await _settle(tester);
    expect(_names(c.doc.layers), ['Bg', 'B', 'C']);
    expect(c.activeLayerId, top.id); // the active layer stays active
  });

  testWidgets('a single layer has no commands that cannot work', (
    tester,
  ) async {
    final c = await _boot(tester, const Size(1400, 900));
    await _open(tester, c.doc.layers.single);
    expect(_tip('Duplicate layer'), findsOneWidget);
    for (final tip in ['Delete layer', 'Merge down', 'Move up', 'Move down']) {
      expect(_tip(tip), findsNothing, reason: tip);
    }
  });

  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
    testWidgets('${kind.name}: hold a layer, slide to a command, release', (
      tester,
    ) async {
      final c = await _stack(tester, const Size(440, 960));
      final a = c.doc.layers[1];
      final from = _thumb(tester, a);
      Future<TestGesture> slideTo(String tip) async {
        final g = await tester.startGesture(from, kind: kind);
        await _settle(tester);
        final to = tester.getCenter(
          find.descendant(of: _tile(a), matching: _tip(tip)),
        );
        for (var i = 1; i <= 8; i++) {
          await g.moveTo(Offset.lerp(from, to, i / 8)!);
          await tester.pump(const Duration(milliseconds: 16));
        }
        return g;
      }

      Color? halo(String tip) => tester
          .widget<LiquidSurface>(
            find
                .descendant(
                  of: find.descendant(of: _tile(a), matching: _tip(tip)),
                  matching: find.byType(LiquidSurface),
                )
                .first,
          )
          .color;
      var g = await slideTo('Lock layer');
      expect(halo('Lock layer'), isNot(halo('Hide layer')));
      expect(a.locked, isFalse);
      await g.up();
      await _settle(tester);
      expect(a.locked, isTrue);
      expect(_controls, findsNothing);
      expect(_names(c.doc.layers), ['Bg', 'A', 'B', 'C']);

      // once on a command, leaving the row cancels and moves nothing
      g = await slideTo('Unlock layer');
      await g.moveBy(const Offset(0, -200));
      await tester.pump();
      expect(find.byKey(const ValueKey('layerDragged')), findsNothing);
      await g.up();
      await _settle(tester);
      expect(a.locked, isTrue);
      expect(_names(c.doc.layers), ['Bg', 'A', 'B', 'C']);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a finger that flicks a layer up without holding moves '
      'nothing', (tester) async {
    final c = await _stack(tester, const Size(440, 960));
    final g = await tester.startGesture(_thumb(tester, c.doc.layers[1]));
    for (var i = 0; i < 6; i++) {
      await g.moveBy(const Offset(0, -15));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.byKey(const ValueKey('layerDragged')), findsNothing);
    await g.up();
    await _settle(tester);
    expect(_names(c.doc.layers), ['Bg', 'A', 'B', 'C']);
  });

  for (final size in const [Size(1400, 900), Size(440, 960)]) {
    testWidgets('quick tools at ${size.width}: press one, release on '
        'another', (tester) async {
      final c = await _boot(tester, size);
      Offset at(String s) => tester.getCenter(
        find
            .byWidgetPredicate(
              (w) => w is GlassButton && w.tooltip.startsWith(s),
            )
            .first,
      );
      final g = await tester.startGesture(at('Move: '));
      await tester.pump(const Duration(milliseconds: 300));
      for (var i = 1; i <= 8; i++) {
        await g.moveTo(Offset.lerp(at('Move: '), at('Brush: '), i / 8)!);
        await tester.pump(const Duration(milliseconds: 16));
      }
      await g.moveTo(at('Brush: '));
      await tester.pump();
      expect(c.tool, ToolType.none);
      await g.up();
      await _settle(tester);
      expect(c.tool, ToolType.brush);
      // released past the buttons: nothing
      final g2 = await tester.startGesture(at('Eraser'));
      await tester.pump(const Duration(milliseconds: 300));
      await g2.moveTo(Offset(size.width / 2, size.height / 2));
      await tester.pump();
      await g2.up();
      await _settle(tester);
      expect(c.tool, ToolType.brush);
    });
  }

  testWidgets('mask commands overflow below the row', (tester) async {
    final c = await _stack(tester, const Size(440, 960));
    final l = c.doc.layers[2];
    c.addLayerMask(l);
    await _settle(tester);
    await _open(tester, l);
    final row = tester.getRect(_tile(l));
    final panel = tester.getRect(_controls);
    expect(row.contains(tester.getCenter(_tip('Lock layer'))), isTrue);
    for (final tip in ['Disable mask', 'Invert mask', 'Remove mask']) {
      expect(panel.contains(tester.getCenter(_tip(tip))), isTrue);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('double tap on the name edits it in place', (tester) async {
    final c = await _stack(tester, const Size(440, 960));
    final l = c.doc.layers[1];
    await _open(tester, l);
    await _doubleTap(tester, tester.getCenter(_name(l)));
    expect(_field, findsOneWidget);
    expect(find.byType(Dialog), findsNothing);
    final input = find.descendant(of: _field, matching: find.byType(TextField));
    await tester.enterText(input, 'Sky');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);
    expect(l.name, 'Sky');
    expect(_field, findsNothing);
    expect(_controls, findsOneWidget);

    // a tap elsewhere applies it, Esc does not
    await _doubleTap(tester, tester.getCenter(_name(l)));
    await tester.enterText(input, 'Sea');
    await tester.tap(find.text('Opacity'));
    await _settle(tester);
    expect(l.name, 'Sea');
    await _doubleTap(tester, tester.getCenter(_name(l)));
    await tester.enterText(input, 'No');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(l.name, 'Sea');
    expect(_field, findsNothing);

    // one tap on the name still closes the layer
    await tester.tap(_name(l));
    await _settle(tester);
    expect(_controls, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('hold and move drags a layer, undo puts it back', (tester) async {
    final c = await _stack(tester, const Size(440, 960));
    PhotoLayer at(int i) => c.doc.layers[i];
    final g = await _lift(tester, at(3));
    expect(find.byKey(const ValueKey('layerDragged')), findsOneWidget);
    final a = tester.getRect(_tile(at(1)));
    await g.moveTo(a.centerRight + const Offset(-24, 8));
    await tester.pump();
    expect(find.byKey(const ValueKey('layerDropLine')), findsOneWidget);
    await _settle(tester);
    expect(tester.getSize(_tile(at(1))).width, lessThan(60));
    await g.up();
    await _settle(tester);
    expect(_names(c.doc.layers), ['Bg', 'C', 'A', 'B']);
    expect(c.selectedIds.length, 1);
    expect(find.byKey(const ValueKey('layerDragged')), findsNothing);
    c.undo();
    await _settle(tester);
    expect(_names(c.doc.layers), ['Bg', 'A', 'B', 'C']);

    // the open layer stays open; dropping it in place changes nothing
    await _open(tester, at(0));
    final top = tester.getRect(_tile(at(3)));
    await _drop(tester, await _lift(tester, at(0)), top.topRight);
    expect(_names(c.doc.layers), ['A', 'B', 'C', 'Bg']);
    expect(_controls, findsOneWidget);
    final revision = c.revision;
    final own = _thumb(tester, at(1));
    await _drop(tester, await _lift(tester, at(1)), own);
    expect(c.revision, revision);

    // moving at once scrolls the list instead
    final quick = await tester.startGesture(_thumb(tester, at(2)));
    await quick.moveBy(const Offset(0, 60));
    await tester.pump(const Duration(milliseconds: 600));
    await quick.up();
    await _settle(tester);
    expect(c.revision, revision);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a mouse drags without holding; groups take layers in', (
    tester,
  ) async {
    final c = await _stack(tester, const Size(1400, 900));
    c.setActiveLayer(c.doc.layers[3].id);
    final group = c.groupActiveLayer()!;
    await _settle(tester);
    final b = c.doc.layers[2];
    expect(b.name, 'B');
    var g = await _lift(tester, b, kind: PointerDeviceKind.mouse);
    await g.moveTo(
      tester.getRect(_tile(group)).bottomRight - const Offset(24, 4),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('layerDropGroup')), findsOneWidget);
    await g.up();
    await _settle(tester);
    expect(_names(c.doc.layers), ['Bg', 'A', group.name]);
    expect(_names(group.children!), ['C', 'B']);
    await g.removePointer();

    // and out again, to the very bottom
    final bg = tester.getRect(_tile(c.doc.layers[0]));
    await _drop(
      tester,
      await _lift(tester, b),
      bg.bottomRight + const Offset(-24, 20),
    );
    expect(_names(c.doc.layers), ['B', 'Bg', 'A', group.name]);

    // a group does not go into itself, selected layers move together
    expect(c.moveLayers({group.id}, LayerPlace.above, 'nope'), isFalse);
    expect(
      c.moveLayers({group.id}, LayerPlace.above, group.children!.single.id),
      isFalse,
    );
    final ids = {c.doc.layers[0].id, c.doc.layers[2].id};
    expect(c.moveLayers(ids, LayerPlace.into, group.id), isTrue);
    expect(_names(c.doc.layers), ['Bg', group.name]);
    expect(_names(c.doc.layerById(group.id)!.children!), ['C', 'B', 'A']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a long list scrolls while a layer is held at its edge', (
    tester,
  ) async {
    final c = await _boot(tester, const Size(1400, 700));
    for (var i = 0; i < 25; i++) {
      c.addBlankLayer();
    }
    await _settle(tester);
    final l = c.doc.layers.last;
    final g = await _lift(tester, l);
    await g.moveTo(Offset(_thumb(tester, l).dx, 690));
    for (var i = 0; i < 150; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await g.up();
    await _settle(tester);
    expect(c.doc.layers.indexOf(l), lessThan(4));
    expect(tester.takeException(), isNull);
  });
}
