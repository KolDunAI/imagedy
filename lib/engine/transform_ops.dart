import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

import 'package:image/image.dart' as img;

import 'blend.dart';
import 'paint_ops.dart' show pixelAt, setPx;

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

int _bilinear(img.Image src, double fx, double fy, int ch) {
  final x0 = fx.floor();
  final y0 = fy.floor();
  final tx = fx - x0;
  final ty = fy - y0;
  double at(int x, int y) {
    final cx = x.clamp(0, src.width - 1);
    final cy = y.clamp(0, src.height - 1);
    final p = pixelAt(src, cx, cy);
    return ch == 0
        ? p.r.toDouble()
        : ch == 1
        ? p.g.toDouble()
        : ch == 2
        ? p.b.toDouble()
        : p.a.toDouble();
  }

  final v =
      at(x0, y0) * (1 - tx) * (1 - ty) +
      at(x0 + 1, y0) * tx * (1 - ty) +
      at(x0, y0 + 1) * (1 - tx) * ty +
      at(x0 + 1, y0 + 1) * tx * ty;
  return v.round().clamp(0, 255);
}

/// Warps [src] (which covers [srcRect] in document coords) into [dst]
/// through the homography srcRect -> [quad] (TL, TR, BR, BL), compositing
/// normal-over onto [dst]. Destination pixels outside the quad untouched.
void warpPerspectiveInto(
  img.Image dst,
  img.Image src,
  Rect srcRect,
  List<Offset> quad,
) {
  if (quad.length != 4 || src.width == 0 || src.height == 0) return;
  final h = homographyFromQuad(srcRect, quad);
  final hinv = invertHomography(h);
  var minX = dst.width, minY = dst.height, maxX = 0, maxY = 0;
  for (final p in quad) {
    minX = math.min(minX, p.dx.floor());
    minY = math.min(minY, p.dy.floor());
    maxX = math.max(maxX, p.dx.ceil());
    maxY = math.max(maxY, p.dy.ceil());
  }
  minX = minX.clamp(0, dst.width);
  minY = minY.clamp(0, dst.height);
  maxX = maxX.clamp(0, dst.width);
  maxY = maxY.clamp(0, dst.height);
  for (var y = minY; y < maxY; y++) {
    for (var x = minX; x < maxX; x++) {
      final sp = applyHomography(hinv, Offset(x + 0.5, y + 0.5));
      final fx = sp.dx - srcRect.left - 0.5;
      final fy = sp.dy - srcRect.top - 0.5;
      if (fx < -0.5 ||
          fy < -0.5 ||
          fx > src.width - 0.5 ||
          fy > src.height - 0.5) {
        continue;
      }
      final sampled = (
        r: _bilinear(src, fx, fy, 0),
        g: _bilinear(src, fx, fy, 1),
        b: _bilinear(src, fx, fy, 2),
        a: _bilinear(src, fx, fy, 3),
      );
      if (sampled.a == 0) continue;
      final d = pixelAt(dst, x, y);
      setPx(dst, x, y, compositePixel(d, sampled, BlendMode.normal, 1));
    }
  }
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

/// Local (u,v) of [p] in the quad frame anchored at TL with axes
/// TR-TL and BL-TL (u,v in 0..1 across the quad at rest).
Offset quadLocalPoint(List<Offset> q, Offset p) {
  final ex = q[1] - q[0];
  final ey = q[3] - q[0];
  final det = ex.dx * ey.dy - ex.dy * ey.dx;
  if (det.abs() < 1e-9) return const Offset(0.5, 0.5);
  final rel = p - q[0];
  return Offset(
    (rel.dx * ey.dy - rel.dy * ey.dx) / det,
    (ex.dx * rel.dy - ex.dy * rel.dx) / det,
  );
}

/// Quad corners from local bounds in the [frame] quad's own axes.
List<Offset> quadFromLocalBounds(
  List<Offset> frame,
  double minU,
  double maxU,
  double minV,
  double maxV,
) {
  if (maxU < minU + 0.02) maxU = minU + 0.02;
  if (maxV < minV + 0.02) maxV = minV + 0.02;
  final ex = frame[1] - frame[0];
  final ey = frame[3] - frame[0];
  Offset at(double u, double v) => frame[0] + ex * u + ey * v;
  return [at(minU, minV), at(maxU, minV), at(maxU, maxV), at(minU, maxV)];
}

/// Rotate handle position: above top-edge midpoint, away from centre.
Offset quadRotateHandle(List<Offset> q, double distance) {
  final topMid = (q[0] + q[1]) / 2;
  final c = quadCenter(q);
  var n = topMid - c;
  final len = n.distance;
  if (len < 1e-9) return topMid;
  n = n * (1 / len);
  return topMid + n * distance;
}

bool pointInQuad(List<Offset> q, Offset p) {
  final l = quadLocalPoint(q, p);
  return l.dx >= -0.02 && l.dx <= 1.02 && l.dy >= -0.02 && l.dy <= 1.02;
}
