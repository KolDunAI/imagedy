import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../model/document.dart';
import 'blend.dart';
import 'effects.dart';

/// Photoshop-style layer compositing on raw RGBA byte buffers
/// (non-premultiplied, 4 bytes per pixel, full canvas size).
///
/// Semantics:
/// * A container (document root or a group) is walked bottom → top.
/// * **Adjustment layers** recolour everything already composited below
///   them in the same container. Inside a pass-through group (the default)
///   that includes the layers under the group too, like Photoshop.
/// * **Groups** are either pass-through (children composite straight onto
///   the stack below; group opacity/mask fade the result) or isolated
///   (children render into their own buffer, which is then blended with
///   the group's blend mode and opacity).
/// * **Clipping masks**: a run of `clippedToPrevious` layers is clipped to
///   the first unclipped item below it (layer *or group*). The base renders
///   isolated; clipped layers blend "atop" it — they only show where the
///   base has alpha, and clipped adjustment layers recolour only the base.
///   The whole clip group then blends onto the stack with the base's
///   blend mode and opacity. A clipped layer at the bottom of its
///   container has no base and is drawn normally.

/// Read-only RGBA bytes of [image] (converted when the image is not
/// 8-bit RGBA). Never mutate the result: it may alias the image buffer.
Uint8List rgbaBytes(img.Image image) {
  if (image.format == img.Format.uint8 &&
      image.numChannels == 4 &&
      image.data != null) {
    return image.data!.toUint8List();
  }
  return image.getBytes(order: img.ChannelOrder.rgba);
}

/// Wrap RGBA bytes as an image (no copy).
img.Image imageFromRgba(int width, int height, Uint8List bytes) =>
    img.Image.fromBytes(
      width: width,
      height: height,
      bytes: bytes.buffer,
      bytesOffset: bytes.offsetInBytes,
      numChannels: 4,
    );

/// Mask strength (0..1) per pixel for [layer], or null when it has no
/// active mask. Photoshop density: 1 − density·(1 − luminance).
Float32List? maskFactors(PhotoLayer layer, int width, int height) {
  final mask = layer.maskEnabled ? layer.mask : null;
  if (mask == null) return null;
  final density = layer.maskDensity.clamp(0.0, 1.0);
  final m = rgbaBytes(mask);
  final out = Float32List(width * height);
  final mw = mask.width, mh = mask.height;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      double lum = 1;
      if (x < mw && y < mh) {
        final i = (y * mw + x) * 4;
        lum = (m[i] + m[i + 1] + m[i + 2]) / 765.0;
      }
      out[y * width + x] = 1 - density * (1 - lum);
    }
  }
  return out;
}

/// Blend [src] onto [dst] in place with [mode] and [opacity]
/// (W3C source-over with blending; fast path for Normal).
void blendInto(Uint8List dst, Uint8List src, BlendMode mode, double opacity) {
  final op = opacity.clamp(0.0, 1.0);
  if (op <= 0) return;
  final n = dst.length;
  if (mode == BlendMode.normal) {
    for (var i = 0; i < n; i += 4) {
      final sa = src[i + 3];
      if (sa == 0) continue;
      final as_ = sa / 255.0 * op;
      final ab = dst[i + 3] / 255.0;
      final ao = as_ + ab * (1 - as_);
      if (ao <= 0) continue;
      final kb = ab * (1 - as_);
      dst[i] = ((src[i] * as_ + dst[i] * kb) / ao).round();
      dst[i + 1] = ((src[i + 1] * as_ + dst[i + 1] * kb) / ao).round();
      dst[i + 2] = ((src[i + 2] * as_ + dst[i + 2] * kb) / ao).round();
      dst[i + 3] = (ao * 255).round();
    }
    return;
  }
  for (var i = 0; i < n; i += 4) {
    final sa = src[i + 3];
    if (sa == 0) continue;
    final r = compositePixel(
      (r: dst[i], g: dst[i + 1], b: dst[i + 2], a: dst[i + 3]),
      (r: src[i], g: src[i + 1], b: src[i + 2], a: sa),
      mode,
      op,
    );
    dst[i] = r.r;
    dst[i + 1] = r.g;
    dst[i + 2] = r.b;
    dst[i + 3] = r.a;
  }
}

