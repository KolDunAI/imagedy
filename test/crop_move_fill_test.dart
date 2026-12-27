import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart' show Offset, Rect;
import 'package:multiedy/ai/lama_inpainter.dart';
import 'package:multiedy/ai/stable_diffusion_inpainter.dart';
import 'package:multiedy/engine/paint_ops.dart'
    show pixelAt, setPx, smartSelect;
import 'package:multiedy/engine/selection.dart';
import 'package:multiedy/model/document.dart';
import 'package:multiedy/state/editor_controller.dart';

EditorController _ctl(int w, int h) {
  final c = EditorController();
  c.setDocument(PhotoDocument.blank(w, h));
  return c;
}

void _move(EditorController c, Offset grab, Offset by) {
  expect(c.beginTransform(grab), isTrue);
  c.setTransformQuad([for (final p in c.transformQuad) p + by]);
  c.commitTransform();
}

void main() {
  test('moving a layer past the edge keeps the pixels', () {
    final c = _ctl(16, 16);
    final l = c.activeLayer!;
    for (var x = 10; x < 14; x++) {
      setPx(l.image, x, 5, (r: 200, g: 10, b: 10, a: 255));
    }
    l.version++;
    _move(c, const Offset(8, 8), const Offset(8, 0));
    // x 10..13 → 18..21: off canvas, kept in the extent
    expect(pixelAt(l.image, 15, 5).a, 0);
    expect(l.hasOffCanvasPixels, isTrue);
    _move(c, const Offset(8, 8), const Offset(-8, 0));
    for (var x = 10; x < 14; x++) {
      expect(pixelAt(l.image, x, 5).r, 200, reason: 'x=$x');
    }
    expect(l.hasOffCanvasPixels, isFalse);
  });

  test('undo and redo step through selection changes', () {
    final c = _ctl(8, 8);
    c.setSelection(
      SelectionMask.rectangle(8, 8, const Rect.fromLTWH(0, 0, 4, 4)),
    );
    c.setSelection(
      SelectionMask.rectangle(8, 8, const Rect.fromLTWH(4, 4, 4, 4)),
      mode: SelectionCombine.add,
    );
    expect(c.selection!.alphaAt(5, 5), 255);
    c.undo();
    expect(c.selection!.alphaAt(5, 5), 0);
    expect(c.selection!.alphaAt(1, 1), 255);
    c.undo();
    expect(c.selection, isNull);
    c.redo();
    expect(c.selection!.alphaAt(1, 1), 255);
    c.clearSelection();
    c.undo();
    expect(c.selection!.alphaAt(1, 1), 255);
  });

  test('crop keeps or deletes cropped pixels; extending grows the canvas', () {
    final doc = PhotoDocument.blank(10, 10);
    final l = doc.layers.first;
    setPx(l.image, 1, 1, (r: 9, g: 9, b: 9, a: 255));
    final kept = cropDocument(
      doc,
      const Rect.fromLTWH(4, 4, 6, 6),
      deletePixels: false,
    );
    expect(kept.width, 6);
    expect(kept.layers.first.hasOffCanvasPixels, isTrue);
    // crop back out to the old size: the pixel is still there
    final back = cropDocument(
      kept,
      const Rect.fromLTWH(-4, -4, 10, 10),
      deletePixels: false,
    );
    expect(pixelAt(back.layers.first.image, 1, 1).r, 9);
    final del = cropDocument(
      doc,
      const Rect.fromLTWH(4, 4, 6, 6),
      deletePixels: true,
    );
    final back2 = cropDocument(
      del,
      const Rect.fromLTWH(-4, -4, 10, 10),
      deletePixels: true,
    );
    expect(pixelAt(back2.layers.first.image, 1, 1).a, 0);
    final bigger = cropDocument(
      doc,
      const Rect.fromLTWH(-5, 0, 15, 10),
      deletePixels: true,
    );
    expect(bigger.width, 15);
    expect(pixelAt(bigger.layers.first.image, 6, 1).r, 9);
  });

  test(
    'crop tool: aspect ratio, snapping targets, apply with AI fill',
    () async {
      final c = _ctl(20, 10);
      final l = c.activeLayer!;
      img.fill(l.image, color: img.ColorRgba8(50, 100, 150, 255));
      l.version++;
      c.setTool(ToolType.crop);
      expect(c.cropRect, const Rect.fromLTWH(0, 0, 20, 10));
      c.setCropAspect(1);
      expect(c.cropRect!.width, c.cropRect!.height);
      c.setCropAspect(null);
      c.setCropRect(const Rect.fromLTWH(-4, 0, 24, 10));
      c.cropFillEmpty = true;
      var passes = 0;
      c.inpaintPassOverride = (rgba, hole) async {
        passes++;
        final out = Uint8List.fromList(rgba);
        for (var i = 0; i < hole.length; i++) {
          if (hole[i] > 0) {
            out[i * 4] = 50;
            out[i * 4 + 1] = 100;
            out[i * 4 + 2] = 150;
          }
          out[i * 4 + 3] = 255;
        }
        return out;
      };
      await c.applyCrop();
      expect(c.doc.width, 24);
      expect(passes, greaterThan(0));
      final p = pixelAt(c.doc.layers.first.image, 1, 5);
      expect(p.a, 255);
      expect((p.b - 150).abs(), lessThan(4));
      c.undo();
      expect(c.doc.width, 20);
    },
  );

  test('built-in fill (no model) fills the hole from its border', () async {
    final src = img.Image(width: 32, height: 32, numChannels: 4);
    img.fill(src, color: img.ColorRgba8(200, 40, 40, 255));
    final hole = SelectionMask.rectangle(
      32,
      32,
      const Rect.fromLTWH(10, 10, 8, 8),
    );
    for (var y = 10; y < 18; y++) {
      for (var x = 10; x < 18; x++) {
        setPx(src, x, y, (r: 0, g: 0, b: 0, a: 0));
      }
    }
    final out = await inpaintImage(src, hole);
    final p = pixelAt(out, 14, 14);
    expect(p.a, 255);
    expect((p.r - 200).abs(), lessThan(6));
    expect(pixelAt(out, 0, 0).r, 200);
  });

  test('AI fill of the selection uses model windows of 512', () async {
    final c = _ctl(700, 300);
    final l = c.activeLayer!;
    img.fill(l.image, color: img.ColorRgba8(10, 200, 10, 255));
    l.version++;
    c.setSelection(
      SelectionMask.rectangle(700, 300, const Rect.fromLTWH(20, 20, 640, 40)),
    );
    final sizes = <int>[];
    c.inpaintPassOverride = (rgba, hole) async {
      sizes.add(rgba.length);
      final out = Uint8List.fromList(rgba);
      for (var i = 0; i < hole.length; i++) {
        if (hole[i] > 0) out[i * 4 + 2] = 255;
      }
      return out;
    };
    expect(await c.aiFillSelection(), isTrue);
    expect(sizes, isNotEmpty);
    expect(sizes.every((s) => s == 512 * 512 * 4), isTrue);
    expect(pixelAt(l.image, 300, 40).b, greaterThan(200));
    expect(pixelAt(l.image, 300, 200).b, 10);
    c.undo();
    expect(pixelAt(c.activeLayer!.image, 300, 40).b, 10);
  });

  test('move with "fill the hole" fills what the move left empty', () async {
    final c = _ctl(16, 16);
    final l = c.activeLayer!;
    img.fill(l.image, color: img.ColorRgba8(90, 90, 90, 255));
    l.version++;
    c.setSelection(
      SelectionMask.rectangle(16, 16, const Rect.fromLTWH(2, 2, 4, 4)),
    );
    c.fillVoidsAfterTransform = true;
    c.fillEngine = FillEngine.none;
    _move(c, const Offset(3, 3), const Offset(8, 8));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    while (c.fillBusy) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(pixelAt(l.image, 3, 3).a, 255);
  });

  test('refine edges: soft alpha in the band, network window scaled', () async {
    final c = _ctl(64, 64);
    final l = c.activeLayer!;
    // a bright disc on dark ground
    for (var y = 0; y < 64; y++) {
      for (var x = 0; x < 64; x++) {
        final inside = (x - 32) * (x - 32) + (y - 32) * (y - 32) < 15 * 15;
        final v = inside ? 230 : 20;
        setPx(l.image, x, y, (r: v, g: v, b: v, a: 255));
      }
    }
    l.version++;
    // a rough square selection around the disc
    c.setSelection(
      SelectionMask.rectangle(64, 64, const Rect.fromLTWH(14, 14, 36, 36)),
    );
    c.fillEngine = FillEngine.none; // guided filter
    expect(await c.refineSelectionEdgesAi(), isTrue);
    final s = c.selection!;
    expect(s.alphaAt(32, 32), 255); // centre kept
    expect(s.alphaAt(16, 16), lessThan(60)); // square corner dropped
    expect(s.alphaAt(32, 20), greaterThan(150)); // disc edge inside
    c.undo();
    expect(c.selection!.alphaAt(16, 16), 255);
    // network path: the pass sees a trimap with all three values
    final seen = <int>{};
    c.mattePassOverride = (rgba, tri, w, h) async {
      seen.addAll(tri);
      final a = Float32List(w * h);
      for (var i = 0; i < a.length; i++) {
        a[i] = rgba[i * 4] / 255;
      }
      return a;
    };
    expect(await c.refineSelectionEdgesAi(), isTrue);
    expect(seen.containsAll([0, 128, 255]), isTrue);
    expect(c.selection!.alphaAt(16, 16), lessThan(30));
  });

  test('selections started off the picture stay inside it', () {
    final r = SelectionMask.rectangle(
      10,
      10,
      const Rect.fromLTRB(-20, -5, 4, 30),
    );
    expect(r.alphaAt(0, 0), 255);
    expect(r.alphaAt(3, 9), 255);
    expect(r.alphaAt(5, 5), 0);
    final e = SelectionMask.ellipse(
      10,
      10,
      const Rect.fromLTRB(-10, -10, 10, 10),
    );
    expect(e.alphaAt(0, 0), 255);
    final poly = SelectionMask.polygon(10, 10, const [
      Offset(-30, -30),
      Offset(5, -30),
      Offset(5, 40),
      Offset(-30, 40),
    ]);
    expect(poly.alphaAt(2, 2), 255);
    expect(poly.alphaAt(8, 2), 0);
  });

  test('invertActiveImage inverts RGB of the active layer', () {
    final c = _ctl(8, 8);
    final l = c.activeLayer!;
    setPx(l.image, 0, 0, (r: 10, g: 20, b: 30, a: 255));
    setPx(l.image, 1, 0, (r: 200, g: 100, b: 50, a: 128));
    l.version++;
    c.invertActiveImage();
    expect(pixelAt(l.image, 0, 0), (r: 245, g: 235, b: 225, a: 255));
    expect(pixelAt(l.image, 1, 0), (r: 55, g: 155, b: 205, a: 128));
    c.dispose();
  });

  test('invertActiveMask greys the mask (255 − lum)', () {
    final c = _ctl(8, 8);
    final l = c.activeLayer!;
    final m = img.Image(width: 8, height: 8, numChannels: 4);
    img.fill(m, color: img.ColorRgba8(255, 255, 255, 255));
    setPx(m, 0, 0, (r: 0, g: 0, b: 0, a: 255));
    setPx(m, 1, 0, (r: 255, g: 255, b: 255, a: 255));
    setPx(m, 2, 0, (r: 100, g: 150, b: 200, a: 255));
    l.mask = m;
    c.invertActiveMask();
    final mm = l.mask!;
    expect(pixelAt(mm, 0, 0), (r: 255, g: 255, b: 255, a: 255));
    expect(pixelAt(mm, 1, 0), (r: 0, g: 0, b: 0, a: 255));
    final mid = pixelAt(mm, 2, 0);
    final expectGrey = ((100 + 150 + 200) ~/ 3);
    expect(mid.r, 255 - expectGrey);
    expect(mid.a, 255);
    c.dispose();
  });

  test('smartSelect produces a non-rectangular mask', () {
    final src = img.Image(width: 32, height: 32, numChannels: 4);
    img.fill(src, color: img.ColorRgba8(200, 200, 200, 255));
    // red disc inside grey field
    for (var y = 12; y < 20; y++) {
      for (var x = 12; x < 20; x++) {
        if ((x - 16) * (x - 16) + (y - 16) * (y - 16) < 12) {
          setPx(src, x, y, (r: 255, g: 0, b: 0, a: 255));
        }
      }
    }
    final mask = smartSelect(src, const Offset(16, 16), 60);
    // Seed inside the disc: selected.
    expect(mask.alphaAt(16, 16), 255);
    // Corner of the bounding box lies outside the disc: not selected
    // → the mask is not a plain rectangle.
    expect(mask.alphaAt(12, 12), 0);
    // Distant background corner: not selected.
    expect(mask.alphaAt(0, 0), 0);
  });

  test(
    'SD init fails gracefully without the model, sets sdInitError',
    () async {
      final ok = await StableDiffusionInpainter().init();
      expect(ok, isFalse);
      expect(StableDiffusionInpainter.initError, isNotNull);
    },
  );
}
