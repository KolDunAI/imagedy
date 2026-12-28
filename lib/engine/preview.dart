import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../model/document.dart';
import 'compositor.dart';
import 'effects.dart';

/// Composites a document at a fraction of its size, for a quick picture
/// while a slider is dragged. The reduced layers are kept between calls, so
/// only the blending itself is repeated.
class PreviewCompositor {
  Map<img.Image, (int, int, img.Image)> _small = Map.identity();

  /// The picture of [doc] with every [step]-th pixel (1 = full size).
  img.Image render(PhotoDocument doc, int step) {
    if (step <= 1) return compositeDocument(doc);
    final used = Map<img.Image, (int, int, img.Image)>.identity();

    img.Image reduce(img.Image src, int version) {
      final hit = _small[src];
      final out = hit != null && hit.$1 == version && hit.$2 == step
          ? hit.$3
          : _everyNth(src, step);
      used[src] = (version, step, out);
      return out;
    }

    PhotoLayer small(PhotoLayer l) => PhotoLayer(
      id: l.id,
      name: l.name,
      image: l.hasPixels ? reduce(l.image, l.version) : l.image,
      kind: l.kind,
      opacity: l.opacity,
      blend: l.blend,
      visible: l.visible,
      mask: l.mask == null ? null : reduce(l.mask!, l.version),
      maskEnabled: l.maskEnabled,
      maskDensity: l.maskDensity,
      children: l.children?.map(small).toList(),
      adjustment: l.adjustment,
      passThrough: l.passThrough,
      clippedToPrevious: l.clippedToPrevious,
      effects: l.effects.isEmpty ? l.effects : _scaled(l.effects, step),
    );

    final picture = compositeDocument(
      PhotoDocument(
        width: _count(doc.width, step),
        height: _count(doc.height, step),
        layers: [for (final l in doc.layers) small(l)],
      ),
    );
    _small = used;
    return picture;
  }

  /// Forget the reduced layers.
  void clear() => _small = Map.identity();

  static int _count(int size, int step) => (size + step - 1) ~/ step;

  static img.Image _everyNth(img.Image src, int step) {
    final bytes = rgbaBytes(src);
    final w = _count(src.width, step), h = _count(src.height, step);
    final out = Uint8List(w * h * 4);
    var o = 0;
    for (var y = 0; y < src.height; y += step) {
      var i = y * src.width * 4;
      for (var x = 0; x < w; x++) {
        out[o] = bytes[i];
        out[o + 1] = bytes[i + 1];
        out[o + 2] = bytes[i + 2];
        out[o + 3] = bytes[i + 3];
        o += 4;
        i += step * 4;
      }
    }
    return imageFromRgba(w, h, out);
  }

  /// Sizes of the layer styles are in pixels, so they shrink too.
  static LayerEffects _scaled(LayerEffects fx, int step) {
    final s = fx.clone();
    s.stroke.size /= step;
    s.shadow
      ..blur /= step
      ..offsetX /= step
      ..offsetY /= step;
    s.outerGlow.size /= step;
    s.innerGlow.size /= step;
    s.bevel.size /= step;
    return s;
  }
}
