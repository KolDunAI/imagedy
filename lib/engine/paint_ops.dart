import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;

import 'package:image/image.dart' as img;

import 'blend.dart';
import 'selection.dart';

Rgba pixelAt(img.Image image, int x, int y) {
  final p = image.getPixel(x, y);
  return (
    r: p.r.toInt().clamp(0, 255),
    g: p.g.toInt().clamp(0, 255),
    b: p.b.toInt().clamp(0, 255),
    a: p.a.toInt().clamp(0, 255),
  );
}

void setPx(img.Image image, int x, int y, Rgba c) =>
    image.setPixelRgba(x, y, c.r, c.g, c.b, c.a);

double colorDistance(Rgba a, Rgba b) {
  final dr = a.r - b.r, dg = a.g - b.g, db = a.b - b.b, da = a.a - b.a;
  // Alpha matters less than colour for paint selection, but transparent
  // vs opaque neighbours should not happily merge.
  return math.sqrt(dr * dr + dg * dg + db * db + 0.5 * da * da);
}

/// One brush dab: circular stamp with a soft edge.
/// [hardness] 1 = hard round brush, 0 = fully soft (airbrush-like).
/// When [erase] is true the dab reduces alpha instead of painting.
void stampDab(
  img.Image image,
  Offset center, {
  required double radius,
  required double hardness,
  required Rgba color,
  required double opacity,
  BlendMode blend = BlendMode.normal,
  bool erase = false,
  SelectionMask? mask,
}) {
  if (radius <= 0 || opacity <= 0) return;
  final r = radius;
  final hardR = r * hardness.clamp(0.0, 1.0);
  final x0 = (center.dx - r).floor().clamp(0, image.width - 1);
  final x1 = (center.dx + r).ceil().clamp(0, image.width - 1);
  final y0 = (center.dy - r).floor().clamp(0, image.height - 1);
  final y1 = (center.dy + r).ceil().clamp(0, image.height - 1);
  for (var y = y0; y <= y1; y++) {
    for (var x = x0; x <= x1; x++) {
      final d = math.sqrt(
        (x - center.dx) * (x - center.dx) + (y - center.dy) * (y - center.dy),
      );
      if (d > r) continue;
      double falloff;
      if (d <= hardR) {
        falloff = 1;
      } else if (r == hardR) {
        falloff = 0;
      } else {
        falloff = 1 - (d - hardR) / (r - hardR);
      }
      if (falloff <= 0) continue;
      var strength = falloff * opacity;
      if (mask != null) strength *= mask.alphaAt(x, y) / 255.0;
      if (strength <= 0) continue;
      final cur = pixelAt(image, x, y);
      if (erase) {
        final na = (cur.a * (1 - strength)).round();
        setPx(image, x, y, (r: cur.r, g: cur.g, b: cur.b, a: na.clamp(0, 255)));
      } else {
        final dab = (
          r: color.r,
          g: color.g,
          b: color.b,
          a: (255 * strength).round(),
        );
        // compositePixel treats top.a as source alpha; strength already
        // folded into dab alpha, so pass opacity 1 — but blend modes need
        // the true alpha too, which is exactly this.
        setPx(image, x, y, compositePixel(cur, dab, blend, 1));
      }
    }
  }
}

/// What pen pressure (0..1) changes.
class BrushDynamics {
  const BrushDynamics({this.size = true, this.opacity = true});
  final bool size;
  final bool opacity;

  double sizeAt(double pressure) => size ? 0.3 + 0.7 * pressure : 1;
  double opacityAt(double pressure) => opacity ? 0.35 + 0.65 * pressure : 1;
}

