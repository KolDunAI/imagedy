import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'blend.dart';
import 'paint_ops.dart' show pixelAt, setPx;

/// All colours below are ARGB ints (Flutter `Color.value` style).

class StrokeEffect {
  bool enabled = false;
  double size = 4; // px, 1..60
  int color = 0xFF000000;
  double opacity = 1;
  StrokePosition position = StrokePosition.outside;

  StrokeEffect clone() => StrokeEffect()
    ..enabled = enabled
    ..size = size
    ..color = color
    ..opacity = opacity
    ..position = position;
}

enum StrokePosition {
  inside,
  center,
  outside;

  String get label => switch (this) {
    StrokePosition.inside => 'Inside',
    StrokePosition.center => 'Center',
    StrokePosition.outside => 'Outside',
  };
}

class ShadowEffect {
  bool enabled = false;
  int color = 0xFF000000;
  double opacity = 0.5;
  double blur = 8; // px radius-ish
  double offsetX = 6;
  double offsetY = 6;

  ShadowEffect clone() => ShadowEffect()
    ..enabled = enabled
    ..color = color
    ..opacity = opacity
    ..blur = blur
    ..offsetX = offsetX
    ..offsetY = offsetY;
}

class OuterGlowEffect {
  bool enabled = false;
  int color = 0xFFFFFFFF;
  double opacity = 0.8;
  double size = 12; // spread radius

  OuterGlowEffect clone() => OuterGlowEffect()
    ..enabled = enabled
    ..color = color
    ..opacity = opacity
    ..size = size;
}

class InnerGlowEffect {
  bool enabled = false;
  int color = 0xFFFFFFFF;
  double opacity = 0.8;
  double size = 8;
  double choke = 40; // 0..100, % of size held solid at the edge

  InnerGlowEffect clone() => InnerGlowEffect()
    ..enabled = enabled
    ..color = color
    ..opacity = opacity
    ..size = size
    ..choke = choke;
}

/// Inner bevel & emboss: the layer silhouette is lit like a raised
/// surface (highlights towards the light, shadows away from it).
class BevelEmbossEffect {
  bool enabled = false;
  double size = 6; // px, softness of the bevel edge
  double depth = 100; // %, 1..300
  double angle = 120; // light direction, degrees (PS convention)
  bool down = false; // direction: up (raised) / down (pressed in)
  int highlightColor = 0xFFFFFFFF;
  double highlightOpacity = 0.75;
  int shadowColor = 0xFF000000;
  double shadowOpacity = 0.75;

  BevelEmbossEffect clone() => BevelEmbossEffect()
    ..enabled = enabled
    ..size = size
    ..depth = depth
    ..angle = angle
    ..down = down
    ..highlightColor = highlightColor
    ..highlightOpacity = highlightOpacity
    ..shadowColor = shadowColor
    ..shadowOpacity = shadowOpacity;
}

/// Solid colour over the layer's pixels (keeps the silhouette).
class ColorOverlayEffect {
  bool enabled = false;
  int color = 0xFFE53935;
  double opacity = 1;

  ColorOverlayEffect clone() => ColorOverlayEffect()
    ..enabled = enabled
    ..color = color
    ..opacity = opacity;
}

/// Photoshop-style layer effects (stroke, drop shadow, outer/inner glow,
/// bevel & emboss, colour overlay).
class LayerEffects {
  StrokeEffect stroke = StrokeEffect();
  ShadowEffect shadow = ShadowEffect();
  OuterGlowEffect outerGlow = OuterGlowEffect();
  InnerGlowEffect innerGlow = InnerGlowEffect();
  BevelEmbossEffect bevel = BevelEmbossEffect();
  ColorOverlayEffect colorOverlay = ColorOverlayEffect();

  bool get isEmpty =>
      !stroke.enabled &&
      !shadow.enabled &&
      !outerGlow.enabled &&
      !innerGlow.enabled &&
      !bevel.enabled &&
      !colorOverlay.enabled;

  LayerEffects clone() => LayerEffects()
    ..bevel = bevel.clone()
    ..colorOverlay = colorOverlay.clone()
    ..stroke.enabled = stroke.enabled
    ..stroke.size = stroke.size
    ..stroke.color = stroke.color
    ..stroke.opacity = stroke.opacity
    ..stroke.position = stroke.position
    ..shadow.enabled = shadow.enabled
    ..shadow.color = shadow.color
    ..shadow.opacity = shadow.opacity
    ..shadow.blur = shadow.blur
    ..shadow.offsetX = shadow.offsetX
    ..shadow.offsetY = shadow.offsetY
    ..outerGlow.enabled = outerGlow.enabled
    ..outerGlow.color = outerGlow.color
    ..outerGlow.opacity = outerGlow.opacity
    ..outerGlow.size = outerGlow.size
    ..innerGlow.enabled = innerGlow.enabled
    ..innerGlow.color = innerGlow.color
    ..innerGlow.opacity = innerGlow.opacity
    ..innerGlow.size = innerGlow.size
    ..innerGlow.choke = innerGlow.choke;
}

