import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;

import 'package:image/image.dart' as img;

/// Homography (3x3, row-major, h33 = 1) mapping [src] corners onto
/// [dst] corners (TL, TR, BR, BL). Pure Dart, no Flutter GPU involved.
List<double> homographyFromQuad(Rect src, List<Offset> dst) {
  final s = [
    Offset(src.left, src.top),
    Offset(src.right, src.top),
    Offset(src.right, src.bottom),
    Offset(src.left, src.bottom),
  ];
  // Unknowns h11..h32. For each (x,y)->(X,Y):
  // h11x+h12y+h13 - X*h31x - X*h32y = X
  // h21x+h22y+h23 - Y*h31x - Y*h32y = Y
  final a = List.generate(8, (_) => List<double>.filled(9, 0));
  for (var i = 0; i < 4; i++) {
    final x = s[i].dx, y = s[i].dy;
    final X = dst[i].dx, Y = dst[i].dy;
    a[2 * i] = [x, y, 1, 0, 0, 0, -X * x, -X * y, X];
    a[2 * i + 1] = [0, 0, 0, x, y, 1, -Y * x, -Y * y, Y];
  }
  // Gaussian elimination with partial pivoting.
  for (var col = 0; col < 8; col++) {
    var piv = col;
    for (var r = col + 1; r < 8; r++) {
      if (a[r][col].abs() > a[piv][col].abs()) piv = r;
    }
    if ((a[piv][col]).abs() < 1e-12) continue;
    if (piv != col) {
      final tmp = a[col];
      a[col] = a[piv];
      a[piv] = tmp;
    }
    final inv = 1 / a[col][col];
    for (var j = col; j < 9; j++) {
      a[col][j] *= inv;
    }
    for (var r = 0; r < 8; r++) {
      if (r == col) continue;
      final f = a[r][col];
      if (f == 0) continue;
      for (var j = col; j < 9; j++) {
        a[r][j] -= f * a[col][j];
      }
    }
  }
  return [
    a[0][8],
    a[1][8],
    a[2][8],
    a[3][8],
    a[4][8],
    a[5][8],
    a[6][8],
    a[7][8],
    1,
  ];
}

Offset applyHomography(List<double> h, Offset p) {
  final w = h[6] * p.dx + h[7] * p.dy + h[8];
  if (w.abs() < 1e-12) return p;
  return Offset(
    (h[0] * p.dx + h[1] * p.dy + h[2]) / w,
    (h[3] * p.dx + h[4] * p.dy + h[5]) / w,
  );
}

/// Inverse of a 3x3 row-major homography, normalised so h33 = 1.
List<double> invertHomography(List<double> m) {
  final a = m[0], b = m[1], c = m[2];
  final d = m[3], e = m[4], f = m[5];
  final g = m[6], h = m[7], i = m[8];
  final A = e * i - f * h;
  final B = -(d * i - f * g);
  final C = d * h - e * g;
  final det = a * A + b * B + c * C;
  if (det.abs() < 1e-18) return List.of(m);
  final inv = 1 / det;
  final out = [
    A * inv,
    (c * h - b * i) * inv,
    (b * f - c * e) * inv,
    B * inv,
    (a * i - c * g) * inv,
    (c * d - a * f) * inv,
    C * inv,
    (b * g - a * h) * inv,
    (a * e - b * d) * inv,
  ];
  final w = out[8];
  if (w.abs() > 1e-12) {
    for (var k = 0; k < 9; k++) {
      out[k] /= w;
    }
  }
  return out;
}

/// RGBA bytes of [image]; the image's own buffer when it is 8-bit RGBA.
Uint8List _rgba(img.Image image) =>
    image.format == img.Format.uint8 &&
        image.numChannels == 4 &&
        image.data != null
    ? image.data!.toUint8List()
    : image.getBytes(order: img.ChannelOrder.rgba);

/// How many source pixels go into one destination pixel along each axis:
/// strong reductions average the source first, or fine detail turns into
/// noise.
(int, int) _reduction(List<Offset> quad, double w, double h) {
  int k(double size, double a, double b) =>
      (size / math.max(1.0, math.max(a, b)) + 1e-6).floor().clamp(1, 64);
  return (
    k(w, (quad[1] - quad[0]).distance, (quad[2] - quad[3]).distance),
    k(h, (quad[3] - quad[0]).distance, (quad[2] - quad[1]).distance),
  );
}