/// "Source-atop" blend used by clipping masks: [src] only affects pixels
/// where [dst] already has alpha, and [dst] alpha is kept unchanged.
void blendAtop(Uint8List dst, Uint8List src, BlendMode mode, double opacity) {
  final op = opacity.clamp(0.0, 1.0);
  if (op <= 0) return;
  final n = dst.length;
  for (var i = 0; i < n; i += 4) {
    final da = dst[i + 3];
    final sa = src[i + 3];
    if (da == 0 || sa == 0) continue;
    if (mode == BlendMode.normal) {
      final t = sa / 255.0 * op;
      dst[i] = (dst[i] + (src[i] - dst[i]) * t).round();
      dst[i + 1] = (dst[i + 1] + (src[i + 1] - dst[i + 1]) * t).round();
      dst[i + 2] = (dst[i + 2] + (src[i + 2] - dst[i + 2]) * t).round();
      continue;
    }
    // Over an opaque backdrop the W3C equation reduces to
    // Co = αs·B(Cb,Cs) + (1−αs)·Cb — exactly the atop colour.
    final r = compositePixel(
      (r: dst[i], g: dst[i + 1], b: dst[i + 2], a: 255),
      (r: src[i], g: src[i + 1], b: src[i + 2], a: sa),
      mode,
      op,
    );
    dst[i] = r.r;
    dst[i + 1] = r.g;
    dst[i + 2] = r.b;
  }
}

/// dst = before + (dst − before)·t, per pixel t = [opacity]·mask.
void _fadeFrom(
  Uint8List dst,
  Uint8List before,
  double opacity,
  Float32List? mask,
) {
  final n = dst.length;
  for (var i = 0, p = 0; i < n; i += 4, p++) {
    final t = opacity * (mask == null ? 1.0 : mask[p]);
    if (t >= 1) continue;
    for (var k = 0; k < 4; k++) {
      final b = before[i + k];
      dst[i + k] = (b + (dst[i + k] - b) * t).round();
    }
  }
}

void _applyMaskToAlpha(Uint8List buf, Float32List? mask) {
  if (mask == null) return;
  for (var i = 0, p = 0; i < buf.length; i += 4, p++) {
    final a = buf[i + 3];
    if (a == 0) continue;
    buf[i + 3] = (a * mask[p]).round();
  }
}

/// Colours remembered by [applyAdjustmentLayer], a power of two.
const _kept = 1 << 16;

/// Recolour [buf] in place with [layer]'s adjustment settings. Alpha is
/// never changed. Strength per pixel = layer opacity × mask; the layer's
/// blend mode decides how the corrected colour mixes with the original.
void applyAdjustmentLayer(
  Uint8List buf,
  PhotoLayer layer,
  int width,
  int height,
) {
  final s = layer.adjustment;
  if (s == null || s.isIdentity) return;
  final opacity = layer.opacity.clamp(0.0, 1.0);
  if (opacity <= 0) return;
  final mask = maskFactors(layer, width, height);
  final map = s.buildMap();
  final mode = layer.blend;
  final n = buf.length;
  // Photos repeat their colours: each one is worked out once and kept until
  // another colour takes its place. 0 = empty, else 1 + colour.
  final keys = Uint32List(_kept), values = Uint32List(_kept);
  for (var i = 0, p = 0; i < n; i += 4, p++) {
    final a = buf[i + 3];
    if (a == 0) continue;
    final m = mask == null ? 1.0 : mask[p];
    if (m <= 0) continue;
    final or = buf[i], og = buf[i + 1], ob = buf[i + 2];
    final color = or << 16 | og << 8 | ob;
    final slot = (color ^ color >> 9) & (_kept - 1);
    if (keys[slot] != color + 1) {
      keys[slot] = color + 1;
      values[slot] = map(or, og, ob);
    }
    final to = values[slot];
    final r = to >> 16, g = (to >> 8) & 255, b = to & 255;
    if (mode == BlendMode.normal) {
      final t = opacity * m;
      buf[i] = (or + (r - or) * t).round();
      buf[i + 1] = (og + (g - og) * t).round();
      buf[i + 2] = (ob + (b - ob) * t).round();
    } else {
      final out = compositePixel(
        (r: or, g: og, b: ob, a: 255),
        (r: r, g: g, b: b, a: (255 * m).round()),
        mode,
        opacity,
      );
      buf[i] = out.r;
      buf[i + 1] = out.g;
      buf[i + 2] = out.b;
    }
  }
}

