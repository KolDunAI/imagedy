import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset;

import 'package:image/image.dart' as img;

import 'compositor.dart' show rgbaBytes;

/// Edge map + "live wire" path search for the magnetic lasso.
///
/// The image is reduced to luminance (weighted by alpha), a Sobel gradient
/// gives the edge strength, and the cost of walking over a pixel is low on
/// strong edges and high on flat areas. [path] finds the cheapest 8-connected
/// route between two points with Dijkstra inside a window around them, so
/// the segment hugs the nearest contour the way Photoshop's magnetic lasso
/// does.
class MagneticLasso {
  MagneticLasso._(this.width, this.height, this.edge, this._cost);

  factory MagneticLasso.fromImage(img.Image image) {
    final w = image.width, h = image.height;
    final px = rgbaBytes(image);
    final lum = Float32List(w * h);
    for (var i = 0, p = 0; p < lum.length; i += 4, p++) {
      final a = px[i + 3] / 255.0;
      lum[p] = (0.299 * px[i] + 0.587 * px[i + 1] + 0.114 * px[i + 2]) * a;
    }
    final edge = Float32List(w * h);
    var maxG = 1e-6;
    for (var y = 0; y < h; y++) {
      final ym = y > 0 ? y - 1 : 0, yp = y < h - 1 ? y + 1 : h - 1;
      for (var x = 0; x < w; x++) {
        final xm = x > 0 ? x - 1 : 0, xp = x < w - 1 ? x + 1 : w - 1;
        double l(int xx, int yy) => lum[yy * w + xx];
        final gx =
            (l(xp, ym) + 2 * l(xp, y) + l(xp, yp)) -
            (l(xm, ym) + 2 * l(xm, y) + l(xm, yp));
        final gy =
            (l(xm, yp) + 2 * l(x, yp) + l(xp, yp)) -
            (l(xm, ym) + 2 * l(x, ym) + l(xp, ym));
        final g = math.sqrt(gx * gx + gy * gy);
        edge[y * w + x] = g;
        if (g > maxG) maxG = g;
      }
    }
    // Normalise against a high percentile so one very hard edge does not
    // flatten every other contour.
    final sample = <double>[];
    final step = math.max(1, (w * h) ~/ 20000);
    for (var i = 0; i < edge.length; i += step) {
      sample.add(edge[i]);
    }
    sample.sort();
    final ref = math.max(
      sample[(sample.length * 0.98).floor().clamp(0, sample.length - 1)],
      maxG * 0.25,
    );
    final cost = Float32List(w * h);
    for (var i = 0; i < edge.length; i++) {
      final e = (edge[i] / ref).clamp(0.0, 1.0);
      edge[i] = e;
      // Flat areas cost ~1, strong edges ~0.03.
      cost[i] = 0.03 + math.pow(1 - e, 2).toDouble();
    }
    return MagneticLasso._(w, h, edge, cost);
  }

  final int width;
  final int height;

  /// Normalised edge strength 0..1 per pixel.
  final Float32List edge;
  final Float32List _cost;

  /// Move [p] to the strongest edge pixel within [radius] (Photoshop's
  /// "width" setting). Returns [p] when there is no noticeable edge.
  Offset snap(Offset p, int radius) {
    final cx = p.dx.floor().clamp(0, width - 1);
    final cy = p.dy.floor().clamp(0, height - 1);
    var bestScore = -1.0;
    var bx = -1, by = -1;
    final r2 = radius * radius;
    for (
      var y = math.max(0, cy - radius);
      y <= math.min(height - 1, cy + radius);
      y++
    ) {
      for (
        var x = math.max(0, cx - radius);
        x <= math.min(width - 1, cx + radius);
        x++
      ) {
        final d2 = (x - cx) * (x - cx) + (y - cy) * (y - cy);
        if (d2 > r2) continue;
        final e = edge[y * width + x];
        if (e < 0.12) continue; // noise, not a contour
        // Strong edges win; distance breaks near-ties.
        final score = e - 0.15 * math.sqrt(d2) / math.max(1, radius);
        if (score > bestScore) {
          bestScore = score;
          bx = x;
          by = y;
        }
      }
    }
    if (bx < 0) return p;
    return Offset(bx + 0.5, by + 0.5);
  }