/// Averages kx × ky blocks, colours weighted by alpha.
(Uint8List, int, int) _reduceRgba(Uint8List src, int w, int h, int kx, int ky) {
  final ow = (w + kx - 1) ~/ kx, oh = (h + ky - 1) ~/ ky;
  final out = Uint8List(ow * oh * 4);
  for (var y = 0; y < oh; y++) {
    final y1 = math.min(h, (y + 1) * ky);
    for (var x = 0; x < ow; x++) {
      final x1 = math.min(w, (x + 1) * kx);
      var r = 0, g = 0, b = 0, a = 0, n = 0;
      for (var sy = y * ky; sy < y1; sy++) {
        for (var sx = x * kx; sx < x1; sx++) {
          final i = (sy * w + sx) * 4;
          final sa = src[i + 3];
          r += src[i] * sa;
          g += src[i + 1] * sa;
          b += src[i + 2] * sa;
          a += sa;
          n++;
        }
      }
      if (a == 0) continue;
      final o = (y * ow + x) * 4;
      out[o] = (r / a).round();
      out[o + 1] = (g / a).round();
      out[o + 2] = (b / a).round();
      out[o + 3] = (a / n).round();
    }
  }
  return (out, ow, oh);
}

/// Warps [src] (which covers [srcRect] in document coords) into [dst]
/// (8-bit RGBA) through the homography srcRect -> [quad] (TL, TR, BR, BL),
/// compositing normal-over onto [dst]. Destination pixels outside the quad
/// stay untouched; its edges are antialiased.
void warpPerspectiveInto(
  img.Image dst,
  img.Image src,
  Rect srcRect,
  List<Offset> quad,
) {
  if (quad.length != 4 || src.width == 0 || src.height == 0) return;
  final area = _quadArea(quad);
  if (area.abs() < 1e-6) return;
  final m = invertHomography(homographyFromQuad(srcRect, quad));
  var minX = double.infinity, minY = double.infinity;
  var maxX = double.negativeInfinity, maxY = double.negativeInfinity;
  for (final p in quad) {
    minX = math.min(minX, p.dx);
    minY = math.min(minY, p.dy);
    maxX = math.max(maxX, p.dx);
    maxY = math.max(maxY, p.dy);
  }
  final x0 = (minX - 1).floor().clamp(0, dst.width);
  final y0 = (minY - 1).floor().clamp(0, dst.height);
  final x1 = (maxX + 1).ceil().clamp(0, dst.width);
  final y1 = (maxY + 1).ceil().clamp(0, dst.height);
  // signed distance to every side, positive inside
  final side = area > 0 ? 1.0 : -1.0;
  final ea = List<double>.filled(4, 0);
  final eb = List<double>.filled(4, 0);
  final ec = List<double>.filled(4, 1e9);
  for (var i = 0; i < 4; i++) {
    final p = quad[i], d = quad[(i + 1) % 4] - p;
    final len = d.distance;
    if (len < 1e-9) continue;
    ea[i] = -d.dy / len * side;
    eb[i] = d.dx / len * side;
    ec[i] = -(ea[i] * p.dx + eb[i] * p.dy);
  }
  final (kx, ky) = _reduction(
    quad,
    src.width.toDouble(),
    src.height.toDouble(),
  );
  var sb = _rgba(src);
  var sw = src.width, sh = src.height;
  if (kx > 1 || ky > 1) (sb, sw, sh) = _reduceRgba(sb, sw, sh, kx, ky);
  final db = _rgba(dst);
  final left = srcRect.left, top = srcRect.top;
  for (var y = y0; y < y1; y++) {
    final py = y + 0.5;
    for (var x = x0; x < x1; x++) {
      final px = x + 0.5;
      var cover = 1.0;
      for (var i = 0; i < 4; i++) {
        final d = ea[i] * px + eb[i] * py + ec[i] + 0.5;
        if (d < cover) cover = d;
      }
      if (cover <= 1e-6) continue;
      final w = m[6] * px + m[7] * py + m[8];
      if (w.abs() < 1e-12) continue;
      final fx = ((m[0] * px + m[1] * py + m[2]) / w - left) / kx - 0.5;
      final fy = ((m[3] * px + m[4] * py + m[5]) / w - top) / ky - 0.5;
      final ix = fx.floor(), iy = fy.floor();
      final tx = fx - ix, ty = fy - iy;
      final cx0 = ix.clamp(0, sw - 1), cx1 = (ix + 1).clamp(0, sw - 1);
      final r0 = iy.clamp(0, sh - 1) * sw, r1 = (iy + 1).clamp(0, sh - 1) * sw;
      final a = (r0 + cx0) * 4, b = (r0 + cx1) * 4;
      final c = (r1 + cx0) * 4, d = (r1 + cx1) * 4;
      final wa = (1 - tx) * (1 - ty) * sb[a + 3];
      final wb = tx * (1 - ty) * sb[b + 3];
      final wc = (1 - tx) * ty * sb[c + 3];
      final wd = tx * ty * sb[d + 3];
      final sum = wa + wb + wc + wd;
      final alpha = sum * cover / 255;
      if (alpha <= 0.5 / 255) continue;
      final o = (y * dst.width + x) * 4;
      final under = db[o + 3] / 255 * (1 - alpha);
      final total = alpha + under;
      for (var k = 0; k < 3; k++) {
        final v =
            (sb[a + k] * wa +
                sb[b + k] * wb +
                sb[c + k] * wc +
                sb[d + k] * wd) /
            sum;
        db[o + k] = ((v * alpha + db[o + k] * under) / total).round();
      }
      db[o + 3] = (total * 255).round();
    }
  }
}

