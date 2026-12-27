import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect, Size;

import 'package:flutter/widgets.dart' show ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:multiedy/ai/edge_refiner.dart';
import 'package:multiedy/engine/background.dart';
import 'package:multiedy/engine/compositor.dart';
import 'package:multiedy/engine/matte.dart';
import 'package:multiedy/engine/paint_ops.dart';
import 'package:multiedy/engine/selection.dart';
import 'package:multiedy/main.dart';
import 'package:multiedy/model/document.dart';
import 'package:multiedy/state/editor_controller.dart';
import 'package:multiedy/ui/color_swatches.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _size = 160;

/// Dark disc with a soft edge in front of a bright wall, and its true alpha.
(img.Image, Uint8List) _scene() {
  final image = img.Image(width: _size, height: _size, numChannels: 4);
  final alpha = Uint8List(_size * _size);
  for (final p in image) {
    final d = (Offset(p.x + .5, p.y + .5) - const Offset(80, 80)).distance;
    final a = ((56 - d) / 12).clamp(0.0, 1.0);
    alpha[p.y * _size + p.x] = (a * 255).round();
    int mix(int f, int b) => (f * a + b * (1 - a)).round();
    p.setRgba(mix(60, 240), mix(40, 240), mix(30, 230), 255);
  }
  return (image, alpha);
}

