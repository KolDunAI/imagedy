import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'blend.dart';
import 'filters.dart';
import 'selection.dart';
import 'matte.dart';
import 'paint_ops.dart' show pixelAt, setPx;

/// What goes behind a cut-out subject.
enum BackgroundKind { transparent, color, picture, blurredPhoto }

class BackgroundSettings {
  const BackgroundSettings({
    this.kind = BackgroundKind.color,
    this.argb = 0xFFFFFFFF,
    this.blur = 0,
    this.cleanEdges = true,
    this.match = 0,
  });

  final BackgroundKind kind;
  final int argb;

  /// Blur radius of the background, in document pixels.
  final double blur;

  /// Take the light of the old background out of hair and soft edges.
  final bool cleanEdges;

  /// 0..1: how far light and warmth of the subject follow the new background.
  final double match;

  BackgroundSettings copyWith({
    BackgroundKind? kind,
    int? argb,
    double? blur,
    bool? cleanEdges,
    double? match,
  }) => BackgroundSettings(
    kind: kind ?? this.kind,
    argb: argb ?? this.argb,
    blur: blur ?? this.blur,
    cleanEdges: cleanEdges ?? this.cleanEdges,
    match: match ?? this.match,
  );
}

/// Layers of a replaced background. [subject] keeps the transparency of the
/// source: the cut-out itself stays in the mask.
typedef BackgroundParts = ({
  img.Image subject,
  img.Image? background,
  double temperature,
  double exposure,
});

/// Puts a new background behind the part of [src] that [alpha] shows.
/// [picture] is used by [BackgroundKind.picture] and covers the whole canvas.
BackgroundParts replaceBackground(
  img.Image src,
  Uint8List alpha,
  BackgroundSettings s, {
  img.Image? picture,
}) {
  final w = src.width, h = src.height;
  final needsBehind = s.cleanEdges || s.kind == BackgroundKind.blurredPhoto;
  final behind = needsBehind ? ColorBleed(src, alpha, subject: false) : null;
  final subject = s.cleanEdges
      ? _cleanEdges(src, alpha, ColorBleed(src, alpha, subject: true), behind!)
      : img.Image.from(src);
  img.Image? background;
  switch (s.kind) {
    case BackgroundKind.transparent:
      break;
    case BackgroundKind.color:
      final c = rgbaFromArgb(s.argb);
      background = img.Image(width: w, height: h, numChannels: 4);
      img.fill(background, color: img.ColorRgba8(c.r, c.g, c.b, 255));
    case BackgroundKind.picture:
      if (picture == null) throw ArgumentError('No picture given');
      background = coverCanvas(picture, w, h);
    case BackgroundKind.blurredPhoto:
      // The subject is filled with its surroundings first, or its colours
      // would glow around it.
      background = _withoutSubject(src, alpha, behind!);
  }
  if (background != null && s.blur > 0 && s.kind != BackgroundKind.color) {
    background = applyFilter(
      background,
      FilterSettings(kind: FilterKind.blur, radius: s.blur),
    );
  }
  var temperature = 0.0, exposure = 0.0;
  if (background != null &&
      s.match > 0 &&
      s.kind != BackgroundKind.blurredPhoto) {
    (temperature, exposure) = _matchLight(subject, alpha, background, s.match);
  }
  return (
    subject: subject,
    background: background,
    temperature: temperature,
    exposure: exposure,
  );
}

Future<BackgroundParts> replaceBackgroundInBackground(
  img.Image src,
  Uint8List alpha,
  BackgroundSettings s, {
  img.Image? picture,
}) => Isolate.run(() => replaceBackground(src, alpha, s, picture: picture));

/// [picture] scaled to fill [w]×[h], what sticks out is cut off evenly.
img.Image coverCanvas(img.Image picture, int w, int h) {
  final scale = math.max(w / picture.width, h / picture.height);
  final sw = math.max(w, (picture.width * scale).round());
  final sh = math.max(h, (picture.height * scale).round());
  final scaled = sw == picture.width && sh == picture.height
      ? picture
      : img.copyResize(
          picture,
          width: sw,
          height: sh,
          interpolation: scale < 1
              ? img.Interpolation.average
              : img.Interpolation.linear,
        );
  final cut = img.copyCrop(
    scaled,
    x: (sw - w) ~/ 2,
    y: (sh - h) ~/ 2,
    width: w,
    height: h,
  );
  return cut.numChannels == 4 && cut.format == img.Format.uint8
      ? cut
      : cut.convert(format: img.Format.uint8, numChannels: 4, alpha: 255);
}