/// A grey plane at (x, y) of the document: a layer mask or a selection.
/// Everything past its edge has the value [outside].
class GrayPlane {
  GrayPlane(this.px, this.x, this.y, this.w, this.h, this.outside);

  GrayPlane.filled(this.x, this.y, this.w, this.h, this.outside)
    : px = Uint8List(w * h) {
    if (outside != 0) px.fillRange(0, px.length, outside);
  }

  final Uint8List px;
  final int x, y, w, h;
  final int outside;

  int at(int docX, int docY) {
    final lx = docX - x, ly = docY - y;
    return lx < 0 || ly < 0 || lx >= w || ly >= h ? outside : px[ly * w + lx];
  }

  /// Document bounds of what differs from [outside]; null = nothing does.
  Rect? get bounds {
    var x0 = w, y0 = h, x1 = -1, y1 = -1;
    for (var yy = 0; yy < h; yy++) {
      for (var xx = 0, i = yy * w; xx < w; xx++, i++) {
        if (px[i] == outside) continue;
        if (xx < x0) x0 = xx;
        if (xx > x1) x1 = xx;
        if (yy < y0) y0 = yy;
        y1 = yy;
      }
    }
    if (x1 < 0) return null;
    return Rect.fromLTRB(
      x + x0 + 0.0,
      y + y0 + 0.0,
      x + x1 + 1.0,
      y + y1 + 1.0,
    );
  }

  /// The part inside (or around) the given document rectangle.
  GrayPlane window(int nx, int ny, int nw, int nh) {
    final out = GrayPlane.filled(nx, ny, nw, nh, outside);
    final x0 = math.max(nx, x), x1 = math.min(nx + nw, x + w);
    if (x1 <= x0) return out;
    for (var yy = math.max(ny, y), e = math.min(ny + nh, y + h); yy < e; yy++) {
      out.px.setRange(
        (yy - ny) * nw + x0 - nx,
        (yy - ny) * nw + x1 - nx,
        px,
        (yy - y) * w + x0 - x,
      );
    }
    return out;
  }
}

