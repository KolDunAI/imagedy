import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;

/// How a newly created selection combines with the existing one.
enum SelectionCombine { replace, add, subtract, intersect, xor }

/// A per-pixel selection mask over a document-sized grid.
/// Alpha 255 = fully selected, 0 = not selected (feathered edges in between).
class SelectionMask {
  SelectionMask(this.width, this.height, [Uint8List? alpha])
    : alpha = alpha ?? Uint8List(width * height) {
    if (this.alpha.length != width * height) {
      throw ArgumentError('mask size mismatch');
    }
  }

  final int width;
  final int height;
  final Uint8List alpha;

  SelectionMask clone() =>
      SelectionMask(width, height, Uint8List.fromList(alpha));

  int idx(int x, int y) => y * width + x;

  int alphaAt(int x, int y) {
    if (x < 0 || y < 0 || x >= width || y >= height) return 0;
    return alpha[idx(x, y)];
  }

  void setAt(int x, int y, int v) {
    if (x < 0 || y < 0 || x >= width || y >= height) return;
    alpha[idx(x, y)] = v.clamp(0, 255);
  }

  bool get isEmpty {
    for (final v in alpha) {
      if (v != 0) return false;
    }
    return true;
  }

  bool get isFull {
    for (final v in alpha) {
      if (v != 255) return false;
    }
    return true;
  }

  /// Bounding box of selected pixels, or null when empty.
  Rect? get bounds {
    var minX = width, minY = height, maxX = -1, maxY = -1;
    for (var y = 0; y < height; y++) {
      final row = y * width;
      for (var x = 0; x < width; x++) {
        if (alpha[row + x] != 0) {
          if (x < minX) minX = x;
          if (x > maxX) maxX = x;
          if (y < minY) minY = y;
          if (y > maxY) maxY = y;
        }
      }
    }
    if (maxX < 0) return null;
    return Rect.fromLTRB(
      minX.toDouble(),
      minY.toDouble(),
      maxX + 1.0,
      maxY + 1.0,
    );
  }

  factory SelectionMask.filled(int w, int h) =>
      SelectionMask(w, h, Uint8List.fromList(List.filled(w * h, 255)));

  factory SelectionMask.rectangle(int w, int h, Rect rect) {
    final m = SelectionMask(w, h);
    final x0 = rect.left.floor().clamp(0, w);
    final y0 = rect.top.floor().clamp(0, h);
    final x1 = rect.right.ceil().clamp(0, w);
    final y1 = rect.bottom.ceil().clamp(0, h);
    for (var y = y0; y < y1; y++) {
      for (var x = x0; x < x1; x++) {
        m.alpha[y * w + x] = 255;
      }
    }
    return m;
  }

  factory SelectionMask.ellipse(int w, int h, Rect rect) {
    final m = SelectionMask(w, h);
    final cx = rect.center.dx;
    final cy = rect.center.dy;
    final rx = math.max(0.5, rect.width / 2);
    final ry = math.max(0.5, rect.height / 2);
    final x0 = rect.left.floor().clamp(0, w);
    final y0 = rect.top.floor().clamp(0, h);
    final x1 = rect.right.ceil().clamp(0, w);
    final y1 = rect.bottom.ceil().clamp(0, h);
    for (var y = y0; y < y1; y++) {
      for (var x = x0; x < x1; x++) {
        final dx = (x + 0.5 - cx) / rx;
        final dy = (y + 0.5 - cy) / ry;
        if (dx * dx + dy * dy <= 1) m.alpha[y * w + x] = 255;
      }
    }
    return m;
  }

