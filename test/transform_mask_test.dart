import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:multiedy/engine/paint_ops.dart' show pixelAt, setPx;
import 'package:multiedy/engine/selection.dart';
import 'package:multiedy/engine/transform_ops.dart';
import 'package:multiedy/model/document.dart';
import 'package:multiedy/state/editor_controller.dart';
import 'package:material_ui/material_ui.dart' show Offset, Rect;

void main() {
  test('homography identity warp preserves pixels', () {
    final src = img.Image(width: 4, height: 4, numChannels: 4);
    img.fill(src, color: img.ColorRgba8(0, 0, 0, 0));
    setPx(src, 1, 1, (r: 255, g: 0, b: 0, a: 255));
    final dst = img.Image(width: 4, height: 4, numChannels: 4);
    warpPerspectiveInto(dst, src, const Rect.fromLTWH(0, 0, 4, 4), const [
      Offset(0, 0),
      Offset(4, 0),
      Offset(4, 4),
      Offset(0, 4),
    ]);
    expect(pixelAt(dst, 1, 1).r, 255);
    expect(pixelAt(dst, 1, 1).a, 255);
    expect(pixelAt(dst, 3, 3).a, 0);
  });

  test('perspective warp moves corner pixel', () {
    final src = img.Image(width: 4, height: 4, numChannels: 4);
    img.fill(src, color: img.ColorRgba8(0, 0, 0, 0));
    setPx(src, 0, 0, (r: 255, g: 0, b: 0, a: 255));
    final dst = img.Image(width: 6, height: 4, numChannels: 4);
    // TL corner dragged to (2,0): the red corner pixel should land there.
    warpPerspectiveInto(dst, src, const Rect.fromLTWH(0, 0, 4, 4), const [
      Offset(2, 0),
      Offset(6, 0),
      Offset(4, 4),
      Offset(0, 4),
    ]);
    expect(pixelAt(dst, 2, 0).r, greaterThan(150));
    expect(pixelAt(dst, 0, 0).a, 0);
  });

  test('mask hides right half in composite', () {
    final image = img.Image(width: 4, height: 2, numChannels: 4);
    img.fill(image, color: img.ColorRgba8(255, 255, 255, 255));
    final mask = img.Image(width: 4, height: 2, numChannels: 4);
    for (var y = 0; y < 2; y++) {
      for (var x = 0; x < 4; x++) {
        final v = x < 2 ? 255 : 0;
        setPx(mask, x, y, (r: v, g: v, b: v, a: 255));
      }
    }
    final layer = PhotoLayer(id: 'l1', name: 'L', image: image, mask: mask);
    final doc = PhotoDocument(width: 4, height: 2, layers: [layer]);
    final flat = compositeDocument(doc);
    expect(pixelAt(flat, 1, 0).a, 255);
    expect(pixelAt(flat, 3, 0).a, 0);
  });

  test('mask density weakens the mask (Photoshop semantics)', () {
    final image = img.Image(width: 2, height: 1, numChannels: 4);
    img.fill(image, color: img.ColorRgba8(255, 255, 255, 255));
    final mask = img.Image(width: 2, height: 1, numChannels: 4);
    setPx(mask, 0, 0, (r: 0, g: 0, b: 0, a: 255)); // hidden
    setPx(mask, 1, 0, (r: 255, g: 255, b: 255, a: 255)); // visible
    final layer = PhotoLayer(
      id: 'l1',
      name: 'L',
      image: image,
      mask: mask,
      maskDensity: 0.5,
    );
    final doc = PhotoDocument(width: 2, height: 1, layers: [layer]);
    final flat = compositeDocument(doc);
    // Black at 50 % density hides only half; white stays fully visible.
    expect(pixelAt(flat, 0, 0).a, inInclusiveRange(120, 135));
    expect(pixelAt(flat, 1, 0).a, 255);
  });

  test('add mask + brush paints black, eraser paints white', () async {
    final c = EditorController();
    c.setDocument(PhotoDocument.blank(32, 32));
    final layer = c.activeLayer!;
    c.addLayerMask(layer);
    expect(layer.mask, isNotNull);
    expect(c.isEditingMask, isTrue);

    c.commitBrushStroke([const Offset(10, 10)], [1.0], erase: false);
    final dark = pixelAt(layer.mask!, 10, 10);
    expect(dark.r, lessThan(80));

    c.commitBrushStroke([const Offset(10, 10)], [1.0], erase: true);
    final light = pixelAt(layer.mask!, 10, 10);
    expect(light.r, greaterThan(200));
    // No dispose: the controller's async AI-init callback would race it.
  });

  test('transform moves selected pixels, cancel restores', () async {
    final c = EditorController();
    c.setDocument(PhotoDocument.blank(16, 16));
    final layer = c.activeLayer!;
    setPx(layer.image, 2, 2, (r: 255, g: 0, b: 0, a: 255));
    layer.version++;
    c.setSelection(
      SelectionMask.rectangle(16, 16, const Rect.fromLTWH(0, 0, 4, 4)),
    );

    expect(c.beginTransform(const Offset(2, 2)), isTrue);
    expect(c.transformActive, isTrue);
    // Moved out of the layer already (floating).
    expect(pixelAt(layer.image, 2, 2).a, 0);
    c.setTransformQuad([
      for (final p in c.transformQuad) p + const Offset(3, 2),
    ]);
    c.commitTransform();
    expect(c.transformActive, isFalse);
    expect(pixelAt(layer.image, 5, 4).r, 255);
    expect(pixelAt(layer.image, 2, 2).a, 0);

    // Cancel path: selection follows the moved pixels for the re-grab.
    c.setSelection(
      SelectionMask.rectangle(16, 16, const Rect.fromLTWH(3, 2, 4, 4)),
    );
    expect(c.beginTransform(const Offset(5, 4)), isTrue);
    c.setTransformQuad([
      for (final p in c.transformQuad) p + const Offset(2, 0),
    ]);
    c.cancelTransform();
    expect(pixelAt(layer.image, 5, 4).r, 255);
    expect(pixelAt(layer.image, 7, 4).a, 0);
  });
}
