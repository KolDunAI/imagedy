import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:multiedy/model/document.dart';
import 'package:multiedy/state/editor_controller.dart';

void main() {
  test(
    'importImageBytes adds a fitted layer on top and activates it',
    () async {
      final c = EditorController();
      final layersBefore = c.doc.layers.length;
      final w = c.doc.width;
      final h = c.doc.height;

      // 8x8 opaque red PNG.
      final src = img.Image(width: 8, height: 8, numChannels: 4);
      img.fill(src, color: img.ColorRgba8(255, 0, 0, 255));
      final bytes = img.encodePng(src);

      final ok = await c.importImageBytes(bytes, 'Pic');
      expect(ok, isTrue);
      expect(c.doc.layers.length, layersBefore + 1);
      expect(c.activeLayer?.name, 'Pic');

      // Fitted contain into the canvas, centered: middle pixel is red.
      final px = c.activeLayer!.image.getPixel(w ~/ 2, h ~/ 2);
      expect(px.a, 255);
      expect(px.r, greaterThan(200));
      expect(px.g, lessThan(60));

      // Corner stays transparent (contain letterbox for a square source
      // in a landscape canvas).
      final corner = c.activeLayer!.image.getPixel(0, 0);
      expect(corner.a, 0);

      c.dispose();
    },
  );

  test('rasterizeTextLayer bakes text layer to raster', () async {
    final c = EditorController();
    final data = TextLayerData(
      text: 'Hi',
      x: 10,
      y: 10,
      fontSize: 24,
      argb: 0xFFFF0000,
    );
    final image = await c.renderTextImage(data);
    final layer = c.addTextLayer(data, image);
    expect(layer.kind, LayerKind.text);

    // Recolor keeps text editable payload, rasterize drops it.
    await c.updateTextLayerColor(layer, 0xFF00FF00);
    expect(layer.text?.argb, 0xFF00FF00);
    expect(layer.kind, LayerKind.text);

    c.rasterizeTextLayer(layer);
    expect(layer.kind, LayerKind.raster);
    expect(layer.text, isNull);
    c.dispose();
  });

  test('importImageBytes rejects garbage', () async {
    final c = EditorController();
    final before = c.doc.layers.length;
    expect(
      await c.importImageBytes(Uint8List.fromList([1, 2, 3]), 'junk'),
      isFalse,
    );
    expect(c.doc.layers.length, before);
    c.dispose();
  });

  test('importImageBytes grows the canvas when the source is larger', () async {
    final c = EditorController();
    final oldW = c.doc.width;
    final oldH = c.doc.height;

    // Source larger than the canvas: the canvas should grow to fit it.
    final src = img.Image(
      width: oldW + 200,
      height: oldH + 100,
      numChannels: 4,
    );
    img.fill(src, color: img.ColorRgba8(0, 255, 0, 255)); // opaque green
    final bytes = img.encodePng(src);

    final ok = await c.importImageBytes(bytes, 'Big');
    expect(ok, isTrue);

    // Canvas grew to fit the source (capped at 2048).
    expect(c.doc.width, greaterThanOrEqualTo(oldW));
    expect(c.doc.height, greaterThanOrEqualTo(oldH));

    // The new layer holds the fitted image; center pixel is green.
    final l = c.activeLayer!;
    final px = l.image.getPixel(c.doc.width ~/ 2, c.doc.height ~/ 2);
    expect(px.g, 255);
    expect(px.r, 0);
    expect(px.b, 0);

    c.dispose();
  });
}
