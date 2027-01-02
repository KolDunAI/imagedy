import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glass_ui/glass_ui.dart' show GlassButton;
import 'package:material_ui/material_ui.dart';
import 'package:multiedy/main.dart';
import 'package:multiedy/model/document.dart';
import 'package:multiedy/state/editor_controller.dart';
import 'package:multiedy/ui/color_swatches.dart';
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
