import 'dart:ui' show Offset, Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:multiedy/engine/blend.dart';
import 'package:multiedy/engine/effects.dart';
import 'package:multiedy/engine/magnetic_lasso.dart';
import 'package:multiedy/engine/paint_ops.dart';
import 'package:multiedy/engine/selection.dart';
import 'package:multiedy/model/document.dart';
import 'package:multiedy/state/editor_controller.dart';

const w = 8, h = 4;

PhotoLayer solid(String name, Rgba c, {int x0 = 0, int x1 = w}) {
  final im = img.Image(width: w, height: h, numChannels: 4);
  for (var y = 0; y < h; y++) {
    for (var x = x0; x < x1; x++) {
      setPx(im, x, y, c);
    }
  }
  return PhotoLayer(id: newLayerId(), name: name, image: im);
}

PhotoLayer invert() {
  final l = PhotoLayer.adjustmentLayer();
  // Curves 1 → 0: full inversion.
  l.adjustment!.curves.points = [const Offset(0, 1), const Offset(1, 0)];
  return l;
}

Rgba at(PhotoDocument d, int x, [int y = 1]) =>
    pixelAt(compositeDocument(d), x, y);

void main() {
  group('adjustment layer', () {
    test('identity adjustment changes nothing', () {
      final d = PhotoDocument(
        width: w,
        height: h,
        layers: [solid('bg', rgba(10, 100, 200)), PhotoLayer.adjustmentLayer()],
      );
      expect(at(d, 2), rgba(10, 100, 200));
    });

    test('recolours every layer below it, not above', () {
      final d = PhotoDocument(
        width: w,
        height: h,
        layers: [
          solid('bg', rgba(0, 0, 0)),
          solid('mid', rgba(255, 0, 0), x0: 0, x1: 4),
          invert(),
          solid('top', rgba(0, 0, 255), x0: 6, x1: 8),
        ],
      );
      expect(at(d, 1), rgba(0, 255, 255)); // red inverted
      expect(at(d, 5), rgba(255, 255, 255)); // black inverted
      expect(at(d, 7), rgba(0, 0, 255)); // above: untouched
    });

    test('opacity and mask scale the correction', () {
      final adj = invert()..opacity = 0.5;
      final d = PhotoDocument(
        width: w,
        height: h,
        layers: [solid('bg', rgba(0, 0, 0)), adj],
      );
      expect(at(d, 1).r, inInclusiveRange(126, 129));
      adj.opacity = 1;
      final m = img.Image(width: w, height: h, numChannels: 4);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final v = x < 4 ? 255 : 0;
          setPx(m, x, y, (r: v, g: v, b: v, a: 255));
        }
      }
      adj.mask = m;
      expect(at(d, 1), rgba(255, 255, 255));
      expect(at(d, 6), rgba(0, 0, 0));
    });

    test('hidden adjustment does nothing; alpha is preserved', () {
      final adj = invert()..visible = false;
      final d = PhotoDocument(
        width: w,
        height: h,
        layers: [solid('half', rgba(0, 0, 0), x0: 0, x1: 4), adj],
      );
      expect(at(d, 1), rgba(0, 0, 0));
      adj.visible = true;
      expect(at(d, 1), rgba(255, 255, 255));
      expect(at(d, 6).a, 0);
    });
  });

  group('groups', () {
    test('pass-through group: adjustment inside reaches layers below', () {
      final g = PhotoLayer.group(width: w, height: h, children: [invert()]);
      final d = PhotoDocument(
        width: w,
        height: h,
        layers: [solid('bg', rgba(0, 0, 0)), g],
      );
      expect(at(d, 1), rgba(255, 255, 255));
    });

    test('isolated group: adjustment inside only affects the group', () {
      final g = PhotoLayer.group(
        width: w,
        height: h,
        children: [solid('in', rgba(255, 0, 0), x0: 0, x1: 4), invert()],
      )..passThrough = false;
      final d = PhotoDocument(
        width: w,
        height: h,
        layers: [solid('bg', rgba(0, 0, 0)), g],
      );
      expect(at(d, 1), rgba(0, 255, 255));
      expect(at(d, 6), rgba(0, 0, 0));
    });

    test('group opacity and visibility apply to children', () {
      final g = PhotoLayer.group(
        width: w,
        height: h,
        children: [solid('in', rgba(255, 255, 255))],
      )..opacity = 0.5;
      final d = PhotoDocument(
        width: w,
        height: h,
        layers: [solid('bg', rgba(0, 0, 0)), g],
      );
      expect(at(d, 1).r, inInclusiveRange(126, 129));
      g.visible = false;
      expect(at(d, 1), rgba(0, 0, 0));
    });
  });

  group('clipping mask', () {
    test('clipped layer shows only inside the layer below', () {
      final top = solid('top', rgba(0, 0, 255))..clippedToPrevious = true;
      final d = PhotoDocument(
        width: w,
        height: h,
        layers: [
          solid('bg', rgba(0, 0, 0)),
          solid('base', rgba(255, 0, 0), x0: 0, x1: 4),
          top,
        ],
      );
      expect(at(d, 1), rgba(0, 0, 255));
      expect(at(d, 6), rgba(0, 0, 0));
    });

    test('clips to a whole group below', () {
      final g = PhotoLayer.group(
        width: w,
        height: h,
        children: [
          solid('a', rgba(255, 0, 0), x0: 0, x1: 2),
          solid('b', rgba(0, 255, 0), x0: 4, x1: 6),
        ],
      );
      final top = solid('top', rgba(0, 0, 255))..clippedToPrevious = true;
      final d = PhotoDocument(width: w, height: h, layers: [g, top]);
      expect(at(d, 1), rgba(0, 0, 255));
      expect(at(d, 5), rgba(0, 0, 255));
      expect(at(d, 3).a, 0);
      expect(at(d, 7).a, 0);
    });

    test('clipped adjustment recolours only its base', () {
      final adj = invert()..clippedToPrevious = true;
      final d = PhotoDocument(
        width: w,
        height: h,
        layers: [
          solid('bg', rgba(0, 0, 0)),
          solid('base', rgba(255, 0, 0), x0: 0, x1: 4),
          adj,
        ],
      );
      expect(at(d, 1), rgba(0, 255, 255));
      expect(at(d, 6), rgba(0, 0, 0)); // background not inverted
    });

    test('stacked clipped layers share the base; base opacity fades all', () {
      final c1 = solid('c1', rgba(0, 255, 0), x0: 0, x1: 2)
        ..clippedToPrevious = true;
      final c2 = solid('c2', rgba(0, 0, 255), x0: 1, x1: 2)
        ..clippedToPrevious = true;
      final base = solid('base', rgba(255, 0, 0), x0: 0, x1: 4);
      final d = PhotoDocument(width: w, height: h, layers: [base, c1, c2]);
      expect(at(d, 0), rgba(0, 255, 0));
      expect(at(d, 1), rgba(0, 0, 255));
      expect(at(d, 3), rgba(255, 0, 0));
      base.visible = false;
      expect(at(d, 1).a, 0); // hidden base hides the clip group
    });

    test('bottom clipped layer without a base draws normally', () {
      final only = solid('only', rgba(9, 9, 9))..clippedToPrevious = true;
      final d = PhotoDocument(width: w, height: h, layers: [only]);
      expect(at(d, 1), rgba(9, 9, 9));
    });
  });

  group('controller layer structure', () {
    EditorController make() {
      final c = EditorController(initial: PhotoDocument.blank(w, h));
      return c;
    }

    test('group active layer, ungroup, undo', () {
      final c = make();
      final base = c.activeLayer!;
      final g = c.groupActiveLayer()!;
      expect(c.doc.layers.single, same(g));
      expect(g.children!.single.id, base.id);
      c.ungroupActive();
      expect(c.doc.layers.single.id, base.id);
      c.undo();
      expect(c.doc.layers.single.isGroup, isTrue);
    });

    test('moving up/down enters and leaves groups', () {
      final c = make();
      final a = c.activeLayer!;
      final g = c.addGroup(); // above a, empty
      c.setActiveLayer(a.id);
      c.moveActiveLayer(1); // into the group (bottom)
      expect(c.doc.parentOf(a.id)?.id, g.id);
      c.moveActiveLayer(1); // top of group → leaves above it
      expect(c.doc.parentOf(a.id), isNull);
      expect(c.doc.layers.last.id, a.id);
      c.moveActiveLayer(-1); // enters the group from above
      expect(c.doc.parentOf(a.id)?.id, g.id);
      c.moveActiveLayer(-1); // leaves below
      expect(c.doc.layers.first.id, a.id);
    });

    test('new layer inside active group; duplicate group gets new ids', () {
      final c = make();
      final g = c.addGroup();
      final inner = c.addBlankLayer();
      expect(c.doc.parentOf(inner.id)?.id, g.id);
      c.setActiveLayer(g.id);
      c.duplicateActiveLayer();
      final ids = c.doc.allLayers.map((l) => l.id).toList();
      expect(ids.toSet().length, ids.length);
    });

    test('clip toggle needs a layer below and is undoable', () {
      final c = make();
      final bottom = c.activeLayer!;
      expect(c.canClip(bottom), isFalse);
      final top = c.addBlankLayer();
      c.toggleActiveClip();
      expect(top.clippedToPrevious, isTrue);
      expect(c.clipBaseOf(top)?.id, bottom.id);
      expect(c.isClipBase(bottom), isTrue);
      c.undo();
      expect(c.activeLayer!.clippedToPrevious, isFalse);
    });

    test('adjustment edits coalesce into one undo step', () {
      final c = make();
      final adj = c.addAdjustmentLayer();
      c.editAdjustment(adj, (s) => s.tone.exposure = 0.5);
      c.editAdjustment(adj, (s) => s.tone.exposure = 1.0);
      expect(c.activeLayer!.adjustment!.tone.exposure, 1.0);
      c.undo();
      expect(c.activeLayer!.adjustment!.tone.exposure, 0);
    });

    test('merge down bakes an adjustment into the layer below', () {
      final c = EditorController(
        initial: PhotoDocument(
          width: w,
          height: h,
          layers: [solid('bg', rgba(0, 0, 0))],
        ),
      );
      final adj = c.addAdjustmentLayer();
      c.editAdjustment(
        adj,
        (s) => s.curves.points = [const Offset(0, 1), const Offset(1, 0)],
      );
      expect(c.canMergeActiveDown, isTrue);
      c.mergeActiveDown();
      expect(c.doc.layers.single.isAdjustment, isFalse);
      expect(pixelAt(c.doc.layers.single.image, 1, 1), rgba(255, 255, 255));
    });

    test('painting is refused on groups and adjustment layers', () {
      final c = make();
      final adj = c.addAdjustmentLayer();
      c.commitBrushStroke(const [Offset(1, 1)], const [1], erase: false);
      expect(c.canUndo, isTrue); // only the add itself
      c.undo();
      expect(c.doc.layerById(adj.id), isNull);
    });
  });

  group('two colours and gradients', () {
    test('swap and reset', () {
      final c = EditorController(initial: PhotoDocument.blank(w, h));
      expect(c.foregroundArgb, 0xFF000000);
      expect(c.backgroundArgb, 0xFFFFFFFF);
      c.setPrimaryColor(0xFFFF0000);
      c.swapColors();
      expect(c.foregroundArgb, 0xFFFFFFFF);
      expect(c.backgroundArgb, 0xFFFF0000);
      c.resetColors();
      expect(c.colorsAreDefault, isTrue);
    });

    test('default presets follow the selected colours', () {
      final c = EditorController(initial: PhotoDocument.blank(w, h));
      c.setPrimaryColor(0xFF112233);
      c.setSecondaryColor(0xFF445566);
      c.setGradientPreset(0);
      expect(c.gradientStops.first.argb, 0xFF112233);
      expect(c.gradientStops.last.argb, 0xFF445566);
      c.setGradientPreset(1); // primary → transparent
      expect(c.gradientStops.last.argb, 0x00112233);
      c.setGradientReversed(true);
      expect(c.gradientStops.first.argb, 0x00112233);
      expect(EditorController.gradientPresets.length, greaterThan(6));
    });
  });

  group('selection', () {
    test('modifier mode overrides the default combine mode', () {
      final c = EditorController(initial: PhotoDocument.blank(20, 10));
      c.setSelection(
        SelectionMask.rectangle(20, 10, const Rect.fromLTWH(0, 0, 10, 10)),
      );
      c.setSelection(
        SelectionMask.rectangle(20, 10, const Rect.fromLTWH(5, 0, 10, 10)),
        mode: SelectionCombine.subtract,
      );
      expect(c.selection!.alphaAt(2, 2), 255);
      expect(c.selection!.alphaAt(7, 2), 0);
      c.clearSelection();
      expect(c.hasSelection, isFalse);
    });
  });

  group('magnetic lasso', () {
    test('path follows a strong vertical edge', () {
      final im = img.Image(width: 60, height: 60, numChannels: 4);
      for (var y = 0; y < 60; y++) {
        for (var x = 0; x < 60; x++) {
          setPx(im, x, y, x < 30 ? rgba(0, 0, 0) : rgba(255, 255, 255));
        }
      }
      final m = MagneticLasso.fromImage(im);
      // Snap pulls a nearby point onto the edge.
      final s = m.snap(const Offset(25, 30), 8);
      expect((s.dx - 30).abs(), lessThanOrEqualTo(1.5));
      // From top to bottom of the edge, passing a detour point off-edge.
      final path = m.path(const Offset(29.5, 5), const Offset(29.5, 55));
      expect(path.length, greaterThanOrEqualTo(2));
      for (final p in path) {
        expect((p.dx - 30).abs(), lessThanOrEqualTo(1.5));
      }
    });
  });

  group('layer styles', () {
    img.Image square() {
      final im = img.Image(width: 40, height: 40, numChannels: 4);
      for (var y = 10; y < 30; y++) {
        for (var x = 10; x < 30; x++) {
          im.setPixelRgba(x, y, 128, 128, 128, 255);
        }
      }
      return im;
    }

    test('bevel lights the top-left edge and shades the bottom-right', () {
      final fx = LayerEffects()..bevel.enabled = true;
      final over = renderEffectsOver(square(), fx);
      final topLeft = pixelAt(over, 11, 15);
      final bottomRight = pixelAt(over, 28, 25);
      expect(topLeft.a, greaterThan(0));
      expect(topLeft.r, greaterThan(200)); // white highlight
      expect(bottomRight.a, greaterThan(0));
      expect(bottomRight.r, lessThan(60)); // black shadow
      // nothing outside the silhouette
      expect(pixelAt(over, 5, 5).a, 0);
      expect(fx.clone().bevel.enabled, isTrue);
    });

    test('colour overlay fills the silhouette only', () {
      final fx = LayerEffects()
        ..colorOverlay.enabled = true
        ..colorOverlay.color = 0xFF00FF00;
      final over = renderEffectsOver(square(), fx);
      final inside = pixelAt(over, 20, 20);
      expect(inside.g, 255);
      expect(inside.a, 255);
      expect(pixelAt(over, 2, 2).a, 0);
      expect(fx.isEmpty, isFalse);
    });
  });
}