/// Warps the whole plane [src] through the homography [frame] -> [quad].
/// The result covers the canvas and, up to a few canvases around it,
/// everything that landed outside.
GrayPlane warpGray(
  GrayPlane src,
  Rect frame,
  List<Offset> quad,
  int canvasW,
  int canvasH,
) {
  final content = src.bounds;
  if (content == null || _quadArea(quad).abs() < 1e-6) {
    return GrayPlane.filled(0, 0, canvasW, canvasH, src.outside);
  }
  final fwd = homographyFromQuad(frame, quad);
  final m = invertHomography(fwd);
  double depth(List<double> t, Offset p) => t[6] * p.dx + t[7] * p.dy + t[8];
  final front = depth(fwd, frame.center).sign;
  final corners = [
    content.topLeft,
    content.topRight,
    content.bottomRight,
    content.bottomLeft,
  ];
  final limX = canvasW * 3, limY = canvasH * 3;
  var x0 = 0, y0 = 0, x1 = canvasW, y1 = canvasH;
  var kx = 1, ky = 1;
  if (corners.every((p) => depth(fwd, p) * front > 1e-6)) {
    final to = [for (final p in corners) applyHomography(fwd, p)];
    for (final p in to) {
      x0 = math.min(x0, p.dx.floor().clamp(-limX, limX + canvasW));
      y0 = math.min(y0, p.dy.floor().clamp(-limY, limY + canvasH));
      x1 = math.max(x1, p.dx.ceil().clamp(-limX, limX + canvasW));
      y1 = math.max(y1, p.dy.ceil().clamp(-limY, limY + canvasH));
    }
    (kx, ky) = _reduction(to, content.width, content.height);
  }
  var sp = src.px;
  var sw = src.w, sh = src.h;
  if (kx > 1 || ky > 1) {
    sw = (src.w + kx - 1) ~/ kx;
    sh = (src.h + ky - 1) ~/ ky;
    sp = Uint8List(sw * sh);
    for (var y = 0; y < sh; y++) {
      final ye = math.min(src.h, (y + 1) * ky);
      for (var x = 0; x < sw; x++) {
        final xe = math.min(src.w, (x + 1) * kx);
        var sum = 0, n = 0;
        for (var sy = y * ky; sy < ye; sy++) {
          for (var sx = x * kx; sx < xe; sx++) {
            sum += src.px[sy * src.w + sx];
            n++;
          }
        }
        sp[y * sw + x] = (sum / n).round();
      }
    }
  }
  final out = GrayPlane.filled(x0, y0, x1 - x0, y1 - y0, src.outside);
  // a point behind the horizon of the perspective shows nothing
  final seen = depth(m, applyHomography(fwd, frame.center)).sign;
  final maxX = src.w / kx, maxY = src.h / ky;
  for (var y = 0; y < out.h; y++) {
    final py = y0 + y + 0.5;
    for (var x = 0; x < out.w; x++) {
      final px = x0 + x + 0.5;
      final w = m[6] * px + m[7] * py + m[8];
      if (w * seen <= 1e-9) continue;
      final u = ((m[0] * px + m[1] * py + m[2]) / w - src.x) / kx;
      final v = ((m[3] * px + m[4] * py + m[5]) / w - src.y) / ky;
      if (u < 0 || v < 0 || u > maxX || v > maxY) continue;
      final fx = u - 0.5, fy = v - 0.5;
      final ix = fx.floor(), iy = fy.floor();
      final tx = fx - ix, ty = fy - iy;
      final cx0 = ix.clamp(0, sw - 1), cx1 = (ix + 1).clamp(0, sw - 1);
      final r0 = iy.clamp(0, sh - 1) * sw, r1 = (iy + 1).clamp(0, sh - 1) * sw;
      out.px[y * out.w + x] =
          ((sp[r0 + cx0] * (1 - tx) + sp[r0 + cx1] * tx) * (1 - ty) +
                  (sp[r1 + cx0] * (1 - tx) + sp[r1 + cx1] * tx) * ty)
              .round();
    }
  }
  return out;
}

double _quadArea(List<Offset> q) {
  var s = 0.0;
  for (var i = 0; i < 4; i++) {
    final a = q[i], b = q[(i + 1) % 4];
    s += a.dx * b.dy - b.dx * a.dy;
  }
  return s / 2;
}

/// Every corner turns the same way: only then the perspective is defined
/// all over the quad.
bool quadIsConvex(List<Offset> q) {
  if (q.length != 4) return false;
  var sign = 0.0;
  for (var i = 0; i < 4; i++) {
    final a = q[(i + 1) % 4] - q[i], b = q[(i + 2) % 4] - q[(i + 1) % 4];
    final cross = a.dx * b.dy - a.dy * b.dx;
    if (cross.abs() < 1e-3) return false;
    if (sign == 0) sign = cross.sign;
    if (cross.sign != sign) return false;
  }
  return true;
}

/// Bounding box of the quad.
Rect quadBounds(List<Offset> q) => Rect.fromLTRB(
  q.map((p) => p.dx).reduce(math.min),
  q.map((p) => p.dy).reduce(math.min),
  q.map((p) => p.dx).reduce(math.max),
  q.map((p) => p.dy).reduce(math.max),
);

/// What dragging a handle of the transform frame does.
enum TransformMode {
  /// Corners and sides scale.
  free,

  /// Every corner goes where it is dragged; a side slants.
  distort,

  /// The corner next to the dragged one mirrors its movement.
  perspective,
}