/// Own pixels of a raster/text layer at full strength: mask applied to
/// alpha, layer effects (shadow/glow/stroke) composited around them.
Uint8List rasterContent(PhotoLayer layer, int width, int height) {
  final buf = Uint8List.fromList(rgbaBytes(layer.image));
  _applyMaskToAlpha(buf, maskFactors(layer, width, height));
  if (layer.effects.isEmpty) return buf;
  final content = imageFromRgba(width, height, buf);
  final out = Uint8List.fromList(
    rgbaBytes(renderEffectsUnder(content, layer.effects)),
  );
  blendInto(out, buf, BlendMode.normal, 1);
  blendInto(
    out,
    rgbaBytes(renderEffectsOver(content, layer.effects)),
    BlendMode.normal,
    1,
  );
  return out;
}

/// [layer] rendered on its own transparent buffer at full strength (no
/// blend mode / opacity of its own). Groups are rendered isolated, even
/// pass-through ones. Adjustment layers have no pixels → null.
Uint8List? renderIsolated(PhotoLayer layer, int width, int height) {
  switch (layer.kind) {
    case LayerKind.adjustment:
      return null;
    case LayerKind.group:
      final buf = Uint8List(width * height * 4);
      compositeStack(buf, layer.children ?? const [], width, height);
      _applyMaskToAlpha(buf, maskFactors(layer, width, height));
      return buf;
    case LayerKind.raster:
    case LayerKind.text:
      return rasterContent(layer, width, height);
  }
}

/// Composite [layers] (bottom → top) onto [canvas] in place.
void compositeStack(
  Uint8List canvas,
  List<PhotoLayer> layers,
  int width,
  int height,
) {
  var i = 0;
  while (i < layers.length) {
    final base = layers[i];
    var j = i + 1;
    while (j < layers.length && layers[j].clippedToPrevious) {
      j++;
    }
    final followers = layers.sublist(i + 1, j);
    i = j;
    if (followers.isEmpty || base.kind == LayerKind.adjustment) {
      _drawItem(canvas, base, width, height);
      for (final f in followers) {
        _drawItem(canvas, f, width, height);
      }
      continue;
    }
    // Hidden base hides its whole clip group (Photoshop behaviour).
    if (!base.visible) continue;
    final clip = renderIsolated(base, width, height)!;
    for (final f in followers) {
      if (!f.visible) continue;
      if (f.kind == LayerKind.adjustment) {
        applyAdjustmentLayer(clip, f, width, height);
        continue;
      }
      final fb = renderIsolated(f, width, height);
      if (fb == null) continue;
      blendAtop(clip, fb, f.effectiveBlend, f.opacity);
    }
    blendInto(canvas, clip, base.effectiveBlend, base.opacity);
  }
}

void _drawItem(Uint8List canvas, PhotoLayer layer, int width, int height) {
  if (!layer.visible) return;
  switch (layer.kind) {
    case LayerKind.adjustment:
      applyAdjustmentLayer(canvas, layer, width, height);
    case LayerKind.group:
      if (layer.passThrough) {
        final mask = maskFactors(layer, width, height);
        final children = layer.children ?? const <PhotoLayer>[];
        if (layer.opacity >= 1 && mask == null) {
          compositeStack(canvas, children, width, height);
        } else {
          final before = Uint8List.fromList(canvas);
          compositeStack(canvas, children, width, height);
          _fadeFrom(canvas, before, layer.opacity.clamp(0.0, 1.0), mask);
        }
      } else {
        final buf = renderIsolated(layer, width, height)!;
        blendInto(canvas, buf, layer.blend, layer.opacity);
      }
    case LayerKind.raster:
    case LayerKind.text:
      blendInto(
        canvas,
        rasterContent(layer, width, height),
        layer.blend,
        layer.opacity,
      );
  }
}

/// Flatten the document to a single RGBA image.
img.Image compositeDocument(PhotoDocument doc) {
  final buf = Uint8List(doc.width * doc.height * 4);
  compositeStack(buf, doc.layers, doc.width, doc.height);
  return imageFromRgba(doc.width, doc.height, buf);
}

/// Composite of everything strictly below [layerId] in the document's
/// stacking order (used e.g. by tools that sample "what is under").
img.Image? compositeBelow(PhotoDocument doc, String layerId) {
  final copy = doc.cloneDeep();
  var found = false;
  bool cut(List<PhotoLayer> list) {
    final i = list.indexWhere((l) => l.id == layerId);
    if (i >= 0) {
      list.removeRange(i, list.length);
      return true;
    }
    for (var k = 0; k < list.length; k++) {
      final ch = list[k].children;
      if (ch != null && cut(ch)) {
        list.removeRange(k + 1, list.length);
        return true;
      }
    }
    return false;
  }

  found = cut(copy.layers);
  if (!found) return null;
  return compositeDocument(copy);
}