// ---------------------------------------------------------------------------
// Alpha-mask helpers

Uint8List alphaOf(img.Image image) {
  final m = Uint8List(image.width * image.height);
  for (var y = 0; y < image.height; y++) {
    for (var x = 0; x < image.width; x++) {
      m[y * image.width + x] = pixelAt(image, x, y).a;
    }
  }
  return m;
}

img.Image maskToColorImage(
  Uint8List alpha,
  int w,
  int h,
  int argb,
  double scale,
) {
  final c = rgbaFromArgb(argb);
  final out = img.Image(width: w, height: h, numChannels: 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final a = (alpha[y * w + x] * scale).round().clamp(0, 255);
      if (a > 0) setPx(out, x, y, (r: c.r, g: c.g, b: c.b, a: a));
    }
  }
  return out;
}

Uint8List boxBlurAlpha(Uint8List src, int w, int h, int radius) {
  if (radius <= 0) return Uint8List.fromList(src);
  var cur = src;
  for (var pass = 0; pass < 2; pass++) {
    cur = _blurPass(cur, w, h, radius, true);
    cur = _blurPass(cur, w, h, radius, false);
  }
  return cur;
}

Uint8List _blurPass(Uint8List src, int w, int h, int r, bool horizontal) {
  final dst = Uint8List(src.length);
  final count = 2 * r + 1;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var sum = 0;
      for (var k = -r; k <= r; k++) {
        final xx = horizontal ? (x + k).clamp(0, w - 1) : x;
        final yy = horizontal ? y : (y + k).clamp(0, h - 1);
        sum += src[yy * w + xx];
      }
      dst[y * w + x] = (sum / count).round();
    }
  }
  return dst;
}

Uint8List morphAlpha(
  Uint8List src,
  int w,
  int h,
  int radius, {
  required bool grow,
}) {
  var cur = Uint8List.fromList(src);
  for (var step = 0; step < radius; step++) {
    final prev = Uint8List.fromList(cur);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        var best = grow ? 0 : 255;
        for (var dy = -1; dy <= 1; dy++) {
          for (var dx = -1; dx <= 1; dx++) {
            final nx = x + dx, ny = y + dy;
            final v = (nx < 0 || ny < 0 || nx >= w || ny >= h)
                ? (grow ? 0 : 0)
                : prev[ny * w + nx];
            best = grow ? math.max(best, v) : math.min(best, v);
          }
        }
        cur[y * w + x] = best;
      }
    }
  }
  return cur;
}

Uint8List shiftAlpha(Uint8List src, int w, int h, int dx, int dy) {
  final dst = Uint8List(src.length);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final sx = x - dx, sy = y - dy;
      if (sx < 0 || sy < 0 || sx >= w || sy >= h) continue;
      dst[y * w + x] = src[sy * w + sx];
    }
  }
  return dst;
}

Uint8List _ring(Uint8List a, Uint8List b, int w, int h) {
  final out = Uint8List(a.length);
  for (var i = 0; i < a.length; i++) {
    out[i] = (a[i] - b[i]).clamp(0, 255);
  }
  return out;
}

// ---------------------------------------------------------------------------
// Rendering

/// Effects drawn *behind* the layer content: drop shadow, outer glow and
/// the outside/center part of a stroke.
img.Image renderEffectsUnder(img.Image content, LayerEffects fx) {
  final w = content.width, h = content.height;
  final out = img.Image(width: w, height: h, numChannels: 4);
  if (fx.isEmpty) return out;
  final alpha = alphaOf(content);

  void paint(Uint8List maskAlpha, int argb, double scale) {
    final src = maskToColorImage(maskAlpha, w, h, argb, scale);
    sourceOverImage(out, src);
  }

  if (fx.shadow.enabled && fx.shadow.opacity > 0) {
    var m = alpha;
    if (fx.shadow.blur > 0.5) {
      m = boxBlurAlpha(m, w, h, fx.shadow.blur.toInt());
    }
    m = shiftAlpha(
      m,
      w,
      h,
      fx.shadow.offsetX.round(),
      fx.shadow.offsetY.round(),
    );
    paint(m, fx.shadow.color, fx.shadow.opacity);
  }
  if (fx.outerGlow.enabled &&
      fx.outerGlow.opacity > 0 &&
      fx.outerGlow.size > 0) {
    final spread = (fx.outerGlow.size / 2).ceil().clamp(1, 80);
    var m = morphAlpha(alpha, w, h, spread, grow: true);
    m = boxBlurAlpha(m, w, h, (fx.outerGlow.size / 2).ceil().clamp(1, 60));
    paint(m, fx.outerGlow.color, fx.outerGlow.opacity);
  }
  final s = fx.stroke;
  if (s.enabled && s.opacity > 0 && s.size > 0) {
    final size = s.size.round().clamp(1, 120);
    if (s.position == StrokePosition.outside) {
      final dil = morphAlpha(alpha, w, h, size, grow: true);
      paint(_ring(dil, alpha, w, h), s.color, s.opacity);
    } else if (s.position == StrokePosition.center) {
      final half = (size / 2).ceil().clamp(1, 60);
      final dil = morphAlpha(alpha, w, h, half, grow: true);
      final ero = morphAlpha(alpha, w, h, half, grow: false);
      paint(_ring(dil, ero, w, h), s.color, s.opacity);
    }
  }
  return out;
}