  /// Filled polygon (lasso). Uses even-odd ray casting per pixel inside
  /// the polygon's bounding box — fine for document sizes we target.
  factory SelectionMask.polygon(int w, int h, List<Offset> points) {
    final m = SelectionMask(w, h);
    if (points.length < 3) return m;
    var minX = w, minY = h, maxX = 0, maxY = 0;
    for (final p in points) {
      minX = math.min(minX, p.dx.floor());
      minY = math.min(minY, p.dy.floor());
      maxX = math.max(maxX, p.dx.ceil());
      maxY = math.max(maxY, p.dy.ceil());
    }
    minX = minX.clamp(0, w);
    minY = minY.clamp(0, h);
    maxX = maxX.clamp(0, w);
    maxY = maxY.clamp(0, h);
    // Scanline fill: per row, intersect the polygon edges with the row's
    // horizontal line and fill between crossing pairs. This is
    // O(height x edges) instead of O(pixels x edges), which matters for
    // hand-drawn lassos with hundreds of points.
    final crossings = <double>[];
    for (var y = minY; y < maxY; y++) {
      final py = y + 0.5;
      crossings.clear();
      for (var i = 0, j = points.length - 1; i < points.length; j = i++) {
        final xi = points[i].dx, yi = points[i].dy;
        final xj = points[j].dx, yj = points[j].dy;
        if ((yi > py) == (yj > py)) continue;
        crossings.add((xj - xi) * (py - yi) / (yj - yi) + xi);
      }
      if (crossings.length < 2) continue;
      crossings.sort();
      for (var k = 0; k + 1 < crossings.length; k += 2) {
        var x0 = crossings[k].floor().clamp(minX, maxX);
        var x1 = crossings[k + 1].ceil().clamp(minX, maxX);
        for (var x = x0; x < x1; x++) {
          m.alpha[y * w + x] = 255;
        }
      }
    }
    return m;
  }

  void invert() {
    for (var i = 0; i < alpha.length; i++) {
      alpha[i] = 255 - alpha[i];
    }
  }

  void clear() => alpha.fillRange(0, alpha.length, 0);

  /// Combine [other] into this mask according to [mode].
  void combineWith(SelectionMask other, SelectionCombine mode) {
    assert(other.width == width && other.height == height);
    switch (mode) {
      case SelectionCombine.replace:
        alpha.setAll(0, other.alpha);
      case SelectionCombine.add:
        for (var i = 0; i < alpha.length; i++) {
          alpha[i] = math.max(alpha[i], other.alpha[i]);
        }
      case SelectionCombine.subtract:
        for (var i = 0; i < alpha.length; i++) {
          alpha[i] = (alpha[i] * (255 - other.alpha[i]) / 255).round();
        }
      case SelectionCombine.intersect:
        for (var i = 0; i < alpha.length; i++) {
          alpha[i] = (alpha[i] * other.alpha[i] / 255).round();
        }
      case SelectionCombine.xor:
        for (var i = 0; i < alpha.length; i++) {
          final a = alpha[i], b = other.alpha[i];
          // XOR: selected if exactly one of the two is selected.
          alpha[i] = ((a > 0) != (b > 0)) ? 255 : 0;
        }
    }
  }

  /// Separable box blur. [radius] in pixels; 0 is a no-op. Two passes
  /// approximate a Gaussian well enough for selection feathering.
  void feather(int radius) {
    if (radius <= 0) return;
    var cur = alpha;
    for (var pass = 0; pass < 2; pass++) {
      cur = _boxBlurPass(cur, width, height, radius, horizontal: true);
      cur = _boxBlurPass(cur, width, height, radius, horizontal: false);
    }
    alpha.setAll(0, cur);
  }