void main() {
  group('replace background', () {
    final (photo, alpha) = _scene();

    test('soft edges lose the light of the old background', () {
      BackgroundParts run(bool clean) => replaceBackground(
        photo,
        alpha,
        BackgroundSettings(argb: 0xFF101820, cleanEdges: clean, match: 0),
      );
      double worst(img.Image subject) {
        var w = 0.0;
        for (final p in subject) {
          final a = alpha[p.y * _size + p.x];
          if (a < 13 || a > 242) continue;
          w = math.max(w, (p.r - 60).abs() * a / 255);
        }
        return w;
      }

      expect(worst(run(false).subject), greaterThan(40));
      expect(worst(run(true).subject), lessThan(6));
      // solid and hidden pixels are the original ones
      final s = run(true).subject;
      expect(pixelAt(s, 80, 80), pixelAt(photo, 80, 80));
      expect(pixelAt(s, 2, 2), pixelAt(photo, 2, 2));
    });

    test('the blurred photo holds nothing of the subject', () {
      final parts = replaceBackground(
        photo,
        alpha,
        const BackgroundSettings(kind: BackgroundKind.blurredPhoto, blur: 6),
      );
      for (final p in parts.background!) {
        expect(p.r, greaterThan(225));
        expect(p.a, 255);
      }
    });

    test('a picture covers the canvas, light follows it within limits', () {
      final wide = img.Image(width: 400, height: 50, numChannels: 3);
      img.fill(wide, color: img.ColorRgb8(255, 150, 60));
      final parts = replaceBackground(
        photo,
        alpha,
        const BackgroundSettings(kind: BackgroundKind.picture, match: 1),
        picture: wide,
      );
      expect(parts.background!.width, _size);
      expect(parts.background!.height, _size);
      expect(pixelAt(parts.background!, 0, _size - 1).a, 255);
      expect(parts.temperature, inInclusiveRange(0.01, 0.6));
      expect(parts.exposure, inInclusiveRange(0.01, 0.7));
    });

    test('layers, undo and the way back through the mask', () async {
      final c = EditorController(
        initial: PhotoDocument(
          width: _size,
          height: _size,
          title: 't',
          layers: [
            PhotoLayer(id: 'p', name: 'Photo', image: img.Image.from(photo)),
          ],
        ),
      );
      addTearDown(c.dispose);
      expect(c.subjectAlpha(), isNull);
      c.setSelection(
        SelectionMask(_size, _size, Uint8List.fromList(alpha)),
        applyFeather: false,
      );
      final original = c.activeLayer!;
      final subject = await c.replaceActiveBackground(
        const BackgroundSettings(argb: 0xFF0000FF, match: 0.5),
      );
      expect(c.activeLayer, subject);
      expect(original.visible, isFalse);
      expect(c.hasSelection, isFalse);
      final names = [for (final l in c.doc.layers) l.name];
      expect(names.sublist(names.length - 3), [
        'New background',
        'Subject',
        'Match light',
      ]);
      final flat = compositeDocument(c.doc);
      expect(pixelAt(flat, 3, 3), (r: 0, g: 0, b: 255, a: 255));
      expect(pixelAt(flat, 80, 80).r, greaterThan(20));
      expect(c.selectLayerShape(), isTrue);
      expect(c.selection!.alphaAt(80, 80), 255);
      expect(c.selection!.alphaAt(3, 3), 0);
      c.undo();
      c.undo();
      expect(c.doc.layers.where((l) => l.name == 'Subject'), isEmpty);
    });
  });

  group('refine edges in two rounds', () {
    test('wall seen between strands is asked about again', () {
      // dark subject up to x = 100, a bright gap inside it near the edge
      final image = img.Image(width: 200, height: 120, numChannels: 4);
      final coarse = Uint8List(200 * 120);
      for (final p in image) {
        final inside = p.x < 100;
        final gap = p.x > 84 && p.x < 98 && p.y > 50 && p.y < 60;
        final lone = p.x > 40 && p.x < 46 && p.y > 50 && p.y < 56;
        final v = inside && !gap && !lone ? 40 : 230;
        p.setRgba(v, v, v, 255);
        coarse[p.y * 200 + p.x] = inside ? 255 : 0;
      }
      final tri = detailTrimap(image, coarse);
      int at(int x, int y) => tri[y * 200 + x];
      expect(at(10, 10), 255);
      expect(at(190, 10), 0);
      expect(at(100, 10), 128);
      expect(at(90, 10), 255);
      expect(at(88, 55), 128); // the gap touches the edge
      expect(at(43, 53), 255); // a bright spot far inside does not
    });

    test('full resolution windows cover the edge and join smoothly', () async {
      const n = 700;
      final image = img.Image(width: n, height: n, numChannels: 4);
      for (final p in image) {
        final d =
            (Offset(p.x + .5, p.y + .5) - const Offset(350, 350)).distance;
        // rays like strands, finer than the reduced first round can show
        final ray = (math.atan2(p.y - 350, p.x - 350) * 60).round().isEven;
        final v = d < 250 || d < 262 && ray ? 20 : 235;
        p.setRgba(v, v, v, 255);
      }
      final sizes = <(int, int)>[];
      final progress = <double>[];
      final out = await refineSelectionEdges(
        image,
        SelectionMask.ellipse(n, n, const Rect.fromLTRB(100, 100, 600, 600)),
        band: 12,
        maxSide: 200,
        tile: 300,
        onProgress: progress.add,
        pass: (rgba, tri, w, h) async {
          sizes.add((w, h));
          return Float32List.fromList([
            for (var i = 0; i < w * h; i++) 1 - rgba[i * 4] / 255,
          ]);
        },
      );
      expect(sizes.first.$1, lessThanOrEqualTo(200));
      expect(sizes.skip(1).toSet(), {(300, 300)});
      expect(sizes.length, inInclusiveRange(5, 17));
      expect(progress.last, closeTo(0.95, 0.01));
      var wrong = 0;
      for (final p in image) {
        final want = p.r < 100 ? 255 : 0;
        if ((out.alphaAt(p.x, p.y) - want).abs() > 60) wrong++;
      }
      expect(wrong, 0);
    });

    test('wall colour inside the open band goes, highlights stay', () {
      final image = img.Image(width: 200, height: 120, numChannels: 4);
      final alpha = Uint8List(200 * 120);
      for (final p in image) {
        final wall = p.x >= 100 || p.x > 90 && p.y > 40 && p.y < 80;
        final shine = p.x > 90 && p.x < 100 && p.y > 90 && p.y < 100;
        final v = wall
            ? 230
            : shine
            ? 130
            : 40;
        p.setRgba(v, v, v, 255);
        alpha[p.y * 200 + p.x] = p.x >= 100
            ? 0
            : wall
            ? 200
            : 255;
      }
      final tri = Uint8List.fromList([
        for (var i = 0; i < alpha.length; i++)
          i % 200 < 80
              ? 255
              : i % 200 < 120
              ? 128
              : 0,
      ]);
      limitByColor(image, alpha, tri);
      expect(alpha[60 * 200 + 94], lessThan(80));
      expect(alpha[95 * 200 + 95], 255);
      expect(alpha[20 * 200 + 94], 255);
      expect(alpha[20 * 200 + 20], 255);
    });

    test('specks away from the tapped object are dropped', () {
      final m =
          SelectionMask.rectangle(60, 60, const Rect.fromLTWH(5, 5, 30, 30))
            ..combineWith(
              SelectionMask.rectangle(
                60,
                60,
                const Rect.fromLTWH(50, 50, 4, 4),
              ),
              SelectionCombine.add,
            )
            ..combineWith(
              SelectionMask.rectangle(
                60,
                60,
                const Rect.fromLTWH(5, 45, 20, 10),
              ),
              SelectionCombine.add,
            );
      m.dropSpecks(10, 10);
      expect(m.alphaAt(51, 51), 0);
      expect(m.alphaAt(10, 50), 255); // a large part, hidden behind something
      expect(m.alphaAt(20, 20), 255);
    });

    test('without time for windows the first round is used', () async {
      final (photo, alpha) = _scene();
      var passes = 0;
      final out = await refineSelectionEdges(
        photo,
        SelectionMask(_size, _size, alpha),
        band: 8,
        budget: Duration.zero,
        pass: (rgba, tri, w, h) async {
          passes++;
          return Float32List.fromList([
            for (var i = 0; i < w * h; i++) 1 - rgba[i * 4 + 1] / 240,
          ]);
        },
      );
      expect(passes, 1);
      expect(out.alphaAt(80, 80), 255);
      expect(out.alphaAt(3, 3), 0);
    });
  });

  testWidgets('the dialog fits a phone and makes the layers', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MultiedyApp(editorOnly: true));
    await tester.pump(const Duration(milliseconds: 500));
    final c = tester
        .widget<ColorSwatches>(find.byType(ColorSwatches))
        .controller;
    Future<void> settle() async {
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> open() async {
      final menu = find.byKey(const ValueKey('menu.Image'));
      await tester.ensureVisible(menu);
      await settle();
      await tester.tap(menu);
      await settle();
      await tester.tap(find.text('Replace background…').last);
      await settle();
    }

    await open();
    expect(find.byKey(const ValueKey('backgroundPreview')), findsNothing);
    expect(find.textContaining('Select the person'), findsOneWidget);
    c.setSelection(
      SelectionMask.rectangle(
        c.doc.width,
        c.doc.height,
        Rect.fromLTWH(10, 10, c.doc.width / 2, c.doc.height / 2),
      ),
    );
    await settle();
    await open();
    expect(find.byKey(const ValueKey('backgroundPreview')), findsOneWidget);
    final blue = find.byKey(const ValueKey('background.#2F6FDE'));
    await tester.ensureVisible(blue);
    await tester.tap(blue);
    await settle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Apply'));
    await settle();
    await settle();
    expect(c.activeLayer!.name, 'Subject');
    expect(
      pixelAt(compositeDocument(c.doc), c.doc.width - 2, c.doc.height - 2),
      (r: 0x2F, g: 0x6F, b: 0xDE, a: 255),
    );
  });
}
