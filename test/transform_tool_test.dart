import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart'
    show Offset, Rect, Size, Tooltip, ValueKey;
import 'package:multiedy/engine/paint_ops.dart' show pixelAt, setPx;
import 'package:multiedy/engine/selection.dart';
import 'package:multiedy/engine/transform_ops.dart';
import 'package:multiedy/main.dart';
import 'package:multiedy/model/document.dart';
import 'package:multiedy/model/project_io.dart';
import 'package:multiedy/state/editor_controller.dart';
import 'package:multiedy/ui/tools_menu.dart';

const _red = (r: 200, g: 20, b: 20, a: 255);

/// 40×40, a red square [square]; its mask shows only the left half (5 < x < 20).
EditorController _ctl({
  Rect square = const Rect.fromLTWH(10, 10, 20, 20),
  bool mask = true,
}) {
  final c = EditorController();
  c.setDocument(PhotoDocument.blank(40, 40));
  final l = c.activeLayer!;
  for (var y = square.top.toInt(); y < square.bottom; y++) {
    for (var x = square.left.toInt(); x < square.right; x++) {
      setPx(l.image, x, y, _red);
    }
  }
  l.version++;
  if (mask) {
    c.setSelection(
      SelectionMask.rectangle(40, 40, const Rect.fromLTWH(5, 5, 15, 30)),
    );
    c.addLayerMask(l, fromSelection: true);
    c.clearSelection();
    c.setEditTarget(EditTarget.pixels);
  }
  return c;
}

int _alpha(EditorController c, int x, int y) =>
    pixelAt(compositeDocument(c.doc), x, y).a;

int _maskAt(EditorController c, int x, int y) =>
    pixelAt(c.activeLayer!.mask!, x, y).r;

void _move(EditorController c, Offset by) {
  expect(c.beginTransform(const Offset(15, 15)), isTrue);
  c.setTransformQuad(quadTranslated(c.transformQuad, by));
  c.commitTransform();
}

