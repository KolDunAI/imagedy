import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset;

import 'package:image/image.dart' as img;

import 'filters.dart';
import 'paint_ops.dart' show BrushDynamics;
import 'selection.dart';

/// Splits [src] into tone (blurred colours) and texture (fine detail).
///
/// The texture is opaque and is put over the tone in Linear Light, clipped to
/// it: tone + 2 × texture − 1. The tone is nudged by one level where the
/// halved difference would be rounded, so the two layers give back [src]
/// exactly.
(img.Image tone, img.Image texture) separateFrequencies(
  img.Image src,
  double radius,
) {
  final w = src.width, h = src.height;
  final original = src.getBytes(order: img.ChannelOrder.rgba);
  final tone = applyFilter(
    src,
    FilterSettings(kind: FilterKind.blur, radius: radius),
  ).getBytes(order: img.ChannelOrder.rgba);
  final texture = Uint8List(w * h * 4);
  for (var o = 0; o < texture.length; o += 4) {
    for (var k = 0; k < 3; k++) {
      final want = original[o + k];
      var low = tone[o + k];
      if ((want - low).isEven) {
        low += low < 255 ? 1 : -1;
        tone[o + k] = low;
      }
      texture[o + k] = (want - low + 255) ~/ 2;
    }
    // the outline of the layer stays sharp
    tone[o + 3] = original[o + 3];
    texture[o + 3] = 255;
  }
  img.Image wrap(Uint8List bytes) => img.Image.fromBytes(
    width: w,
    height: h,
    bytes: bytes.buffer,
    bytesOffset: bytes.offsetInBytes,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
  return (wrap(tone), wrap(texture));
}

Future<(img.Image, img.Image)> separateFrequenciesInBackground(
  img.Image src,
  double radius,
) => Isolate.run(() => separateFrequencies(src, radius));

/// Clone stamp: paints pixels of [source] over [target] along [points].
/// A painted pixel comes from `position - delta`. The stroke covers evenly:
/// going over a place twice in one stroke does not add up.
///
/// [source] must not be [target] itself, or the stroke would copy what it has
/// just painted.
void cloneStroke(
  img.Image target,
  img.Image source,
  List<Offset> points, {
  required Offset delta,
  required double radius,
  required double hardness,
  required double opacity,
  List<double>? pressures,
  List<double>? widths,
  BrushDynamics dynamics = const BrushDynamics(),
  SelectionMask? mask,
}) {
  if (points.isEmpty || radius <= 0 || opacity <= 0) return;
  final w = target.width, h = target.height;
  final reach = radius * (widths?.fold<double>(1, math.max) ?? 1) + 1;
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
  final x1 = math.min(w - 1, (right + reach).ceil());
  final y1 = math.min(h - 1, (bottom + reach).ceil());
  if (x1 < x0 || y1 < y0) return;
  final cw = x1 - x0 + 1, ch = y1 - y0 + 1;
  final cover = Float32List(cw * ch);

  void dab(Offset centre, double r, double strength) {
    final hard = r * hardness.clamp(0.0, 0.98);
    final ax = math.max(x0, (centre.dx - r).floor());
    final bx = math.min(x1, (centre.dx + r).ceil());
    final ay = math.max(y0, (centre.dy - r).floor());
    final by = math.min(y1, (centre.dy + r).ceil());
    for (var y = ay; y <= by; y++) {
      final dy = y + 0.5 - centre.dy;
      for (var x = ax; x <= bx; x++) {
        final dx = x + 0.5 - centre.dx;
        final d = math.sqrt(dx * dx + dy * dy);
        if (d >= r) continue;
        var f = d <= hard ? 1.0 : 1 - (d - hard) / (r - hard);
        f = f * f * (3 - 2 * f) * strength;
        final i = (y - y0) * cw + x - x0;
        if (f > cover[i]) cover[i] = f;
      }
    }
  }

  double at(List<double>? values, int i) =>
      values != null && i < values.length ? values[i] : 1;
  void dabAt(Offset p, double pressure, double width) => dab(
    p,
    math.max(0.5, radius * dynamics.sizeAt(pressure) * width),
    dynamics.opacityAt(pressure),
  );

  for (var i = 0; i < points.length; i++) {
    final pr = at(pressures, i), wd = at(widths, i);
    dabAt(points[i], pr, wd);
    if (i + 1 == points.length) break;
    final next = points[i + 1];
    final pr2 = at(pressures, i + 1), wd2 = at(widths, i + 1);
    final steps = ((next - points[i]).distance / math.max(1, radius * 0.2))
        .ceil();
    for (var s = 1; s < steps; s++) {
      final t = s / steps;
      dabAt(
        Offset.lerp(points[i], next, t)!,
        pr + (pr2 - pr) * t,
        wd + (wd2 - wd) * t,
      );
    }
  }

  // Whole pixels: resampling would soften the copied texture.
  final ox = delta.dx.round(), oy = delta.dy.round();
  final from = source.getBytes(order: img.ChannelOrder.rgba);
  final to = target.getBytes(order: img.ChannelOrder.rgba);
  for (var y = y0; y <= y1; y++) {
    final sy = y - oy;
    if (sy < 0 || sy >= source.height) continue;
    for (var x = x0; x <= x1; x++) {
      final sx = x - ox;
      if (sx < 0 || sx >= source.width) continue;
      var k = cover[(y - y0) * cw + x - x0] * opacity;
      if (k <= 0) continue;
      if (mask != null) k *= mask.alphaAt(x, y) / 255;
      final s = (sy * source.width + sx) * 4, t = (y * w + x) * 4;
      k *= from[s + 3] / 255;
      if (k <= 0) continue;
      final keep = to[t + 3] / 255 * (1 - k);
      final alpha = k + keep;
      for (var c = 0; c < 3; c++) {
        to[t + c] = ((from[s + c] * k + to[t + c] * keep) / alpha).round();
      }
      to[t + 3] = (alpha * 255).round();
    }
  }
}
