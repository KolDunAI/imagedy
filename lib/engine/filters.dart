import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'selection.dart';

enum FilterKind { blur, denoise, sharpen }

/// A pixel filter with its settings.
class FilterSettings {
  const FilterSettings({
    required this.kind,
    this.radius = 6,
    this.amount = 0.5,
    this.colorAmount = 0.7,
  });

  final FilterKind kind;

  /// Blur / sharpen radius in pixels.
  final double radius;

  /// Strength 0..1: brightness noise for [FilterKind.denoise], contrast of
  /// the edges for [FilterKind.sharpen]. Blur ignores it.
  final double amount;

  /// [FilterKind.denoise]: strength 0..1 against colour specks.
  final double colorAmount;

  FilterSettings copyWith({
    double? radius,
    double? amount,
    double? colorAmount,
  }) => FilterSettings(
    kind: kind,
    radius: radius ?? this.radius,
    amount: amount ?? this.amount,
    colorAmount: colorAmount ?? this.colorAmount,
  );
}

/// Runs [settings] over [src] and returns a new image. With [selection] only
/// selected pixels change (soft edges blend), and a blur gathers colour from
/// selected pixels only, so an object next to a blurred background leaves no
/// halo around itself.
img.Image applyFilter(
  img.Image src,
  FilterSettings settings, {
  SelectionMask? selection,
}) {
  final w = src.width, h = src.height, n = w * h;
  final bytes = src.getBytes(order: img.ChannelOrder.rgba);
  Uint8List? mask;
  if (selection != null) {
    mask = Uint8List(n);
    for (var y = 0, i = 0; y < h; y++) {
      for (var x = 0; x < w; x++, i++) {
        mask[i] = selection.alphaAt(x, y);
      }
    }
  }
  final out = _run(bytes, mask, w, h, settings);
  return img.Image.fromBytes(
    width: w,
    height: h,
    bytes: out.buffer,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
}

/// [applyFilter] in a background isolate, so the interface stays responsive.
Future<img.Image> applyFilterInBackground(
  img.Image src,
  FilterSettings settings, {
  SelectionMask? selection,
}) => Isolate.run(() => applyFilter(src, settings, selection: selection));

Uint8List _run(Uint8List src, Uint8List? mask, int w, int h, FilterSettings s) {
  final n = w * h;
  final out = Uint8List.fromList(src);
  void store(int i, double r, double g, double b, [double? alpha]) {
    final o = i * 4;
    final t = mask == null ? 1.0 : mask[i] / 255;
    if (t == 0) return;
    int mix(int old, double v) => (old + (v - old) * t).round().clamp(0, 255);
    if (alpha != null) {
      // Blend premultiplied so transparent pixels bring no colour along.
      final a0 = src[o + 3].toDouble();
      final a = a0 + (alpha - a0) * t;
      if (a > 0) {
        int channel(int old, double v) =>
            ((old * a0 * (1 - t) + v * alpha * t) / a).round().clamp(0, 255);
        out[o] = channel(src[o], r);
        out[o + 1] = channel(src[o + 1], g);
        out[o + 2] = channel(src[o + 2], b);
      }
      out[o + 3] = a.round().clamp(0, 255);
      return;
    }
    out[o] = mix(src[o], r);
    out[o + 1] = mix(src[o + 1], g);
    out[o + 2] = mix(src[o + 2], b);
  }

  switch (s.kind) {
    case FilterKind.blur:
      if (s.radius <= 0) return out;
      // Weighted blur: colour by alpha × selection, alpha by selection.
      final colorWeight = Float32List(n), maskWeight = Float32List(n);
      final c = [for (var k = 0; k < 3; k++) Float32List(n)];
      final alpha = Float32List(n);
      for (var i = 0, o = 0; i < n; i++, o += 4) {
        final m = mask == null ? 1.0 : mask[i] / 255;
        final cw = m * src[o + 3] / 255;
        maskWeight[i] = m;
        colorWeight[i] = cw;
        alpha[i] = m * src[o + 3];
        c[0][i] = src[o] * cw;
        c[1][i] = src[o + 1] * cw;
        c[2][i] = src[o + 2] * cw;
      }
      for (final plane in [
        ...c,
        colorWeight,
        alpha,
        if (mask != null) maskWeight,
      ]) {
        gaussianBlurPlane(plane, w, h, s.radius);
      }
      for (var i = 0; i < n; i++) {
        final cw = colorWeight[i];
        if (cw < 1e-4 || maskWeight[i] < 1e-4) continue;
        store(
          i,
          c[0][i] / cw,
          c[1][i] / cw,
          c[2][i] / cw,
          alpha[i] / maskWeight[i],
        );
      }
    case FilterKind.sharpen:
      if (s.radius <= 0 || s.amount <= 0) return out;
      final luma = _luma(src, n);
      final soft = Float32List.fromList(luma);
      gaussianBlurPlane(soft, w, h, s.radius);
      final gain = s.amount * 2;
      for (var i = 0, o = 0; i < n; i++, o += 4) {
        // Same shift for all channels keeps the hue.
        final d = (luma[i] - soft[i]) * gain;
        store(i, src[o] + d, src[o + 1] + d, src[o + 2] + d);
      }
    case FilterKind.denoise:
      final y = _luma(src, n);
      final cb = Float32List(n), cr = Float32List(n);
      for (var i = 0, o = 0; i < n; i++, o += 4) {
        cb[i] = src[o + 2] - y[i];
        cr[i] = src[o] - y[i];
      }
      // Guided filters smooth flat areas and stop at edges of the picture.
      final cleanY = s.amount <= 0
          ? y
          : _guided(y, y, w, h, 3, math.pow(4 + 26 * s.amount, 2).toDouble());
      if (s.colorAmount > 0) {
        final r = (2 + 8 * s.colorAmount).round();
        final eps = math.pow(3 + 17 * s.colorAmount, 2).toDouble();
        final b2 = _guided(cleanY, cb, w, h, r, eps);
        final r2 = _guided(cleanY, cr, w, h, r, eps);
        cb.setAll(0, b2);
        cr.setAll(0, r2);
      }
      for (var i = 0; i < n; i++) {
        final red = cleanY[i] + cr[i], blue = cleanY[i] + cb[i];
        final green = (cleanY[i] - 0.299 * red - 0.114 * blue) / 0.587;
        store(i, red, green, blue);
      }
  }
  return out;
}

Float32List _luma(Uint8List src, int n) {
  final y = Float32List(n);
  for (var i = 0, o = 0; i < n; i++, o += 4) {
    y[i] = 0.299 * src[o] + 0.587 * src[o + 1] + 0.114 * src[o + 2];
  }
  return y;
}

/// In-place Gaussian blur approximated by three box blurs; [sigma] is half
/// the visible radius. Edges repeat the border pixel.
void gaussianBlurPlane(Float32List p, int w, int h, double radius) {
  final sigma = math.max(0.3, radius / 2);
  // Box sizes whose repeated application has the wanted variance.
  const passes = 3;
  final ideal = math.sqrt(12 * sigma * sigma / passes + 1);
  var low = ideal.floor();
  if (low.isEven) low--;
  low = math.max(1, low);
  final m =
      ((12 * sigma * sigma -
                  passes * low * low -
                  4 * passes * low -
                  3 * passes) /
              (-4 * low - 4))
          .round();
  final tmp = Float32List(p.length);
  for (var k = 0; k < passes; k++) {
    final r = ((k < m ? low : low + 2) - 1) ~/ 2;
    if (r < 1) continue;
    _boxRows(p, tmp, w, h, r);
    _boxColumns(tmp, p, w, h, r);
  }
}

void _boxRows(Float32List src, Float32List dst, int w, int h, int r) {
  final scale = 1 / (2 * r + 1);
  for (var y = 0; y < h; y++) {
    final row = y * w, last = row + w - 1;
    var sum = 0.0;
    for (var x = -r; x <= r; x++) {
      sum += src[row + x.clamp(0, w - 1)];
    }
    for (var x = 0; x < w; x++) {
      dst[row + x] = sum * scale;
      sum +=
          src[math.min(row + x + r + 1, last)] -
          src[math.max(row + x - r, row)];
    }
  }
}

void _boxColumns(Float32List src, Float32List dst, int w, int h, int r) {
  final scale = 1 / (2 * r + 1);
  final sum = Float64List(w);
  for (var y = -r; y <= r; y++) {
    final row = y.clamp(0, h - 1) * w;
    for (var x = 0; x < w; x++) {
      sum[x] += src[row + x];
    }
  }
  for (var y = 0; y < h; y++) {
    final row = y * w;
    final add = math.min(y + r + 1, h - 1) * w;
    final sub = math.max(y - r, 0) * w;
    for (var x = 0; x < w; x++) {
      dst[row + x] = sum[x] * scale;
      sum[x] += src[add + x] - src[sub + x];
    }
  }
}

void _box(Float32List p, Float32List tmp, int w, int h, int r) {
  _boxRows(p, tmp, w, h, r);
  _boxColumns(tmp, p, w, h, r);
}

/// Edge-preserving guided filter (He et al.) of [p] steered by [guide].
Float32List _guided(
  Float32List guide,
  Float32List p,
  int w,
  int h,
  int r,
  double eps,
) {
  final n = w * h;
  final tmp = Float32List(n);
  final meanI = Float32List.fromList(guide);
  final meanP = Float32List.fromList(p);
  final corrI = Float32List(n), corrIp = Float32List(n);
  for (var i = 0; i < n; i++) {
    corrI[i] = guide[i] * guide[i];
    corrIp[i] = guide[i] * p[i];
  }
  for (final plane in [meanI, meanP, corrI, corrIp]) {
    _box(plane, tmp, w, h, r);
  }
  final a = corrI, b = corrIp;
  for (var i = 0; i < n; i++) {
    final variance = corrI[i] - meanI[i] * meanI[i];
    final k = (corrIp[i] - meanI[i] * meanP[i]) / (variance + eps);
    a[i] = k;
    b[i] = meanP[i] - k * meanI[i];
  }
  _box(a, tmp, w, h, r);
  _box(b, tmp, w, h, r);
  final out = Float32List(n);
  for (var i = 0; i < n; i++) {
    out[i] = a[i] * guide[i] + b[i];
  }
  return out;
}