/// Stroke a polyline of [points] (document coords) with interpolated dabs.
/// [pressures] optionally parallels [points] (0..1) scaling radius & alpha as
/// [dynamics] says; [widths] (pen tilt) multiplies the radius.
void drawStroke(
  img.Image image,
  List<Offset> points, {
  List<double>? pressures,
  List<double>? widths,
  BrushDynamics dynamics = const BrushDynamics(),
  required double radius,
  required double hardness,
  required Rgba color,
  required double opacity,
  BlendMode blend = BlendMode.normal,
  bool erase = false,
  SelectionMask? mask,
}) {
  if (points.isEmpty) return;
  double pressureAt(int i) => (pressures != null && i < pressures.length)
      ? pressures[i].clamp(0.05, 1.0)
      : 1;
  double widthAt(int i) =>
      (widths != null && i < widths.length) ? widths[i] : 1;
  // Single tap = one dab (so a tap always leaves a mark).
  if (points.length == 1) {
    stampDab(
      image,
      points.first,
      radius: radius * dynamics.sizeAt(pressureAt(0)) * widthAt(0),
      hardness: hardness,
      color: color,
      opacity: opacity * dynamics.opacityAt(pressureAt(0)),
      blend: blend,
      erase: erase,
      mask: mask,
    );
    return;
  }
  // Dabs overlap, so they build up in a coverage map that never goes above
  // the brush opacity; the picture is painted once from it. Painting every
  // dab would make a half transparent stroke almost solid in the middle.
  final reach =
      radius *
          [
            1.0,
            for (var i = 0; i < points.length; i++) widthAt(i),
          ].reduce(math.max) +
      1;
  var left = double.infinity, top = double.infinity;
  var right = -double.infinity, bottom = -double.infinity;
  for (final p in points) {
    left = math.min(left, p.dx);
    top = math.min(top, p.dy);
    right = math.max(right, p.dx);
    bottom = math.max(bottom, p.dy);
  }
  final x0 = math.max(0, (left - reach).floor());
  final y0 = math.max(0, (top - reach).floor());
  final x1 = math.min(image.width - 1, (right + reach).ceil());
  final y1 = math.min(image.height - 1, (bottom + reach).ceil());
  if (x1 < x0 || y1 < y0) return;
  final cw = x1 - x0 + 1;
  final cover = Float32List(cw * (y1 - y0 + 1));

  void dab(Offset p, double pressure, double width) {
    final r = radius * dynamics.sizeAt(pressure) * width;
    final cap = opacity * dynamics.opacityAt(pressure);
    if (r <= 0 || cap <= 0) return;
    final hardR = r * hardness.clamp(0.0, 1.0);
    final ax = math.max(x0, (p.dx - r).floor());
    final bx = math.min(x1, (p.dx + r).ceil());
    final ay = math.max(y0, (p.dy - r).floor());
    final by = math.min(y1, (p.dy + r).ceil());
    for (var y = ay; y <= by; y++) {
      final dy = y - p.dy;
      for (var x = ax; x <= bx; x++) {
        final dx = x - p.dx;
        final d = math.sqrt(dx * dx + dy * dy);
        if (d > r) continue;
        final falloff = d <= hardR ? 1.0 : 1 - (d - hardR) / (r - hardR);
        final i = (y - y0) * cw + x - x0;
        final old = cover[i];
        if (old < cap) cover[i] = old + (cap - old) * falloff;
      }
    }
  }

  for (var i = 0; i + 1 < points.length; i++) {
    final a = points[i], b = points[i + 1];
    final steps = math.max(1, ((b - a).distance / (radius * 0.35)).ceil());
    for (var s = 0; s < steps; s++) {
      final t = s / steps;
      dab(
        a + (b - a) * t,
        pressureAt(i) + (pressureAt(i + 1) - pressureAt(i)) * t,
        widthAt(i) + (widthAt(i + 1) - widthAt(i)) * t,
      );
    }
  }
  // Final dab at the last point so the stroke ends round.
  dab(points.last, pressureAt(points.length - 1), widthAt(points.length - 1));

  for (var y = y0; y <= y1; y++) {
    for (var x = x0; x <= x1; x++) {
      var strength = cover[(y - y0) * cw + x - x0].toDouble();
      if (strength <= 0) continue;
      if (mask != null) strength *= mask.alphaAt(x, y) / 255.0;
      if (strength <= 0) continue;
      final cur = pixelAt(image, x, y);
      if (erase) {
        final na = (cur.a * (1 - strength)).round().clamp(0, 255);
        setPx(image, x, y, (r: cur.r, g: cur.g, b: cur.b, a: na));
      } else {
        final paint = (
          r: color.r,
          g: color.g,
          b: color.b,
          a: (255 * strength).round(),
        );
        setPx(image, x, y, compositePixel(cur, paint, blend, 1));
      }
    }
  }
}

enum GradientKind { linear, radial }

/// A gradient colour stop: [pos] 0..1 along the gradient, [argb] colour.
typedef GradientStop = ({double pos, int argb});

Rgba gradientColorAt(List<GradientStop> stops, double t) {
  if (stops.isEmpty) return rgba(0, 0, 0, 0);
  final s = List<GradientStop>.of(stops)
    ..sort((a, b) => a.pos.compareTo(b.pos));
  final tt = t.clamp(0.0, 1.0);
  if (tt <= s.first.pos) return rgbaFromArgb(s.first.argb);
  if (tt >= s.last.pos) return rgbaFromArgb(s.last.argb);
  for (var i = 0; i + 1 < s.length; i++) {
    final a = s[i], b = s[i + 1];
    if (tt >= a.pos && tt <= b.pos) {
      final f = b.pos == a.pos ? 0.0 : (tt - a.pos) / (b.pos - a.pos);
      final ca = rgbaFromArgb(a.argb), cb = rgbaFromArgb(b.argb);
      int mix(int x, int y) => (x + (y - x) * f).round();
      return rgba(
        mix(ca.r, cb.r),
        mix(ca.g, cb.g),
        mix(ca.b, cb.b),
        mix(ca.a, cb.a),
      );
    }
  }
  return rgbaFromArgb(s.last.argb);
}