  static Uint8List _boxBlurPass(
    Uint8List src,
    int w,
    int h,
    int r, {
    required bool horizontal,
  }) {
    final dst = Uint8List(src.length);
    final len = horizontal ? w : h;
    final count = 2 * r + 1;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        var sum = 0;
        for (var k = -r; k <= r; k++) {
          var xx = horizontal ? x + k : x;
          var yy = horizontal ? y : y + k;
          xx = xx.clamp(0, w - 1);
          yy = yy.clamp(0, h - 1);
          sum += src[yy * w + xx];
        }
        // `len` unused beyond docs; keep loop vars referenced for clarity.
        assert(len > 0);
        dst[y * w + x] = (sum / count).round();
      }
    }
    return dst;
  }

  /// Expand selected area by [radius] px (square maximum filter).
  void dilate(int radius) => _morph(radius, grow: true);

  /// Shrink selected area by [radius] px. The canvas border counts as an
  /// edge, unless [keepBorder] is set.
  void erode(int radius, {bool keepBorder = false}) =>
      _morph(radius, grow: false, keepBorder: keepBorder);

  /// Close holes and gaps up to 2 × [radius] px wide; the outer edge stays.
  void closeGaps(int radius) {
    dilate(radius);
    erode(radius, keepBorder: true);
  }

  /// Drops specks an object model found elsewhere: parts not connected to
  /// (x, y) that are smaller than [share] of the part that is.
  void dropSpecks(int x, int y, {double share = 0.05}) {
    if (alphaAt(x, y) == 0) return;
    final part = Int32List(alpha.length);
    final sizes = <int>[0];
    final open = <int>[];
    for (var start = 0; start < alpha.length; start++) {
      if (alpha[start] == 0 || part[start] != 0) continue;
      final id = sizes.length;
      var size = 0;
      void visit(int i) {
        if (alpha[i] == 0 || part[i] != 0) return;
        part[i] = id;
        open.add(i);
      }

      visit(start);
      while (open.isNotEmpty) {
        final i = open.removeLast();
        size++;
        final px = i % width;
        if (px > 0) visit(i - 1);
        if (px < width - 1) visit(i + 1);
        if (i >= width) visit(i - width);
        if (i + width < alpha.length) visit(i + width);
      }
      sizes.add(size);
    }
    final least = sizes[part[idx(x, y)]] * share;
    for (var i = 0; i < alpha.length; i++) {
      if (part[i] != 0 && sizes[part[i]] < least) alpha[i] = 0;
    }
  }

  /// Object models leave the outermost pixels of the canvas unselected:
  /// continue the selection over the last [margin] rows and columns.
  void extendToBorder([int margin = 2]) {
    if (width <= 2 * margin || height <= 2 * margin) return;
    for (var y = 0; y < height; y++) {
      final row = y * width;
      final left = alpha[row + margin], right = alpha[row + width - 1 - margin];
      for (var x = 0; x < margin; x++) {
        alpha[row + x] = math.max(alpha[row + x], left);
        final r = row + width - 1 - x;
        alpha[r] = math.max(alpha[r], right);
      }
    }
    for (var x = 0; x < width; x++) {
      final top = alpha[margin * width + x];
      final bottom = alpha[(height - 1 - margin) * width + x];
      for (var y = 0; y < margin; y++) {
        alpha[y * width + x] = math.max(alpha[y * width + x], top);
        final b = (height - 1 - y) * width + x;
        alpha[b] = math.max(alpha[b], bottom);
      }
    }
  }

  /// Maximum / minimum over a square of side 2 × [radius] + 1, as a pass over
  /// the rows and one over the columns (van Herk), so the time does not
  /// depend on the radius.
  void _morph(int radius, {required bool grow, bool keepBorder = false}) {
    if (radius < 1) return;
    // shrinking is growing of the unselected part
    final flip = grow ? 0 : 255;
    final outside = grow || keepBorder ? 0 : 255;
    void line(int start, int step, int n) {
      final size = 2 * radius + 1, len = n + 2 * radius;
      final fwd = Uint8List(len), back = Uint8List(len);
      int at(int i) {
        final p = i - radius;
        return p < 0 || p >= n ? outside : alpha[start + p * step] ^ flip;
      }

      for (var i = 0; i < len; i++) {
        final v = at(i);
        fwd[i] = i % size == 0 ? v : math.max(fwd[i - 1], v);
      }
      for (var i = len - 1; i >= 0; i--) {
        final v = at(i);
        back[i] = i == len - 1 || (i + 1) % size == 0
            ? v
            : math.max(back[i + 1], v);
      }
      for (var p = 0; p < n; p++) {
        alpha[start + p * step] = math.max(back[p], fwd[p + size - 1]) ^ flip;
      }
    }

    for (var y = 0; y < height; y++) {
      line(y * width, 1, width);
    }
    for (var x = 0; x < width; x++) {
      line(x, width, height);
    }
  }
}