/// Handles of the transform frame: 1..4 corners (TL, TR, BR, BL),
/// 5..8 sides (top, right, bottom, left). Returns [q] with the handle
/// moved by [d], or null when the frame would fold over or vanish.
List<Offset>? quadDragged(
  List<Offset> q,
  int handle,
  Offset d,
  TransformMode mode, {
  bool keepRatio = false,
}) {
  final next = List.of(q);
  final corner = handle - 1, edge = handle - 5;
  if (mode == TransformMode.free) {
    if (handle <= 4) {
      final fixed = q[(corner + 2) % 4];
      final diag = q[corner] - fixed;
      if (keepRatio) {
        final to = diag + d;
        final s = (to.dx * diag.dx + to.dy * diag.dy) / diag.distanceSquared;
        for (var i = 0; i < 4; i++) {
          next[i] = fixed + (q[i] - fixed) * s;
        }
        return s < 0.01 || !quadIsConvex(next) ? null : next;
      }
      // stretch along both sides that meet at the opposite corner
      final u = q[(corner + 1) % 4] - fixed, v = q[(corner + 3) % 4] - fixed;
      final det = u.dx * v.dy - u.dy * v.dx;
      if (det.abs() < 1e-9) return null;
      Offset local(Offset p) => Offset(
        (p.dx * v.dy - p.dy * v.dx) / det,
        (u.dx * p.dy - u.dy * p.dx) / det,
      );
      final was = local(diag), now = local(diag + d);
      final su = now.dx / was.dx, sv = now.dy / was.dy;
      if (su < 0.01 || sv < 0.01) return null;
      for (var i = 0; i < 4; i++) {
        final l = local(q[i] - fixed);
        next[i] = fixed + u * (l.dx * su) + v * (l.dy * sv);
      }
      return quadIsConvex(next) ? next : null;
    }
    // a side: scale away from the opposite one
    final a = q[edge], b = q[(edge + 1) % 4];
    final far = (q[(edge + 2) % 4] + q[(edge + 3) % 4]) / 2;
    final axis = (a + b) / 2 - far;
    final along = b - a;
    final det = axis.dx * along.dy - axis.dy * along.dx;
    if (det.abs() < 1e-9) return null;
    final grow = (d.dx * along.dy - d.dy * along.dx) / det;
    if (1 + grow < 0.01) return null;
    for (var i = 0; i < 4; i++) {
      final r = q[i] - far;
      final t = (r.dx * along.dy - r.dy * along.dx) / det;
      next[i] = q[i] + axis * (t * grow);
    }
    return quadIsConvex(next) ? next : null;
  }
  if (handle > 4) {
    next[edge] += d;
    next[(edge + 1) % 4] += d;
  } else if (mode == TransformMode.distort) {
    next[corner] += d;
  } else {
    // along the side the drag follows most; its other end mirrors
    final odd = corner.isOdd;
    final h = odd ? (corner + 3) % 4 : corner + 1;
    final v = odd ? (corner + 1) % 4 : (corner + 3) % 4;
    Offset unit(Offset p) => p.distance < 1e-9 ? Offset.zero : p / p.distance;
    final uh = unit(q[h] - q[corner]), uv = unit(q[v] - q[corner]);
    final dh = d.dx * uh.dx + d.dy * uh.dy, dv = d.dx * uv.dx + d.dy * uv.dy;
    final (other, move) = dh.abs() >= dv.abs() ? (h, uh * dh) : (v, uv * dv);
    next[corner] += move;
    next[other] -= move;
  }
  return quadIsConvex(next) ? next : null;
}

/// [q] mirrored about its centre, left-right or upside down on the screen.
List<Offset> quadFlipped(List<Offset> q, {required bool horizontal}) {
  final c = quadBounds(q).center;
  return [
    for (final p in q)
      horizontal
          ? Offset(2 * c.dx - p.dx, p.dy)
          : Offset(p.dx, 2 * c.dy - p.dy),
  ];
}

Offset quadCenter(List<Offset> q) => Offset(
  (q[0].dx + q[1].dx + q[2].dx + q[3].dx) / 4,
  (q[0].dy + q[1].dy + q[2].dy + q[3].dy) / 4,
);

List<Offset> quadTranslated(List<Offset> q, Offset d) => [
  for (final p in q) p + d,
];

List<Offset> quadRotated(List<Offset> q, double angle) {
  final c = quadCenter(q);
  final cos = math.cos(angle);
  final sin = math.sin(angle);
  return [
    for (final p in q)
      Offset(
        c.dx + (p.dx - c.dx) * cos - (p.dy - c.dy) * sin,
        c.dy + (p.dx - c.dx) * sin + (p.dy - c.dy) * cos,
      ),
  ];
}

/// Inside the (convex) quad.
bool pointInQuad(List<Offset> q, Offset p) {
  final side = _quadArea(q).sign;
  for (var i = 0; i < 4; i++) {
    final e = q[(i + 1) % 4] - q[i], r = p - q[i];
    if ((e.dx * r.dy - e.dy * r.dx) * side < 0) return false;
  }
  return true;
}