/// Soft edge pixels are a mix of subject and old background; keep the
/// subject's share only. Fully hidden pixels stay, so painting them back on
/// the mask shows the original photo.
img.Image _cleanEdges(
  img.Image src,
  Uint8List alpha,
  ColorBleed subject,
  ColorBleed behind,
) {
  final out = img.Image.from(src);
  if (subject.empty) return out;
  final w = src.width, h = src.height;
  final f = Float64List(3), b = Float64List(3);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final a8 = alpha[y * w + x];
      if (a8 == 0 || a8 == 255) continue;
      final a = a8 / 255;
      final c = pixelAt(src, x, y);
      subject.sample(x, y, f);
      if (behind.empty) {
        b.setAll(0, f);
      } else {
        behind.sample(x, y, b);
      }
      // The more transparent, the less can be told from the pixel itself.
      final trust = a * a;
      int mix(int v, int k) {
        final own = ((v - (1 - a) * b[k]) / a).clamp(0.0, 255.0);
        return (f[k] + (own - f[k]) * trust).round().clamp(0, 255);
      }

      setPx(out, x, y, (
        r: mix(c.r, 0),
        g: mix(c.g, 1),
        b: mix(c.b, 2),
        a: c.a,
      ));
    }
  }
  return out;
}

img.Image _withoutSubject(img.Image src, Uint8List alpha, ColorBleed behind) {
  final w = src.width, h = src.height;
  final out = img.Image(width: w, height: h, numChannels: 4);
  final near = spreadAlpha(alpha, w, h, 2, grow: true);
  final b = Float64List(3);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final c = pixelAt(src, x, y);
      if (behind.empty || (near[y * w + x] == 0 && c.a == 255)) {
        setPx(out, x, y, (r: c.r, g: c.g, b: c.b, a: 255));
        continue;
      }
      behind.sample(x, y, b);
      setPx(out, x, y, (
        r: b[0].round().clamp(0, 255),
        g: b[1].round().clamp(0, 255),
        b: b[2].round().clamp(0, 255),
        a: 255,
      ));
    }
  }
  return out;
}

/// Temperature and exposure for the tone adjustment of the subject. Only a
/// part of the difference is taken over: a red shirt is not red light.
(double, double) _matchLight(
  img.Image subject,
  Uint8List alpha,
  img.Image background,
  double strength,
) {
  final s = Float64List(3), b = Float64List(3);
  var sw = 0.0, bw = 0.0;
  final w = subject.width, h = subject.height;
  final step = math.max(1, math.max(w, h) ~/ 400);
  for (var y = 0; y < h; y += step) {
    for (var x = 0; x < w; x += step) {
      final c = pixelAt(subject, x, y);
      final a = alpha[y * w + x] * c.a / 65025;
      s[0] += c.r * a;
      s[1] += c.g * a;
      s[2] += c.b * a;
      sw += a;
      final d = pixelAt(background, x, y);
      final v = d.a / 255;
      b[0] += d.r * v;
      b[1] += d.g * v;
      b[2] += d.b * v;
      bw += v;
    }
  }
  if (sw < 1 || bw < 1) return (0, 0);
  double level(Float64List c, double n) =>
      (0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2]) / n + 8;
  double warmth(Float64List c, double n) => (c[0] / n + 8) / (c[2] / n + 8);
  final k = 0.4 * strength.clamp(0.0, 1.0);
  final ratio = math.pow(warmth(b, bw) / warmth(s, sw), k).toDouble();
  final exposure = k * math.log(level(b, bw) / level(s, sw)) / math.ln2;
  return (
    ((ratio - 1) / (ratio + 1) / 0.28).clamp(-0.6, 0.6),
    exposure.clamp(-0.7, 0.7),
  );
}

/// [picture] scaled to cover the bounds of [area] and cut to its shape, on a
/// transparent canvas of the size of the selection.
img.Image pictureInSelection(img.Image picture, SelectionMask area) {
  final w = area.width, h = area.height;
  final out = img.Image(width: w, height: h, numChannels: 4);
  final b = area.bounds;
  if (b == null) return out;
  final x0 = b.left.floor(), y0 = b.top.floor();
  final bw = b.right.ceil() - x0, bh = b.bottom.ceil() - y0;
  final cover = coverCanvas(picture, bw, bh);
  for (var y = 0; y < bh; y++) {
    for (var x = 0; x < bw; x++) {
      final a = area.alphaAt(x0 + x, y0 + y);
      if (a == 0) continue;
      final p = cover.getPixel(x, y);
      out.setPixelRgba(x0 + x, y0 + y, p.r, p.g, p.b, p.a * a / 255);
    }
  }
  return out;
}