/// Effects drawn *over* the layer content: inner glow and the inside/center
/// part of a stroke. Clipped to the layer's own silhouette.
img.Image renderEffectsOver(img.Image content, LayerEffects fx) {
  final w = content.width, h = content.height;
  final out = img.Image(width: w, height: h, numChannels: 4);
  if (fx.isEmpty) return out;
  final alpha = alphaOf(content);

  void paint(Uint8List maskAlpha, int argb, double scale) {
    final src = maskToColorImage(maskAlpha, w, h, argb, scale);
    sourceOverImage(out, src);
  }

  final co = fx.colorOverlay;
  if (co.enabled && co.opacity > 0) {
    paint(alpha, co.color, co.opacity);
  }
  final s = fx.stroke;
  if (s.enabled && s.opacity > 0 && s.size > 0) {
    final size = s.size.round().clamp(1, 120);
    if (s.position == StrokePosition.inside) {
      final ero = morphAlpha(alpha, w, h, size, grow: false);
      paint(_ring(alpha, ero, w, h), s.color, s.opacity);
    } else if (s.position == StrokePosition.center) {
      final half = (size / 2).ceil().clamp(1, 60);
      final ero = morphAlpha(alpha, w, h, half, grow: false);
      // The over-half of a center stroke: alpha minus eroded-by-half.
      paint(_ring(alpha, ero, w, h), s.color, s.opacity);
    }
  }
  final g = fx.innerGlow;
  if (g.enabled && g.opacity > 0 && g.size > 0) {
    final dist = (g.size * (1 - g.choke / 100)).round().clamp(1, 80);
    final ero = morphAlpha(alpha, w, h, dist, grow: false);
    var ring = _ring(alpha, ero, w, h);
    // Soften the inner edge of the ring, then clip back to silhouette.
    ring = boxBlurAlpha(ring, w, h, (g.size / 3).ceil().clamp(1, 30));
    for (var i = 0; i < ring.length; i++) {
      ring[i] = math.min(ring[i], alpha[i]);
    }
    paint(ring, g.color, g.opacity);
  }
  final b = fx.bevel;
  if (b.enabled && (b.highlightOpacity > 0 || b.shadowOpacity > 0)) {
    final (hi, lo) = bevelMasks(alpha, w, h, b);
    paint(lo, b.shadowColor, b.shadowOpacity);
    paint(hi, b.highlightColor, b.highlightOpacity);
  }
  return out;
}

/// Highlight / shadow alpha masks of an inner bevel: the blurred
/// silhouette is a height field, its slope against the light direction
/// gives the shading; both masks stay inside the silhouette.
(Uint8List, Uint8List) bevelMasks(
  Uint8List alpha,
  int w,
  int h,
  BevelEmbossEffect b,
) {
  final r = b.size.round().clamp(1, 60);
  final height = boxBlurAlpha(alpha, w, h, (r / 2).ceil());
  final a = b.angle * math.pi / 180;
  // PS angle: 0° = light from the right, 90° = from the top.
  var lx = math.cos(a), ly = -math.sin(a);
  if (b.down) {
    lx = -lx;
    ly = -ly;
  }
  // blurred edge ramp is ~2r px wide: slope ≈ 255 / 2r per px
  final gain = 2.0 * r * (b.depth / 100);
  final hi = Uint8List(w * h), lo = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = y * w + x;
      if (alpha[i] == 0) continue;
      final xl = x > 0 ? height[i - 1] : 0;
      final xr = x < w - 1 ? height[i + 1] : 0;
      final yu = y > 0 ? height[i - w] : 0;
      final yd = y < h - 1 ? height[i + w] : 0;
      // surface normal ~ -gradient; lit = normal · light
      final gx = (xr - xl) / 2, gy = (yd - yu) / 2;
      final lit = -(gx * lx + gy * ly) / 255 * gain;
      final v = (lit.abs() * 255).clamp(0, 255) * alpha[i] / 255;
      if (lit > 0) {
        hi[i] = v.round();
      } else if (lit < 0) {
        lo[i] = v.round();
      }
    }
  }
  return (hi, lo);
}

/// In-place source-over of [src] onto [dst] (same-size images).
void sourceOverImage(img.Image dst, img.Image src) {
  assert(dst.width == src.width && dst.height == src.height);
  for (var y = 0; y < dst.height; y++) {
    for (var x = 0; x < dst.width; x++) {
      final s = pixelAt(src, x, y);
      if (s.a == 0) continue;
      final d = pixelAt(dst, x, y);
      setPx(dst, x, y, sourceOver(d, s));
    }
  }
}