/// Apply a linear or radial gradient dragged from [start] to [end] over
/// the whole image (or [mask] area), blended with [blend] at [opacity].
void applyGradient(
  img.Image image, {
  required Offset start,
  required Offset end,
  required GradientKind kind,
  required List<GradientStop> stops,
  required BlendMode blend,
  required double opacity,
  SelectionMask? mask,
}) {
  final dx = end.dx - start.dx, dy = end.dy - start.dy;
  final len2 = dx * dx + dy * dy;
  if (len2 < 1) return;
  final len = math.sqrt(len2);
  // Precompute a 256-entry colour ramp for speed.
  final ramp = List.generate(256, (i) => gradientColorAt(stops, i / 255));
  Rect? bounds = mask?.bounds;
  final x0 = bounds?.left.floor() ?? 0;
  final y0 = bounds?.top.floor() ?? 0;
  final x1 = bounds?.right.ceil() ?? image.width;
  final y1 = bounds?.bottom.ceil() ?? image.height;
  for (var y = y0.clamp(0, image.height); y < y1.clamp(0, image.height); y++) {
    for (var x = x0.clamp(0, image.width); x < x1.clamp(0, image.width); x++) {
      double t;
      if (kind == GradientKind.linear) {
        t = ((x - start.dx) * dx + (y - start.dy) * dy) / len2;
      } else {
        final ddx = x - start.dx, ddy = y - start.dy;
        t = math.sqrt(ddx * ddx + ddy * ddy) / len;
      }
      // Beyond the ends the end colours continue (Photoshop behaviour).
      var strength = opacity;
      if (mask != null) strength *= mask.alphaAt(x, y) / 255.0;
      if (strength <= 0) continue;
      final gc = ramp[(t.clamp(0.0, 1.0) * 255).round()];
      if (gc.a == 0) continue;
      final top = (r: gc.r, g: gc.g, b: gc.b, a: (gc.a * strength).round());
      final cur = pixelAt(image, x, y);
      setPx(image, x, y, compositePixel(cur, top, blend, 1));
    }
  }
}

/// Flood-fill the contiguous area around [seed] whose colour is within
/// [tolerance] (0..~200) of the seed colour. Respects [mask] if given.
/// Returns the number of painted pixels.
int floodFill(
  img.Image image, {
  required Offset seed,
  required Rgba color,
  required double tolerance,
  BlendMode blend = BlendMode.normal,
  double opacity = 1,
  SelectionMask? mask,
}) {
  final sx = seed.dx.floor(), sy = seed.dy.floor();
  if (sx < 0 || sy < 0 || sx >= image.width || sy >= image.height) return 0;
  final target = pixelAt(image, sx, sy);
  final visited = Uint8List(image.width * image.height);
  final stack = <int>[sy * image.width + sx];
  visited[stack.first] = 1;
  var painted = 0;
  final srcAlpha = (color.a * opacity).round();
  if (srcAlpha <= 0) return 0;
  final top = (r: color.r, g: color.g, b: color.b, a: srcAlpha);
  while (stack.isNotEmpty) {
    final idx = stack.removeLast();
    final x = idx % image.width;
    final y = idx ~/ image.width;
    final cur = pixelAt(image, x, y);
    // Sampled before painting this pixel, so tolerance compares originals.
    setPx(image, x, y, compositePixel(cur, top, blend, 1));
    painted++;
    const dirs = [1, 0, -1, 0, 0, 1, 0, -1];
    for (var d = 0; d < 4; d++) {
      final nx = x + dirs[d * 2], ny = y + dirs[d * 2 + 1];
      if (nx < 0 || ny < 0 || nx >= image.width || ny >= image.height) continue;
      final nidx = ny * image.width + nx;
      if (visited[nidx] != 0) continue;
      if (mask != null && mask.alphaAt(nx, ny) == 0) continue;
      visited[nidx] = 1;
      if (colorDistance(pixelAt(image, nx, ny), target) <= tolerance) {
        stack.add(nidx);
      }
    }
  }
  return painted;
}