  /// Cheapest path from [from] to [to] (inclusive, pixel centres) along
  /// edges. The search window is the bounding box of both points grown by
  /// [margin]; overly large windows fall back to a straight segment.
  List<Offset> path(Offset from, Offset to, {int margin = 24}) {
    final ax = from.dx.floor().clamp(0, width - 1);
    final ay = from.dy.floor().clamp(0, height - 1);
    final bx = to.dx.floor().clamp(0, width - 1);
    final by = to.dy.floor().clamp(0, height - 1);
    if (ax == bx && ay == by) return [Offset(bx + 0.5, by + 0.5)];
    final x0 = math.max(0, math.min(ax, bx) - margin);
    final y0 = math.max(0, math.min(ay, by) - margin);
    final x1 = math.min(width - 1, math.max(ax, bx) + margin);
    final y1 = math.min(height - 1, math.max(ay, by) + margin);
    final ww = x1 - x0 + 1, hh = y1 - y0 + 1;
    if (ww * hh > 400000) {
      return [Offset(ax + 0.5, ay + 0.5), Offset(bx + 0.5, by + 0.5)];
    }
    final n = ww * hh;
    final dist = Float64List(n)..fillRange(0, n, double.infinity);
    final prev = Int32List(n)..fillRange(0, n, -1);
    final done = Uint8List(n);
    final heap = _Heap();
    final start = (ay - y0) * ww + (ax - x0);
    final target = (by - y0) * ww + (bx - x0);
    dist[start] = 0;
    heap.push(0, start);
    const diag = 1.41421356;
    while (heap.isNotEmpty) {
      final cur = heap.pop();
      if (done[cur] == 1) continue;
      done[cur] = 1;
      if (cur == target) break;
      final cx = cur % ww, cy = cur ~/ ww;
      final d0 = dist[cur];
      for (var dy = -1; dy <= 1; dy++) {
        final ny = cy + dy;
        if (ny < 0 || ny >= hh) continue;
        for (var dx = -1; dx <= 1; dx++) {
          if (dx == 0 && dy == 0) continue;
          final nx = cx + dx;
          if (nx < 0 || nx >= ww) continue;
          final ni = ny * ww + nx;
          if (done[ni] == 1) continue;
          final c = _cost[(ny + y0) * width + (nx + x0)];
          final nd = d0 + (dx != 0 && dy != 0 ? c * diag : c);
          if (nd < dist[ni]) {
            dist[ni] = nd;
            prev[ni] = cur;
            heap.push(nd, ni);
          }
        }
      }
    }
    if (prev[target] < 0) {
      return [Offset(ax + 0.5, ay + 0.5), Offset(bx + 0.5, by + 0.5)];
    }
    final out = <Offset>[];
    for (var i = target; i >= 0; i = prev[i]) {
      out.add(Offset(i % ww + x0 + 0.5, i ~/ ww + y0 + 0.5));
      if (i == start) break;
    }
    return _dropCollinear(out.reversed.toList());
  }

  static List<Offset> _dropCollinear(List<Offset> pts) {
    if (pts.length < 3) return pts;
    final out = <Offset>[pts.first];
    for (var i = 1; i < pts.length - 1; i++) {
      final a = out.last, b = pts[i], c = pts[i + 1];
      final cross =
          (b.dx - a.dx) * (c.dy - a.dy) - (b.dy - a.dy) * (c.dx - a.dx);
      if (cross.abs() > 1e-6) out.add(b);
    }
    out.add(pts.last);
    return out;
  }
}

/// Minimal binary min-heap of (key, value) pairs.
class _Heap {
  final List<double> _k = [];
  final List<int> _v = [];

  bool get isNotEmpty => _k.isNotEmpty;

  void push(double key, int value) {
    _k.add(key);
    _v.add(value);
    var i = _k.length - 1;
    while (i > 0) {
      final p = (i - 1) >> 1;
      if (_k[p] <= _k[i]) break;
      _swap(i, p);
      i = p;
    }
  }

  int pop() {
    final top = _v[0];
    final lastK = _k.removeLast();
    final lastV = _v.removeLast();
    if (_k.isNotEmpty) {
      _k[0] = lastK;
      _v[0] = lastV;
      var i = 0;
      final n = _k.length;
      while (true) {
        final l = 2 * i + 1, r = l + 1;
        var m = i;
        if (l < n && _k[l] < _k[m]) m = l;
        if (r < n && _k[r] < _k[m]) m = r;
        if (m == i) break;
        _swap(i, m);
        i = m;
      }
    }
    return top;
  }

  void _swap(int a, int b) {
    final k = _k[a];
    _k[a] = _k[b];
    _k[b] = k;
    final v = _v[a];
    _v[a] = _v[b];
    _v[b] = v;
  }
}
