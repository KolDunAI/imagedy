import 'dart:typed_data' show Uint8List;
import 'dart:ui' show Offset, Size;

import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kSecondaryMouseButton;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:glass_ui/glass_ui.dart'
    show BackdropLuminance, GlassButton, GlassSwitch;
import 'package:material_ui/material_ui.dart'
    show
        Element,
        IconData,
        Scrollable,
        ScrollableState,
        Text,
        Tooltip,
        ValueKey;
import 'package:multiedy/main.dart';
import 'package:multiedy/ui/adjustment_panel.dart';
import 'package:multiedy/ui/color_swatches.dart';
import 'package:multiedy/ui/layer_style_dialog.dart';
import 'package:multiedy/ui/tool_options.dart';
import 'package:multiedy/ui/tools_menu.dart';
import 'package:multiedy/state/editor_controller.dart' show ToolType;
import 'package:multiedy/state/toolbar_prefs.dart';

import 'menu_helper.dart';

/// GlassButton tooltips exclude themselves from semantics, so match the
/// Tooltip widget directly.
/// The top menu repeats tools inline; tests look outside it unless
/// they ask for the menu.
bool _outsideMenu(Element e) {
  var inside = false;
  e.visitAncestorElements((a) {
    if (a.widget is ToolsMenuBar) {
      inside = true;
      return false;
    }
    return true;
  });
  return !inside;
}

Finder _tip(String message) => find.byElementPredicate(
  (e) =>
      e.widget is Tooltip &&
      (e.widget as Tooltip).message == message &&
      _outsideMenu(e),
);

Finder _tipStarts(String prefix) => find.byElementPredicate(
  (e) =>
      e.widget is Tooltip &&
      ((e.widget as Tooltip).message ?? '').startsWith(prefix) &&
      _outsideMenu(e),
);

Future<void> _boot(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const MultiedyApp(editorOnly: true));
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f, warnIfMissed: false);
}

ToolType _menuTool(WidgetTester tester) => editorOf(tester).tool;

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Pins the options of the one "add layer" button.
Future<void> _openAdd(WidgetTester tester) async {
  await _tap(tester, find.byKey(const ValueKey('addLayerButton')));
  await _settle(tester);
}

Future<void> _selectTool(WidgetTester tester) async {
  await _tap(tester, _tipStarts('Select: ').first);
  await _settle(tester);
}

/// From the right edge of an open layer's row to its picture.
const _thumb = Offset(24, 0);