/// Magic wand: contiguous flood of pixels similar to the seed colour.
SelectionMask magicWand(img.Image src, Offset seed, double tolerance) {
  final mask = SelectionMask(src.width, src.height);
  final sx = seed.dx.floor(), sy = seed.dy.floor();
  if (sx < 0 || sy < 0 || sx >= src.width || sy >= src.height) return mask;
  final target = pixelAt(src, sx, sy);
  final visited = Uint8List(src.width * src.height);
  final stack = <int>[sy * src.width + sx];
  visited[stack.first] = 1;
  while (stack.isNotEmpty) {
    final idx = stack.removeLast();
    final x = idx % src.width;
    final y = idx ~/ src.width;
    mask.alpha[idx] = 255;
    const dirs = [1, 0, -1, 0, 0, 1, 0, -1];
    for (var d = 0; d < 4; d++) {
      final nx = x + dirs[d * 2], ny = y + dirs[d * 2 + 1];
      if (nx < 0 || ny < 0 || nx >= src.width || ny >= src.height) continue;
      final nidx = ny * src.width + nx;
      if (visited[nidx] != 0) continue;
      visited[nidx] = 1;
      if (colorDistance(pixelAt(src, nx, ny), target) <= tolerance) {
        stack.add(nidx);
      }
    }
  }
  return mask;
}

/// Smart select (pure-Dart fallback when the AI model is unavailable):
/// region growing against a running mean colour, with an edge stop —
/// a neighbour is rejected when it differs strongly from *both* the
/// region mean and its already-selected neighbour. Holes are filled and
/// the result is restricted to the component containing the seed.
SelectionMask smartSelect(
  img.Image src,
  Offset seed,
  double tolerance, {
  bool fillHoles = true,
}) {
  final mask = SelectionMask(src.width, src.height);
  final sx = seed.dx.floor(), sy = seed.dy.floor();
  if (sx < 0 || sy < 0 || sx >= src.width || sy >= src.height) return mask;
  final visited = Uint8List(src.width * src.height);
  final stack = <int>[sy * src.width + sx];
  visited[stack.first] = 1;
  var sr = 0.0, sg = 0.0, sb = 0.0, count = 0;
  final seedColor = pixelAt(src, sx, sy);
  while (stack.isNotEmpty) {
    final idx = stack.removeLast();
    final x = idx % src.width;
    final y = idx ~/ src.width;
    final cur = pixelAt(src, x, y);
    mask.alpha[idx] = 255;
    sr += cur.r;
    sg += cur.g;
    sb += cur.b;
    count++;
    final mean = (
      r: (sr / count).round(),
      g: (sg / count).round(),
      b: (sb / count).round(),
      a: cur.a,
    );
    const dirs = [1, 0, -1, 0, 0, 1, 0, -1];
    for (var d = 0; d < 4; d++) {
      final nx = x + dirs[d * 2], ny = y + dirs[d * 2 + 1];
      if (nx < 0 || ny < 0 || nx >= src.width || ny >= src.height) continue;
      final nidx = ny * src.width + nx;
      if (visited[nidx] != 0) continue;
      final n = pixelAt(src, nx, ny);
      // Accept when close to the running mean, or very close to the seed.
      final ok =
          colorDistance(n, mean) <= tolerance ||
          colorDistance(n, seedColor) <= tolerance * 0.6;
      if (ok) {
        visited[nidx] = 1;
        stack.add(nidx);
      } else {
        // Mark visited only for hard edges vs the current pixel to avoid
        // re-checking a pixel many times, but allow other paths in: use a
        // soft visited (2) that can be reconsidered from another neighbour
        // in a second chance within tolerance*1.4 of the seed.
        if (visited[nidx] == 0) visited[nidx] = 2;
        if (visited[nidx] == 2 &&
            colorDistance(n, seedColor) <= tolerance * 1.4) {
          visited[nidx] = 1;
          stack.add(nidx);
        }
      }
    }
  }
  if (fillHoles) _fillHoles(mask);
  return mask;
}

void _fillHoles(SelectionMask mask) {
  // Flood the *unselected* area from the border; anything unreached is a hole.
  final w = mask.width, h = mask.height;
  final seen = Uint8List(w * h);
  final stack = <int>[];
  void pushIfOutside(int x, int y) {
    if (x < 0 || y < 0 || x >= w || y >= h) return;
    final i = y * w + x;
    if (mask.alpha[i] != 0 || seen[i] != 0) return;
    seen[i] = 1;
    stack.add(i);
  }

  for (var x = 0; x < w; x++) {
    pushIfOutside(x, 0);
    pushIfOutside(x, h - 1);
  }
  for (var y = 0; y < h; y++) {
    pushIfOutside(0, y);
    pushIfOutside(w - 1, y);
  }
  while (stack.isNotEmpty) {
    final idx = stack.removeLast();
    final x = idx % w, y = idx ~/ w;
    pushIfOutside(x + 1, y);
    pushIfOutside(x - 1, y);
    pushIfOutside(x, y + 1);
    pushIfOutside(x, y - 1);
  }
  for (var i = 0; i < mask.alpha.length; i++) {
    if (seen[i] == 0) mask.alpha[i] = 255;
  }
}