void main() {
  group('frame', () {
    const q = [Offset(0, 0), Offset(10, 0), Offset(10, 20), Offset(0, 20)];

    test('free: corners and sides scale from the opposite one', () {
      expect(quadDragged(q, 3, const Offset(5, 5), TransformMode.free), const [
        Offset(0, 0),
        Offset(15, 0),
        Offset(15, 25),
        Offset(0, 25),
      ]);
      final even = quadDragged(
        q,
        3,
        const Offset(10, 20),
        TransformMode.free,
        keepRatio: true,
      )!;
      expect((even[2] - const Offset(20, 40)).distance, lessThan(1e-9));
      final side = quadDragged(q, 8, const Offset(-4, 9), TransformMode.free)!;
      expect(quadBounds(side), const Rect.fromLTRB(-4, 0, 10, 20));
      // never past the opposite side
      expect(
        quadDragged(q, 6, const Offset(-30, 0), TransformMode.free),
        isNull,
      );
    });

    test('distort moves one corner, perspective mirrors the other', () {
      expect(
        quadDragged(q, 1, const Offset(2, 3), TransformMode.distort)!.first,
        const Offset(2, 3),
      );
      expect(
        quadDragged(q, 1, const Offset(3, 1), TransformMode.perspective),
        const [Offset(3, 0), Offset(7, 0), Offset(10, 20), Offset(0, 20)],
      );
      expect(
        quadDragged(q, 3, const Offset(0, 4), TransformMode.perspective),
        const [Offset(0, 0), Offset(10, -4), Offset(10, 24), Offset(0, 20)],
      );
      // a folded frame has no perspective
      expect(
        quadDragged(q, 1, const Offset(20, 30), TransformMode.distort),
        isNull,
      );
    });
  });

  test('strong reduction averages, soft edges keep their colour', () {
    final src = img.Image(width: 64, height: 64, numChannels: 4);
    for (var y = 0; y < 64; y++) {
      for (var x = 0; x < 64; x++) {
        final v = (x + y).isEven ? 255 : 0;
        setPx(src, x, y, (r: v, g: v, b: v, a: 255));
      }
    }
    final dst = img.Image(width: 8, height: 8, numChannels: 4);
    warpPerspectiveInto(dst, src, const Rect.fromLTWH(0, 0, 64, 64), const [
      Offset(0, 0),
      Offset(8, 0),
      Offset(8, 8),
      Offset(0, 8),
    ]);
    expect(pixelAt(dst, 3, 3).r, closeTo(128, 2));

    final c = _ctl(mask: false);
    c.setTool(ToolType.transform);
    c.changeTransform((q) => quadRotated(q, 0.4));
    for (final p in c.activeLayer!.image) {
      if (p.a > 0) expect(p.r, closeTo(200, 3)); // no dark fringe
    }
  });

  test('the mask goes with the image, also past the edge and back', () {
    final c = _ctl();
    expect(c.activeLayer!.maskLinked, isTrue);
    _move(c, const Offset(5, 0));
    expect(_alpha(c, 16, 15), 255);
    expect(_alpha(c, 24, 15), 255);
    expect(_alpha(c, 26, 15), 0);
    _move(c, const Offset(35, 0)); // off the canvas altogether
    _move(c, const Offset(-40, 0));
    expect(_alpha(c, 10, 15), 255);
    expect(_alpha(c, 19, 15), 255);
    expect(_alpha(c, 20, 15), 0);
    c.undo();
    c.undo();
    expect(_alpha(c, 24, 15), 255);
  });

  test('unlinked: the image or the mask moves alone', () {
    final c = _ctl();
    c.setMaskLinked(c.activeLayer!, false);
    _move(c, const Offset(5, 0));
    expect(_alpha(c, 12, 15), 0);
    expect(_alpha(c, 16, 15), 255);
    expect(_alpha(c, 21, 15), 0); // the mask stayed
    c.undo();
    expect(_alpha(c, 12, 15), 255);

    c.setEditTarget(EditTarget.mask);
    _move(c, const Offset(5, 0));
    expect(_alpha(c, 12, 15), 255);
    expect(_alpha(c, 24, 15), 255);
    expect(_alpha(c, 26, 15), 0);
    expect(pixelAt(c.activeLayer!.image, 28, 15).a, 255); // the image stayed
  });

  test('the mask of an adjustment moves', () {
    final c = _ctl(mask: false);
    c.setSelection(
      SelectionMask.rectangle(40, 40, const Rect.fromLTWH(10, 10, 5, 5)),
    );
    c.addAdjustmentLayer(maskFromSelection: true);
    c.clearSelection();
    _move(c, const Offset(8, 0));
    expect(_maskAt(c, 12, 12), 0);
    expect(_maskAt(c, 20, 12), 255);
  });

  test('a selected part takes its mask and the selection along', () {
    final c = _ctl();
    c.setSelection(
      SelectionMask.rectangle(40, 40, const Rect.fromLTWH(10, 10, 5, 20)),
    );
    expect(c.beginTransform(const Offset(12, 15)), isTrue);
    c.setTransformQuad(quadTranslated(c.transformQuad, const Offset(22, 0)));
    c.commitTransform();
    expect(_alpha(c, 33, 15), 255); // hidden there before
    expect(_alpha(c, 12, 15), 0);
    expect(_alpha(c, 18, 15), 255);
    expect(_alpha(c, 25, 15), 0);
    expect(c.selection!.alphaAt(33, 15), 255);
    expect(c.selection!.alphaAt(12, 15), 0);
    c.undo();
    expect(c.selection!.alphaAt(12, 15), 255);
    expect(_alpha(c, 12, 15), 255);
  });

  test('one session: original quality, one undo step, cancel', () {
    final c = _ctl(mask: false);
    final before = c.activeLayer!.image.getBytes().toList();
    c.setTool(ToolType.transform);
    expect(c.transformActive, isTrue); // framed at once
    expect(c.floatingSrcRect, const Rect.fromLTWH(10, 10, 20, 20));
    for (final f in [0.1, 10.0]) {
      c.changeTransform(
        (q) => [
          for (final p in q)
            const Offset(20, 20) + (p - const Offset(20, 20)) * f,
        ],
      );
    }
    expect(c.activeLayer!.image.getBytes().toList(), before);
    c.changeTransform((q) => quadTranslated(q, const Offset(3, 0)));
    c.changeTransform((q) => quadTranslated(q, const Offset(3, 0)));
    expect(_alpha(c, 35, 15), 255);
    c.applyTransform();
    expect(c.tool, ToolType.move);
    c.undo();
    expect(c.activeLayer!.image.getBytes().toList(), before);

    c.setTool(ToolType.transform);
    c.changeTransform((q) => quadRotated(q, 0.3));
    expect(c.canUndo, isTrue);
    c.undo(); // the unfinished transform
    expect(c.activeLayer!.image.getBytes().toList(), before);
    expect(c.transformActive, isTrue);
    c.changeTransform((q) => quadRotated(q, 0.3));
    c.dismissTransform();
    expect(c.activeLayer!.image.getBytes().toList(), before);
  });

  test('other commands end the transform and the frame follows them', () {
    final c = _ctl(mask: false);
    c.setTool(ToolType.transform);
    c.changeTransform((q) => quadTranslated(q, const Offset(-10, 0)));
    c.foregroundArgb = 0xFF0000FF;
    c.fillSelectionWithForeground(); // fills the whole layer
    expect(c.transformActive, isTrue);
    expect(c.floatingSrcRect, const Rect.fromLTWH(0, 0, 40, 40));
    c.changeTransform((q) => quadTranslated(q, const Offset(20, 0)));
    expect(pixelAt(c.activeLayer!.image, 30, 5).b, greaterThan(200));
    expect(_alpha(c, 10, 5), 0);
    final first = c.activeLayerId;
    c.addBlankLayer();
    expect(c.transformActive, isFalse); // nothing on it
    c.setActiveLayer(first);
    expect(c.transformActive, isTrue);
    c.activeLayer!.locked = true;
    c.notifyLayerPropertyChanged();
    c.setActiveLayer(first);
    c.cancelTransform();
    expect(c.transformRefusal, contains('locked'));
  });

  test('perspective beyond the horizon keeps the mask sane', () {
    final c = _ctl();
    c.setTool(ToolType.transform);
    c.changeTransform(
      (_) => const [
        Offset(19, 10),
        Offset(21, 10),
        Offset(38, 30),
        Offset(2, 30),
      ],
    );
    expect(_alpha(c, 10, 28), 255);
    expect(_alpha(c, 30, 28), 0);
    expect(_maskAt(c, 5, 0), 0);
  });

  test('text: scaled evenly it stays text, rotated it becomes pixels', () {
    final c = _ctl(mask: false);
    final image = img.Image.from(c.activeLayer!.image);
    final l = c.addTextLayer(
      TextLayerData(text: 'A', x: 8, y: 6, fontSize: 20, argb: 0xFFC81414),
      image,
    );
    c.setTool(ToolType.transform);
    c.changeTransform(
      (q) => [
        for (final p in q)
          const Offset(10, 10) + (p - const Offset(10, 10)) * 0.5,
      ],
    );
    c.commitTransform();
    expect(l.kind, LayerKind.text);
    expect((l.text!.fontSize, l.text!.x, l.text!.y), (10, 9, 8));
    c.poke();
    c.changeTransform((q) => quadRotated(q, math.pi / 5));
    c.applyTransform();
    expect(l.kind, LayerKind.raster);
    c.undo();
    expect(c.activeLayer!.kind, LayerKind.text);
  });

  test('crop and project files keep the whole mask and the link', () async {
    final c = _ctl();
    _move(c, const Offset(-15, 0)); // half of the square is off-canvas
    final l = c.activeLayer!;
    expect(l.maskExtent, isNotNull);
    c.setMaskLinked(l, false);
    final dir = Directory.systemTemp.createTempSync('multiedy_mask');
    addTearDown(() => dir.deleteSync(recursive: true));
    await saveProject('${dir.path}/p', c.doc);
    final loaded = (await loadProject('${dir.path}/p')).layers.single;
    expect(loaded.maskLinked, isFalse);
    expect(loaded.fullMask()!.px, l.fullMask()!.px);
    final wider = cropDocument(
      c.doc,
      const Rect.fromLTRB(-15, 0, 40, 40),
      deletePixels: false,
    );
    final flat = compositeDocument(wider);
    expect(pixelAt(flat, 11, 15).a, 255);
    expect(pixelAt(flat, 21, 15).a, 0);
  });

  for (final size in const [Size(1400, 900), Size(480, 900)]) {
    testWidgets('on the canvas, width ${size.width.round()}', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(const MultiedyApp(editorOnly: true));
      Future<void> settle() async {
        for (var i = 0; i < 6; i++) {
          await t.pump(const Duration(milliseconds: 100));
        }
      }

      final c = t.widget<ToolsMenuBar>(find.byType(ToolsMenuBar)).controller;
      Finder tip(String m) =>
          find.byWidgetPredicate((w) => w is Tooltip && w.message == m);
      Future<void> press(String m) async {
        await t.ensureVisible(tip(m).last);
        await t.pump();
        await t.tap(tip(m).last);
        await settle();
      }

      await settle();
      c.setTool(ToolType.transform);
      await settle();
      expect(c.transformActive, isTrue);
      c.changeTransform(
        (q) => [
          for (final p in q)
            const Offset(512, 384) + (p - const Offset(512, 384)) * 0.4,
        ],
      );
      await settle();
      Offset at(Offset doc) => doc * c.viewScale + c.viewOffset;
      final corner = c.transformQuad[2];
      await t.dragFrom(at(corner), const Offset(30, 24));
      await settle();
      expect(c.transformQuad[2].dx, greaterThan(corner.dx + 20));
      expect(
        (c.transformQuad[0] - const Offset(307.2, 230.4)).distance,
        lessThan(1e-6),
      );
      final wide = quadBounds(c.transformQuad);
      expect(wide.width / wide.height, closeTo(1024 / 768, 1e-6));

      await press('Perspective');
      await t.dragFrom(at(c.transformQuad[0]), const Offset(20, 0));
      await settle();
      expect(c.transformQuad[1].dx, lessThan(wide.right - 20));

      await press('Rotate 90° right');
      expect(c.transformActive, isTrue);
      // off the frame the canvas is dragged
      final view = c.viewOffset;
      await t.dragFrom(at(const Offset(100, 700)), const Offset(15, 0));
      await settle();
      expect(c.viewOffset.dx, greaterThan(view.dx));

      await press('Apply transform');
      expect(c.tool, ToolType.move);
      expect(c.activeLayer!.image.getPixel(5, 5).a, 0);

      c.addLayerMask(c.activeLayer!);
      await settle();
      await press('Mask moves with the image');
      expect(c.activeLayer!.maskLinked, isFalse);
      await press('Take the image only');
      expect(c.isEditingMask, isFalse);
      c.setTool(ToolType.transform);
      await settle();
      await t.tap(find.byKey(const ValueKey('toolSettingsToggle')));
      await settle();
      expect(t.takeException(), isNull);
    });
  }
}
