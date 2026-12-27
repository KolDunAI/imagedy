import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'paint_ops.dart' show pixelAt;

/// Trimap for the detailed second matting round, from the [coarse] alpha of
/// the first: 255 subject, 0 background, 128 to be found out. The band is
/// narrow where the edge is clear and wide where hair was seen. Spots inside
/// the subject that look like the old background and touch the band (wall
/// seen between strands) are asked about again.
Uint8List detailTrimap(img.Image src, Uint8List coarse) {
  final w = src.width, h = src.height;
  final inner = spreadAlpha(coarse, w, h, 4);
  final outer = spreadAlpha(coarse, w, h, 6, grow: true);
  final tri = Uint8List(w * h);
  for (var i = 0; i < tri.length; i++) {
    tri[i] = inner[i] > 247
        ? 255
        : outer[i] < 10
        ? 0
        : 128;
  }
  final behind = ColorBleed(src, coarse, subject: false);
  if (behind.empty) return tri;
  final reach = math.max(24, (math.max(w, h) * 0.0235).round());
  final deep = spreadAlpha(tri, w, h, reach);
  final usual = _LocalMean(src, tri);
  final b = Float64List(3), f = Float64List(3);
  final spots = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = y * w + x;
      if (tri[i] != 255 || deep[i] == 255) continue;
      behind.sample(x, y, b);
      if (!usual.sample(x, y, f)) continue;
      final (own, apart) = _share(src, x, y, f, b);
      if (apart > 70 && own < 0.45) spots[i] = 255;
    }
  }
  final near = spreadAlpha(spots, w, h, 3, grow: true);
  final open = <int>[
    for (var i = 0; i < tri.length; i++)
      if (tri[i] == 128) i,
  ];
  while (open.isNotEmpty) {
    final i = open.removeLast();
    final x = i % w;
    void visit(int j) {
      if (tri[j] != 255 || near[j] == 0) return;
      tri[j] = 128;
      open.add(j);
    }

    if (x > 0) visit(i - 1);
    if (x < w - 1) visit(i + 1);
    if (i >= w) visit(i - w);
    if (i + w < tri.length) visit(i + w);
  }
  return tri;
}

/// Lowers [alpha] in place where a pixel clearly has the colour of the
/// background and not of the subject around it: light haze between strands.
/// Only what [tri] left open is touched.
void limitByColor(img.Image src, Uint8List alpha, Uint8List tri) {
  final w = src.width, h = src.height;
  final subject = ColorBleed(src, alpha, subject: true);
  final behind = ColorBleed(src, alpha, subject: false);
  if (subject.empty || behind.empty) return;
  final f = Float64List(3), b = Float64List(3);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = y * w + x;
      final a = alpha[i];
      // Solid pixels stay: patterned cloth would get holes otherwise.
      if (a == 0 || a > 247 || tri[i] != 128) continue;
      behind.sample(x, y, b);
      subject.sample(x, y, f);
      final (own, apart) = _share(src, x, y, f, b);
      final t = ((apart - 50) / 60).clamp(0.0, 1.0);
      final trust = t * t * (3 - 2 * t);
      final top = math.min(a.toDouble(), (own / 0.75).clamp(0.0, 1.0) * 255);
      alpha[i] = (a + (top - a) * trust).round();
    }
  }
}

/// Where the pixel lies between background [b] (0) and subject [f] (1), and
/// how far these two are apart.
(double own, double apart) _share(
  img.Image src,
  int x,
  int y,
  Float64List f,
  Float64List b,
) {
  final c = pixelAt(src, x, y);
  final dr = f[0] - b[0], dg = f[1] - b[1], db = f[2] - b[2];
  final q = dr * dr + dg * dg + db * db;
  if (q < 1) return (1, 0);
  final v = (c.r - b[0]) * dr + (c.g - b[1]) * dg + (c.b - b[2]) * db;
  return ((v / q).clamp(0.0, 1.0), math.sqrt(q));
}

/// Average colour of the subject within about 40 pixels.
class _LocalMean {
  _LocalMean(img.Image src, Uint8List tri) {
    final w = src.width, h = src.height;
    _w = (w + _cell - 1) ~/ _cell;
    _h = (h + _cell - 1) ~/ _cell;
    final sums = Float64List(_w * _h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        if (tri[y * w + x] != 255) continue;
        final c = pixelAt(src, x, y);
        final o = ((y ~/ _cell) * _w + x ~/ _cell) * 4;
        sums[o] += c.r;
        sums[o + 1] += c.g;
        sums[o + 2] += c.b;
        sums[o + 3] += 1;
      }
    }
    _mean = Float64List(sums.length);
    for (var y = 0; y < _h; y++) {
      for (var x = 0; x < _w; x++) {
        for (var yy = math.max(0, y - 2); yy <= math.min(_h - 1, y + 2); yy++) {
          for (
            var xx = math.max(0, x - 2);
            xx <= math.min(_w - 1, x + 2);
            xx++
          ) {
            for (var k = 0; k < 4; k++) {
              _mean[(y * _w + x) * 4 + k] += sums[(yy * _w + xx) * 4 + k];
            }
          }
        }
      }
    }
  }

  static const _cell = 16;
  late final int _w, _h;
  late final Float64List _mean;

  bool sample(int x, int y, Float64List out) {
    final o = ((y ~/ _cell) * _w + x ~/ _cell) * 4;
    final n = _mean[o + 3];
    if (n <= 0) return false;
    for (var k = 0; k < 3; k++) {
      out[k] = _mean[o + k] / n;
    }
    return true;
  }
}