void main() {
  for (final size in const [Size(1400, 900), Size(480, 900)]) {
    final label = size.width < 600 ? 'narrow' : 'wide';

    testWidgets('$label: colour swatches pinned with the tools', (
      tester,
    ) async {
      await _boot(tester, size);
      expect(find.byType(ColorSwatches), findsOneWidget);
      expect(_tip('Swap colours'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$label: quick tools — one per type, a picked type shows '
        'its tools, cancel and (selection) the boolean modes', (tester) async {
      await _boot(tester, size);
      // idle: one tool of every type
      for (final g in ['Move: ', 'Select: ', 'Brush: ', 'Fill: ', 'Text: ']) {
        expect(_tipStarts(g), findsOneWidget, reason: g);
      }
      expect(_tip('Put the tool away'), findsNothing);
      expect(_tip('Undo'), findsNothing); // nothing to undo: not shown
      expect(_tip('Redo'), findsNothing);
      // brush type: brush, eraser, eyedropper + cancel; nothing else
      await _tap(tester, _tipStarts('Brush: ').first);
      await _settle(tester);
      expect(_tip('Brush'), findsOneWidget);
      expect(_tip('Eraser'), findsOneWidget);
      expect(_tip('Color picker'), findsOneWidget);
      expect(_tip('Put the tool away'), findsOneWidget);
      expect(_tip('Rectangle select'), findsNothing);
      await _tap(tester, _tip('Eraser'));
      await _settle(tester);
      await _tap(tester, _tip('Put the tool away'));
      await _settle(tester);
      // idle again: the brush type now shows the eraser
      expect(_tipStarts('Brush: Eraser'), findsOneWidget);
      // selection type: its tools + boolean modes in the dock
      await _selectTool(tester);
      expect(_tip('Add to selection'), findsOneWidget);
      expect(_tip('Polygonal lasso'), findsOneWidget);
      expect(_tip('Magic wand'), findsOneWidget);
      expect(_tip('Eraser'), findsNothing);
      await _tap(tester, _tip('Polygonal lasso'));
      await _settle(tester);
      // Select all → red Deselect pinned on top.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await _settle(tester);
      expect(_tip('Deselect'), findsOneWidget);
      expect(_tip('Undo'), findsOneWidget); // pinned on top
      await _tap(tester, _tip('Deselect'));
      await _settle(tester);
      expect(_tip('Deselect'), findsNothing);
      // Esc puts the tool away; the select type remembers the lasso
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(_tipStarts('Select: Polygonal lasso'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$label: tool settings are collapsed by default', (
      tester,
    ) async {
      await _boot(tester, size);
      expect(find.byType(ToolOptionsPanel), findsNothing);
      await _tap(tester, find.byKey(const ValueKey('toolSettingsToggle')));
      await _settle(tester);
      expect(find.byType(ToolOptionsPanel), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyG);
      await _settle(tester);
      expect(find.text('Primary → Secondary'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('toolSettingsCollapse')));
      await _settle(tester);
      expect(find.byType(ToolOptionsPanel), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$label: tools panel: every entry works, pinned or not', (
      tester,
    ) async {
      ToolbarPrefs.instance.reset();
      final narrow = size.width < 600;
      await _boot(tester, size);
      // like in BlueSketchy: open and pinned on a wide screen, else closed
      expect(find.byType(ToolsMenuBar), narrow ? findsNothing : findsOneWidget);
      await tapMenuEntry(tester, 'Eraser');
      expect(_menuTool(tester), ToolType.eraser);
      await _settle(tester);
      expect(
        find.byType(ToolsMenuBar),
        narrow ? findsNothing : findsOneWidget,
        reason: 'closes after a pick only when it is not pinned',
      );
      await openTools(tester);
      await _tap(tester, find.byKey(const ValueKey('toolbarPin')));
      await _settle(tester);
      await tapMenuEntry(tester, 'Magnetic lasso');
      await _settle(tester);
      expect(_menuTool(tester), ToolType.magneticLasso);
      expect(find.byType(ToolsMenuBar), narrow ? findsOneWidget : findsNothing);
      expect(_tip('Add to selection'), findsOneWidget);
      final layers = editorOf(tester).doc.allLayers.length;
      await tapMenuEntry(tester, 'New group');
      expect(editorOf(tester).doc.allLayers.length, layers + 1);
      // the header button closes the panel
      await openTools(tester);
      await _tap(tester, find.byKey(const ValueKey('toolbarToggle')));
      await _settle(tester);
      expect(find.byType(ToolsMenuBar), findsNothing);
      expect(tester.takeException(), isNull);
      ToolbarPrefs.instance.reset();
    });

    testWidgets('$label: the tools panel hides what cannot be used', (
      tester,
    ) async {
      ToolbarPrefs.instance.reset();
      await _boot(tester, size);
      await openTools(tester);
      final deselect = find.byKey(const ValueKey('menu.Deselect'));
      expect(deselect, findsNothing);
      editorOf(tester).selectAll();
      await _settle(tester);
      expect(deselect, findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$label: opening the tools panel keeps the zoom', (
      tester,
    ) async {
      ToolbarPrefs.instance.reset();
      await _boot(tester, size);
      await _settle(tester);
      final c = editorOf(tester);
      c.viewScale *= 2;
      final scale = c.viewScale;
      for (var i = 0; i < 2; i++) {
        await _tap(tester, find.byKey(const ValueKey('toolbarToggle')));
        await _settle(tester);
        expect(c.viewScale, scale);
      }
      ToolbarPrefs.instance.reset();
    });

    testWidgets('$label: hold a tool, slide to another, let go', (
      tester,
    ) async {
      ToolbarPrefs.instance.reset();
      await _boot(tester, size);
      await openTools(tester);
      Offset at(String tool) =>
          tester.getCenter(find.byKey(ValueKey('menu.$tool')));
      final g = await tester.startGesture(at('Move / Pan'));
      await tester.pump(const Duration(milliseconds: 250));
      await g.moveTo(at('Crop') - const Offset(5, 0));
      await tester.pump();
      await g.moveTo(at('Crop'));
      await tester.pump();
      await g.up();
      await _settle(tester);
      expect(_menuTool(tester), ToolType.crop);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$label: names of the tool groups follow the picture', (
      tester,
    ) async {
      ToolbarPrefs.instance.reset();
      await _boot(tester, size);
      await openTools(tester);
      final name = find.descendant(
        of: find.byType(ToolsMenuBar),
        matching: find.text(size.width < 600 ? 'Brush' : 'BRUSH'),
      );
      void backdrop(int v) => BackdropLuminance.instance.debugSet(
        Uint8List.fromList([v, v, v, 255]),
        1,
        1,
        Offset.zero & size,
      );
      addTearDown(BackdropLuminance.instance.debugClear);
      double ink() =>
          tester.widget<Text>(name).style!.color!.computeLuminance();
      backdrop(255);
      await _settle(tester);
      expect(ink(), lessThan(0.1));
      backdrop(0);
      await _settle(tester);
      expect(ink(), greaterThan(0.7));
      expect(tester.takeException(), isNull);
    });

    testWidgets('$label: every tools entry has its own icon', (tester) async {
      ToolbarPrefs.instance.reset();
      await _boot(tester, size);
      await openTools(tester);
      editorOf(tester).selectAll();
      await _settle(tester);
      final buttons = find.descendant(
        of: find.byType(ToolsMenuBar),
        matching: find.byType(GlassButton),
      );
      final icons = <String, IconData>{
        for (final b in tester.widgetList<GlassButton>(buttons))
          b.tooltip: b.icon!,
      };
      expect(icons.length, greaterThan(size.width < 600 ? 40 : 25));
      expect(icons.values.toSet().length, icons.length, reason: '$icons');
    });

    if (size.width > 600) {
      testWidgets('$label: the wheel scrolls the ribbon to its end', (
        tester,
      ) async {
        ToolbarPrefs.instance.reset();
        await _boot(tester, const Size(1000, 900));
        final menu = find.byType(ToolsMenuBar);
        final position = tester
            .state<ScrollableState>(
              find.descendant(of: menu, matching: find.byType(Scrollable)),
            )
            .position;
        final mouse = TestPointer(1, PointerDeviceKind.mouse);
        mouse.hover(tester.getCenter(menu));
        await tester.sendEventToBinding(mouse.scroll(const Offset(0, 5000)));
        await tester.pump();
        expect(position.pixels, greaterThan(0));
        expect(position.pixels, position.maxScrollExtent);
      });
    }

    testWidgets('$label: tapping a layer opens its controls; layer style '
        'has a tab per style', (tester) async {
      await _boot(tester, size);
      final tile = find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key as ValueKey<String>).value.startsWith('layerTile.'),
      );
      expect(tile, findsWidgets);
      await _tap(tester, tile.first);
      await _settle(tester);
      expect(find.byKey(const ValueKey('layerControls')), findsOneWidget);
      expect(_tip('Duplicate layer'), findsOneWidget);
      expect(_tip('Delete layer'), findsNothing); // the only layer
      await _tap(tester, find.byKey(const ValueKey('layerStyleButton')));
      await _settle(tester);
      expect(find.byType(LayerStyleEditor), findsOneWidget);
      for (final t in LayerStyleTab.values) {
        expect(find.byKey(ValueKey('styleTab.${t.name}')), findsOneWidget);
      }
      await _tap(tester, find.byKey(const ValueKey('styleTab.bevel')));
      await _settle(tester);
      await _tap(tester, find.byType(GlassSwitch).first);
      await _settle(tester);
      expect(_tip('Bevel & emboss (on)'), findsOneWidget);
      await _tap(tester, find.text('Done').last);
      await _settle(tester);
      expect(find.text('Layer style · on'), findsOneWidget);
      // tapping the open layer again closes it
      await tester.tapAt(tester.getRect(tile.first).centerRight - _thumb);
      await _settle(tester);
      expect(find.byKey(const ValueKey('layerControls')), findsNothing);
      // a tap anywhere outside the controls closes them too
      await _tap(tester, tile.first);
      await _settle(tester);
      expect(find.byKey(const ValueKey('layerControls')), findsOneWidget);
      await tester.tapAt(const Offset(20, 260));
      await _settle(tester);
      expect(find.byKey(const ValueKey('layerControls')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$label: adjustment layer edits in a dialog', (tester) async {
      await _boot(tester, size);
      await _openAdd(tester);
      await _tap(tester, _tipStarts('New adjustment layer').first);
      await _settle(tester);
      // the new layer is active; open it
      final tile = find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key as ValueKey<String>).value.startsWith('layerTile.'),
      );
      await _tap(tester, tile.first);
      await _settle(tester);
      await _tap(tester, find.text('Adjustment…'));
      await _settle(tester);
      expect(find.byType(AdjustmentProperties), findsOneWidget);
      await _tap(tester, find.text('Curves').first);
      await _settle(tester);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('colours: double tap swaps, hold opens both-colour picker', (
    tester,
  ) async {
    await _boot(tester, const Size(480, 900));
    final primary = _tipStarts('Primary colour');
    await tester.tap(primary, warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(primary, warnIfMissed: false);
    await _settle(tester);
    // swapped: primary is now white
    final swatches = tester.widget<ColorSwatches>(find.byType(ColorSwatches));
    expect(swatches.controller.foregroundArgb, 0xFFFFFFFF);
    await tester.longPress(primary, warnIfMissed: false);
    await _settle(tester);
    expect(find.text('Secondary'), findsWidgets);
    expect(find.text('Primary'), findsWidgets);
    await _tap(tester, find.text('Cancel').last);
    await _settle(tester);
    expect(tester.takeException(), isNull);
  });

  for (final variant in const ['Polygonal lasso', 'Magnetic lasso']) {
    testWidgets('$variant closes into a selection', (tester) async {
      await _boot(tester, const Size(1400, 900));
      await _selectTool(tester);
      await _tap(tester, _tip(variant));
      await _settle(tester);
      // Canvas area between the docks.
      const pts = [Offset(400, 300), Offset(700, 310), Offset(650, 560)];
      for (final p in pts) {
        await tester.tapAt(p, kind: PointerDeviceKind.mouse);
        await tester.pump(const Duration(milliseconds: 400));
      }
      if (variant.startsWith('Polygonal')) {
        // Click the first point again to close.
        await tester.tapAt(pts.first, kind: PointerDeviceKind.mouse);
      } else {
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      }
      await _settle(tester);
      expect(_tip('Deselect'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('layers: hold selects several, longer hold opens the menu, '
      'Ctrl+click toggles', (tester) async {
    await _boot(tester, const Size(1400, 900));
    await _openAdd(tester);
    await _tap(tester, _tip('New layer'));
    await _settle(tester);
    await _tap(tester, _tip('New layer'));
    await _settle(tester);
    final c = tester
        .widget<ColorSwatches>(find.byType(ColorSwatches))
        .controller;
    final tiles = find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key as ValueKey<String>).value.startsWith('layerTile.'),
    );
    expect(tiles, findsNWidgets(3));
    expect(c.selectedIds.length, 1);
    // hold ~0.6 s: adds the bottom layer
    final g = await tester.startGesture(tester.getCenter(tiles.last));
    await tester.pump(const Duration(milliseconds: 600));
    await g.up();
    await _settle(tester);
    expect(c.selectedIds.length, 2);
    // hold longer: menu → select range
    final g2 = await tester.startGesture(tester.getCenter(tiles.at(1)));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 700));
    await g2.up();
    await _settle(tester);
    expect(find.text('Select all layers up to this'), findsOne);
    await _tap(tester, find.text('Select only this layer'));
    await _settle(tester);
    expect(c.selectedIds.length, 1);
    // Ctrl+click toggles
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tap(tiles.first, warnIfMissed: false);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await _settle(tester);
    expect(c.selectedIds.length, 2);
    // Shift+click: range over all three
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.tap(tiles.last, warnIfMissed: false);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await _settle(tester);
    expect(c.selectedIds.length, 3);
    // group them
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyG);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await _settle(tester);
    expect(c.doc.layers.length, 1);
    expect(c.doc.layers.single.isGroup, isTrue);
    expect(c.doc.layers.single.children!.length, 3);
    expect(tester.takeException(), isNull);
  });

  testWidgets('bottom layer controls reach the right edge', (tester) async {
    await _boot(tester, const Size(1400, 900));
    final tiles = find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key as ValueKey<String>).value.startsWith('layerTile.'),
    );
    await _tap(tester, tiles.last);
    await _settle(tester);
    final panel = tester.getRect(find.byKey(const ValueKey('layerControls')));
    final tile = tester.getRect(tiles.last);
    expect(panel.right, closeTo(tile.right, 2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('crop tool: ratios and crop options in the quick tools; '
      'lasso shows remove-point', (tester) async {
    await _boot(tester, const Size(1400, 900));
    await _tap(tester, _tipStarts('Move: ').first);
    await _settle(tester);
    await _tap(tester, _tip('Crop'));
    await _settle(tester);
    for (final t in [
      'Aspect ratio: Free ratio',
      'Aspect ratio: 1:1',
      'Aspect ratio: 16:9',
      'Swap orientation',
      'Apply crop',
    ]) {
      expect(_tip(t), findsOneWidget, reason: t);
    }
    final c = tester
        .widget<ColorSwatches>(find.byType(ColorSwatches))
        .controller;
    await _tap(tester, _tip('Aspect ratio: 1:1'));
    await _settle(tester);
    expect(c.cropAspect, 1);
    expect(c.cropRect!.width, c.cropRect!.height);
    c.setTool(ToolType.polygonLasso);
    await _settle(tester);
    expect(_tip('Remove the last point'), findsNothing); // no points yet
    await tester.tapAt(const Offset(500, 400), kind: PointerDeviceKind.mouse);
    await _settle(tester);
    expect(_tip('Remove the last point'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('selection does not start during canvas pan', (tester) async {
    await _boot(tester, const Size(1400, 900));
    final center = Offset(700, 450);
    // Activate rectangle select tool.
    await _tap(tester, _tipStarts('Select: ').first);
    await _settle(tester);
    final c = tester
        .widget<ColorSwatches>(find.byType(ColorSwatches))
        .controller;
    expect(c.tool, ToolType.rectSelect);

    // Right-button drag = pan: down, move, up.
    final gesture = await tester.startGesture(
      center,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await gesture.moveBy(const Offset(80, 0));
    await gesture.up();
    await _settle(tester);
    // No selection was created by the pan.
    expect(c.hasSelection, isFalse);
    expect(tester.takeException(), isNull);
  });
}
