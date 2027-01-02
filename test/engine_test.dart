import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:multiedy/engine/adjustments.dart';
import 'package:multiedy/engine/blend.dart';
import 'package:multiedy/engine/effects.dart';
import 'package:multiedy/engine/paint_ops.dart';
import 'package:multiedy/engine/selection.dart';
import 'package:multiedy/model/document.dart';

void main() {
  group('blend modes', () {
    test('multiply of mid greys', () {
      final out = compositePixel(
        rgba(128, 128, 128),
        rgba(128, 128, 128),
        BlendMode.multiply,
        1,
      );
      // 0.502 * 0.502 * 255 ≈ 64
      expect(out.r, inInclusiveRange(60, 68));
    });

    test('screen with black is identity, with white is white', () {
      final grey = rgba(90, 140, 200);
      expect(compositePixel(grey, rgba(0, 0, 0), BlendMode.screen, 1), grey);
      expect(
        compositePixel(grey, rgba(255, 255, 255), BlendMode.screen, 1).r,
        255,
      );
    });

    test('multiply with white is identity', () {
      final grey = rgba(90, 140, 200);
      expect(
        compositePixel(grey, rgba(255, 255, 255), BlendMode.multiply, 1),
        grey,
      );
    });

    test('opacity 0 returns bottom, transparent top returns bottom', () {
      final bottom = rgba(10, 20, 30, 128);
      expect(
        compositePixel(bottom, rgba(200, 200, 200), BlendMode.multiply, 0),
        bottom,
      );
      expect(
        compositePixel(bottom, rgba(200, 200, 200, 0), BlendMode.multiply, 1),
        bottom,
      );
    });

    test('normal with half opacity blends halfway (opaque bottom)', () {
      final out = compositePixel(
        rgba(0, 0, 0),
        rgba(255, 255, 255),
        BlendMode.normal,
        0.5,
      );
      expect(out.r, inInclusiveRange(126, 129));
      expect(out.a, 255);
    });

    test('overlay and softlight stay in range and differ from normal', () {
      final bottom = rgba(100, 150, 200);
      final top = rgba(200, 120, 40);
      for (final mode in [
        BlendMode.overlay,
        BlendMode.softLight,
        BlendMode.hardLight,
        BlendMode.difference,
        BlendMode.hue,
      ]) {
        final out = compositePixel(bottom, top, mode, 1);
        expect(out.r, inInclusiveRange(0, 255), reason: '$mode');
        expect(out.g, inInclusiveRange(0, 255), reason: '$mode');
        expect(out.b, inInclusiveRange(0, 255), reason: '$mode');
      }
      final diff = compositePixel(bottom, top, BlendMode.difference, 1);
      expect(diff.r, 100); // |100-200|
    });
  });

  group('selection masks', () {
    test('rectangle bounds and fill', () {
      final m = SelectionMask.rectangle(
        20,
        20,
        const Rect.fromLTWH(5, 6, 8, 7),
      );
      expect(m.bounds, const Rect.fromLTWH(5, 6, 8, 7));
      expect(m.alphaAt(5, 6), 255);
      expect(m.alphaAt(4, 6), 0);
      expect(m.alphaAt(12, 12), 255);
      expect(m.alphaAt(13, 12), 0);
    });

    test('ellipse excludes corners', () {
      final m = SelectionMask.ellipse(
        20,
        20,
        const Rect.fromLTWH(2, 2, 16, 16),
      );
      expect(m.alphaAt(10, 10), 255);
      expect(m.alphaAt(2, 2), 0);
      expect(m.alphaAt(0, 0), 0);
    });

    test('polygon lasso fills interior only', () {
      final m = SelectionMask.polygon(30, 30, const [
        Offset(5, 5),
        Offset(25, 5),
        Offset(25, 25),
        Offset(5, 25),
      ]);
      expect(m.alphaAt(15, 15), 255);
      expect(m.alphaAt(2, 2), 0);
      expect(m.alphaAt(29, 15), 0);
    });

    test('invert, combine subtract/intersect, feather softens edge', () {
      final a = SelectionMask.rectangle(
        10,
        10,
        const Rect.fromLTWH(2, 2, 6, 6),
      );
      final b = SelectionMask.rectangle(
        10,
        10,
        const Rect.fromLTWH(5, 2, 3, 6),
      );
      a.combineWith(b, SelectionCombine.subtract);
      expect(a.alphaAt(3, 4), 255);
      expect(a.alphaAt(6, 4), 0);
      a.invert();
      expect(a.alphaAt(6, 4), 255);
      expect(a.alphaAt(3, 4), 0);

      final soft = SelectionMask.rectangle(
        21,
        21,
        const Rect.fromLTWH(5, 5, 11, 11),
      );
      soft.feather(2);
      expect(soft.alphaAt(10, 10), inInclusiveRange(200, 255));
      expect(soft.alphaAt(0, 0), 0);
      expect(soft.alphaAt(15, 10), lessThan(255)); // edge softened
    });

    test('dilate grows, erode shrinks', () {
      final m = SelectionMask.rectangle(
        20,
        20,
        const Rect.fromLTWH(8, 8, 4, 4),
      );
      m.dilate(2);
      expect(m.bounds, const Rect.fromLTWH(6, 6, 8, 8));
      m.erode(2);
      expect(m.bounds, const Rect.fromLTWH(8, 8, 4, 4));
    });
  });

  group('wand / smart select / flood fill', () {
    img.Image twoTone() {
      final im = img.Image(width: 40, height: 20, numChannels: 4);
      for (var y = 0; y < 20; y++) {
        for (var x = 0; x < 40; x++) {
          if (x < 20) {
            im.setPixelRgba(x, y, 200, 30, 30, 255);
          } else {
            im.setPixelRgba(x, y, 30, 30, 200, 255);
          }
        }
      }
      return im;
    }

    test('magic wand selects contiguous similar region only', () {
      final mask = magicWand(twoTone(), const Offset(5, 10), 20);
      expect(mask.alphaAt(0, 10), 255);
      expect(mask.alphaAt(19, 10), 255);
      expect(mask.alphaAt(20, 10), 0);
      expect(mask.alphaAt(39, 10), 0);
    });

    test('smart select follows the tapped side', () {
      final mask = smartSelect(twoTone(), const Offset(35, 10), 32);
      expect(mask.alphaAt(35, 10), 255);
      expect(mask.alphaAt(10, 10), 0);
    });

    test('flood fill paints only the tapped region', () {
      final im = twoTone();
      final n = floodFill(
        im,
        seed: const Offset(5, 5),
        color: rgba(0, 255, 0),
        tolerance: 10,
      );
      expect(n, 400);
      expect(pixelAt(im, 5, 5).g, 255);
      expect(pixelAt(im, 35, 5).b, 200);
    });
  });

  group('adjustments', () {
    test('levels remap black/white points', () {
      final lv = LevelsAdjustment()
        ..inBlack = 50
        ..inWhite = 200;
      expect(lv.map(50), 0);
      expect(lv.map(200), 255);
      expect(lv.map(0), 0);
      expect(lv.map(255), 255);
      expect(lv.map(125), inInclusiveRange(124, 128));
    });

    test('curve is smooth, passes its points and does not overshoot', () {
      final c = CurvesAdjustment(const [
        Offset(0, 0),
        Offset(0.25, 0.6),
        Offset(0.6, 0.65),
        Offset(1, 1),
      ]);
      final y = c.evaluator();
      for (final p in c.points) {
        expect(y(p.dx), closeTo(p.dy, 1e-9));
      }
      // no corner: the slope is the same on both sides of a point
      const e = 1e-5;
      for (final x in [0.25, 0.6]) {
        final left = (y(x) - y(x - e)) / e, right = (y(x + e) - y(x)) / e;
        expect(left, closeTo(right, 0.01));
      }
      final lut = c.buildLut();
      for (var i = 1; i < 256; i++) {
        expect(lut[i], greaterThanOrEqualTo(lut[i - 1]));
      }
      // it bends between points instead of going straight
      expect(y(0.125), greaterThan(0.33));
      // a peak stays the highest place
      final peak = CurvesAdjustment(const [
        Offset(0, 0),
        Offset(0.5, 0.8),
        Offset(1, 0.2),
      ]).evaluator();
      for (var i = 0; i <= 100; i++) {
        expect(peak(i / 100), lessThanOrEqualTo(0.8 + 1e-9));
      }
    });

    test('identity curves lut is identity', () {
      final lut = CurvesAdjustment().buildLut();
      for (var i = 0; i < 256; i++) {
        expect(lut[i], i);
      }
    });

    test('S-curve darkens shadows and brightens highlights', () {
      final lut = CurvesAdjustment.preset('S-Curve').buildLut();
      expect(lut[64], lessThan(64));
      expect(lut[192], greaterThan(192));
      expect(lut[0], 0);
      expect(lut[255], 255);
    });

    test('warm temperature raises red, lowers blue', () {
      final warm = ToneAdjustment()..temperature = 1;
      final out = warm.apply(rgba(128, 128, 128));
      expect(out.r, greaterThan(128));
      expect(out.b, lessThan(128));
    });

    test('applyAdjustments respects mask', () {
      final im = img.Image(width: 4, height: 1, numChannels: 4);
      for (var x = 0; x < 4; x++) {
        im.setPixelRgba(x, 0, 128, 128, 128, 255);
      }
      final mask = SelectionMask(4, 1, Uint8List.fromList([255, 0, 0, 0]));
      applyAdjustments(im, tone: ToneAdjustment()..exposure = 1, mask: mask);
      expect(pixelAt(im, 0, 0).r, 255);
      expect(pixelAt(im, 1, 0).r, 128);
    });
  });

  group('gradient & brush', () {
    test('linear gradient midpoint colour', () {
      final im = img.Image(width: 11, height: 1, numChannels: 4);
      applyGradient(
        im,
        start: const Offset(0, 0),
        end: const Offset(10, 0),
        kind: GradientKind.linear,
        stops: const [
          (pos: 0.0, argb: 0xFF000000),
          (pos: 1.0, argb: 0xFFFFFFFF),
        ],
        blend: BlendMode.normal,
        opacity: 1,
      );
      expect(pixelAt(im, 0, 0).r, 0);
      expect(pixelAt(im, 5, 0).r, inInclusiveRange(120, 135));
      expect(pixelAt(im, 10, 0).r, 255);
    });

    test('radial gradient fades with distance from start', () {
      final im = img.Image(width: 21, height: 21, numChannels: 4);
      applyGradient(
        im,
        start: const Offset(10, 10),
        end: const Offset(20, 10),
        kind: GradientKind.radial,
        stops: const [
          (pos: 0.0, argb: 0xFFFF0000),
          (pos: 1.0, argb: 0xFF0000FF),
        ],
        blend: BlendMode.normal,
        opacity: 1,
      );
      expect(pixelAt(im, 10, 10).r, 255);
      expect(pixelAt(im, 20, 10).b, 255);
    });

    test('brush dab paints centre, eraser reduces alpha', () {
      final im = img.Image(width: 21, height: 21, numChannels: 4);
      drawStroke(
        im,
        const [Offset(10, 10)],
        radius: 5,
        hardness: 1,
        color: rgba(255, 0, 0),
        opacity: 1,
      );
      expect(pixelAt(im, 10, 10).a, 255);
      expect(pixelAt(im, 10, 10).r, 255);
      drawStroke(
        im,
        const [Offset(10, 10)],
        radius: 5,
        hardness: 1,
        color: rgba(255, 0, 0),
        opacity: 1,
        erase: true,
      );
      expect(pixelAt(im, 10, 10).a, lessThan(40));
    });

    test('one stroke never goes above the brush opacity', () {
      // there and back over the same line
      const line = [Offset(10, 15), Offset(50, 15), Offset(10, 15)];
      final im = img.Image(width: 60, height: 30, numChannels: 4);
      void stroke({bool erase = false, double hardness = 1}) => drawStroke(
        im,
        line,
        radius: 6,
        hardness: hardness,
        color: rgba(255, 0, 0),
        opacity: 0.6,
        erase: erase,
      );
      stroke();
      for (var x = 8; x <= 52; x++) {
        expect(pixelAt(im, x, 15).a, 153);
      }
      stroke(erase: true);
      expect(pixelAt(im, 30, 15).a, closeTo(61, 1));
      img.fill(im, color: img.ColorRgba8(0, 0, 0, 0));
      stroke(hardness: 0);
      for (final p in im) {
        expect(p.a, lessThanOrEqualTo(153));
      }
      expect(pixelAt(im, 30, 15).a, greaterThan(140));
    });
  });

  group('document operations', () {
    PhotoDocument makeDoc() {
      final doc = PhotoDocument.blank(20, 20, title: 'T');
      final im = doc.layers.single.image;
      for (var y = 0; y < 20; y++) {
        for (var x = 0; x < 20; x++) {
          im.setPixelRgba(x, y, 200, 100, 50, 255);
        }
      }
      return doc;
    }

    test('copy selection to new layer keeps source, cut removes it', () {
      final doc = makeDoc();
      final src = doc.layers.single;
      final mask = SelectionMask.rectangle(
        20,
        20,
        const Rect.fromLTWH(5, 5, 6, 6),
      );

      final copied = extractSelectionToNewLayer(doc, src, mask);
      expect(doc.layers.length, 2);
      expect(doc.layers[1].id, copied.id);
      expect(pixelAt(copied.image, 7, 7).a, 255);
      expect(pixelAt(copied.image, 0, 0).a, 0);
      expect(pixelAt(src.image, 7, 7).a, 255); // copy leaves source

      extractSelectionToNewLayer(doc, src, mask, cut: true);
      expect(doc.layers.length, 3);
      expect(pixelAt(src.image, 7, 7).a, 0); // cut removes
      expect(pixelAt(doc.layers.last.image, 7, 7).r, 200);
    });

    test('delete selection clears alpha, fill paints colour', () {
      final doc = makeDoc();
      final layer = doc.layers.single;
      final mask = SelectionMask.rectangle(
        20,
        20,
        const Rect.fromLTWH(0, 0, 10, 20),
      );
      deleteSelectionPixels(layer, mask);
      expect(pixelAt(layer.image, 5, 10).a, 0);
      expect(pixelAt(layer.image, 15, 10).a, 255);

      fillSelection(layer, mask, rgba(0, 200, 0));
      expect(pixelAt(layer.image, 5, 10).g, 200);
      expect(pixelAt(layer.image, 15, 10).r, 200);
    });

    test('composite respects visibility and opacity', () {
      final doc = makeDoc();
      final top = PhotoLayer(
        id: newLayerId(),
        name: 'top',
        image: img.Image(width: 20, height: 20, numChannels: 4),
        opacity: 0.5,
      );
      for (var y = 0; y < 20; y++) {
        for (var x = 0; x < 20; x++) {
          top.image.setPixelRgba(x, y, 0, 0, 255, 255);
        }
      }
      doc.layers.add(top);
      var flat = compositeDocument(doc);
      // Half blue over (200,100,50): r ≈ 100, b ≈ 153
      expect(pixelAt(flat, 5, 5).r, inInclusiveRange(90, 110));
      expect(pixelAt(flat, 5, 5).b, inInclusiveRange(140, 165));

      top.visible = false;
      flat = compositeDocument(doc);
      expect(pixelAt(flat, 5, 5), rgba(200, 100, 50));
    });

    test('merge down bakes upper into lower', () {
      final doc = makeDoc();
      final bottom = doc.layers.single;
      final top = PhotoLayer(
        id: newLayerId(),
        name: 'top',
        image: img.Image(width: 20, height: 20, numChannels: 4),
      );
      top.image.setPixelRgba(5, 5, 0, 255, 0, 255);
      doc.layers.add(top);
      expect(mergeLayerDown(doc, top.id), isTrue);
      expect(doc.layers.length, 1);
      expect(pixelAt(bottom.image, 5, 5).g, 255);
      expect(pixelAt(bottom.image, 6, 6).r, 200);
    });
  });

  group('layer effects', () {
    test('drop shadow appears offset behind content', () {
      final im = img.Image(width: 40, height: 40, numChannels: 4);
      for (var y = 10; y < 30; y++) {
        for (var x = 10; x < 30; x++) {
          im.setPixelRgba(x, y, 255, 255, 255, 255);
        }
      }
      final fx = LayerEffects()
        ..shadow.enabled = true
        ..shadow.opacity = 1
        ..shadow.blur = 0
        ..shadow.offsetX = 8
        ..shadow.offsetY = 0;
      final under = renderEffectsUnder(im, fx);
      expect(pixelAt(under, 35, 20).a, greaterThan(200)); // shifted silhouette
      expect(pixelAt(under, 2, 2).a, 0);
    });

    test('outer glow surrounds silhouette, inner glow stays inside', () {
      final im = img.Image(width: 40, height: 40, numChannels: 4);
      for (var y = 12; y < 28; y++) {
        for (var x = 12; x < 28; x++) {
          im.setPixelRgba(x, y, 128, 128, 128, 255);
        }
      }
      final fx = LayerEffects()
        ..outerGlow.enabled = true
        ..outerGlow.opacity = 1
        ..outerGlow.size = 10
        ..innerGlow.enabled = true
        ..innerGlow.opacity = 1
        ..innerGlow.size = 4
        ..innerGlow.choke = 0;
      final under = renderEffectsUnder(im, fx);
      expect(pixelAt(under, 9, 20).a, greaterThan(0)); // just outside edge
      // Far corner: only the faint tail of the blur may reach it.
      expect(pixelAt(under, 2, 2).a, lessThan(40));
      final over = renderEffectsOver(im, fx);
      expect(pixelAt(over, 13, 20).a, greaterThan(0)); // inside near edge
      expect(
        pixelAt(over, 20, 20).a,
        inInclusiveRange(0, 60),
      ); // centre mostly clear
      expect(pixelAt(over, 2, 2).a, 0);
    });

    test('outside stroke ring is drawn behind content', () {
      final im = img.Image(width: 40, height: 40, numChannels: 4);
      for (var y = 12; y < 28; y++) {
        for (var x = 12; x < 28; x++) {
          im.setPixelRgba(x, y, 255, 255, 255, 255);
        }
      }
      final fx = LayerEffects()
        ..stroke.enabled = true
        ..stroke.size = 3
        ..stroke.color = 0xFFFF0000
        ..stroke.opacity = 1
        ..stroke.position = StrokePosition.outside;
      final under = renderEffectsUnder(im, fx);
      expect(pixelAt(under, 10, 20).r, 255); // ring outside (x<12)
      expect(pixelAt(under, 20, 20).a, 0); // no under-stroke inside
    });
  });
}