/// Smallest (or with [grow] largest) value within [r] pixels.
Uint8List spreadAlpha(Uint8List a, int w, int h, int r, {bool grow = false}) {
  Uint8List pass(Uint8List from, int step, int count, int lines, int jump) {
    final to = Uint8List(from.length);
    for (var l = 0; l < lines; l++) {
      for (var i = 0; i < count; i++) {
        final o = l * jump + i * step;
        var v = from[o];
        for (var d = -r; d <= r; d++) {
          final j = i + d;
          if (j < 0 || j >= count) continue;
          final n = from[l * jump + j * step];
          if (grow ? n > v : n < v) v = n;
        }
        to[o] = v;
      }
    }
    return to;
  }

  return pass(pass(a, 1, w, h, w), w, h, w, 1);
}

/// Colours of the certain subject (or background) spread smoothly over the
/// whole picture: averages of ever larger blocks fill what is unknown.
class ColorBleed {
  ColorBleed(img.Image src, Uint8List alpha, {required bool subject}) {
    final w = src.width, h = src.height;
    // pixels right at the edge already hold a bit of the other side
    final sure = spreadAlpha(alpha, w, h, 2, grow: !subject);
    _cell = math.max(1, (math.max(w, h) / 1024).ceil());
    var cw = (w + _cell - 1) ~/ _cell, ch = (h + _cell - 1) ~/ _cell;
    var level = Float32List(cw * ch * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final m = sure[y * w + x];
        if (subject ? m < 250 : m > 2) continue;
        final c = pixelAt(src, x, y);
        if (c.a < 250) continue;
        final o = ((y ~/ _cell) * cw + x ~/ _cell) * 4;
        level[o] += c.r;
        level[o + 1] += c.g;
        level[o + 2] += c.b;
        level[o + 3] += 1;
      }
    }
    for (var o = 0; o < level.length; o += 4) {
      final n = level[o + 3];
      if (n == 0) continue;
      empty = false;
      for (var k = 0; k < 4; k++) {
        level[o + k] /= n;
      }
    }
    _w = cw;
    _h = ch;
    if (empty) {
      _data = level;
      return;
    }
    final levels = [(level, cw, ch)];
    while (cw > 1 || ch > 1) {
      final nw = (cw + 1) ~/ 2, nh = (ch + 1) ~/ 2;
      final next = Float32List(nw * nh * 4);
      for (var y = 0; y < ch; y++) {
        for (var x = 0; x < cw; x++) {
          final o = (y * cw + x) * 4, t = ((y ~/ 2) * nw + x ~/ 2) * 4;
          for (var k = 0; k < 4; k++) {
            next[t + k] += level[o + k];
          }
        }
      }
      // colours stay multiplied by their weight; the weight is capped at 1
      for (var t = 0; t < next.length; t += 4) {
        final n = next[t + 3];
        if (n <= 1) continue;
        for (var k = 0; k < 4; k++) {
          next[t + k] /= n;
        }
      }
      levels.add((next, nw, nh));
      (level, cw, ch) = (next, nw, nh);
    }
    for (var i = levels.length - 2; i >= 0; i--) {
      final (fine, fw, fh) = levels[i];
      final (coarse, gw, gh) = levels[i + 1];
      final v = Float64List(4);
      for (var y = 0; y < fh; y++) {
        for (var x = 0; x < fw; x++) {
          final o = (y * fw + x) * 4;
          final gap = 1 - fine[o + 3];
          if (gap <= 0) continue;
          _bilinear(
            coarse,
            gw,
            gh,
            (x + 0.5) / 2 - 0.5,
            (y + 0.5) / 2 - 0.5,
            v,
          );
          if (v[3] <= 0) continue;
          for (var k = 0; k < 4; k++) {
            fine[o + k] += gap * v[k] / v[3];
          }
        }
      }
    }
    _data = levels.first.$1;
  }

  late final Float32List _data;
  late final int _w, _h, _cell;
  final Float64List _tmp = Float64List(4);

  /// Nothing certain was found.
  bool empty = true;

  void sample(int x, int y, Float64List out) {
    _bilinear(
      _data,
      _w,
      _h,
      (x + 0.5) / _cell - 0.5,
      (y + 0.5) / _cell - 0.5,
      _tmp,
    );
    final n = _tmp[3] <= 0 ? 1.0 : _tmp[3];
    for (var k = 0; k < 3; k++) {
      out[k] = _tmp[k] / n;
    }
  }

  static void _bilinear(
    Float32List d,
    int w,
    int h,
    double x,
    double y,
    Float64List out,
  ) {
    final fx = x.clamp(0.0, w - 1.0), fy = y.clamp(0.0, h - 1.0);
    final x0 = fx.floor(), y0 = fy.floor();
    final x1 = math.min(w - 1, x0 + 1), y1 = math.min(h - 1, y0 + 1);
    final tx = fx - x0, ty = fy - y0;
    for (var k = 0; k < 4; k++) {
      final a = d[(y0 * w + x0) * 4 + k], b = d[(y0 * w + x1) * 4 + k];
      final e = d[(y1 * w + x0) * 4 + k], f = d[(y1 * w + x1) * 4 + k];
      out[k] = (a + (b - a) * tx) * (1 - ty) + (e + (f - e) * tx) * ty;
    }
  }
}
