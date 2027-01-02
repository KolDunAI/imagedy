import 'dart:math' as math;
import 'dart:ui' show Offset;

import 'package:image/image.dart' as img;

import 'blend.dart';
import 'color_grade.dart';
import 'selection.dart';

/// A tone curve: control points in the unit square (x = input, y = output).
/// Evaluated as a 256-entry LUT with piecewise-linear interpolation;
/// missing endpoints are pinned to (0,0) and (1,1).
class CurvesAdjustment {
  // Всегда изменяемая копия: редактор кривых мутирует список при драге,
  // const-списки пресетов/дефолта иначе бросают UnsupportedError.
  CurvesAdjustment([List<Offset>? points])
    : points = List.of(points ?? const [Offset(0, 0), Offset(1, 1)]);

  List<Offset> points;

  CurvesAdjustment clone() => CurvesAdjustment(List.of(points));

  static CurvesAdjustment preset(String name) => switch (name) {
    'S-Curve' => CurvesAdjustment(const [
      Offset(0, 0),
      Offset(0.25, 0.18),
      Offset(0.5, 0.5),
      Offset(0.75, 0.82),
      Offset(1, 1),
    ]),
    'Fade' => CurvesAdjustment(const [
      Offset(0, 0.12),
      Offset(0.5, 0.52),
      Offset(1, 0.88),
    ]),
    'Contrast' => CurvesAdjustment(const [
      Offset(0, 0),
      Offset(0.3, 0.18),
      Offset(0.7, 0.82),
      Offset(1, 1),
    ]),
    'Lift shadows' => CurvesAdjustment(const [
      Offset(0, 0.18),
      Offset(0.4, 0.45),
      Offset(1, 1),
    ]),
    _ => CurvesAdjustment(),
  };

  List<int> buildLut() {
    final pts = List<Offset>.of(points)..sort((a, b) => a.dx.compareTo(b.dx));
    if (pts.isEmpty || pts.first.dx > 0) pts.insert(0, const Offset(0, 0));
    if (pts.last.dx < 1) pts.add(const Offset(1, 1));
    final lut = List<int>.filled(256, 0);
    for (var i = 0; i < 256; i++) {
      final x = i / 255;
      double y;
      if (x <= pts.first.dx) {
        y = pts.first.dy;
      } else if (x >= pts.last.dx) {
        y = pts.last.dy;
      } else {
        y = 1;
        for (var s = 0; s + 1 < pts.length; s++) {
          final a = pts[s], b = pts[s + 1];
          if (x >= a.dx && x <= b.dx) {
            final t = b.dx == a.dx ? 0.0 : (x - a.dx) / (b.dx - a.dx);
            y = a.dy + (b.dy - a.dy) * t;
            break;
          }
        }
      }
      lut[i] = (y.clamp(0.0, 1.0) * 255).round();
    }
    return lut;
  }
}

/// Levels: input black/white points remap the range, gamma shapes midtones.
class LevelsAdjustment {
  int inBlack = 0; // 0..250
  int inWhite = 255; // 5..255
  double gamma = 1.0; // 0.1..3

  LevelsAdjustment clone() => LevelsAdjustment()
    ..inBlack = inBlack
    ..inWhite = inWhite
    ..gamma = gamma;

  int map(int v) {
    if (inWhite <= inBlack) return v;
    var t = (v - inBlack) / (inWhite - inBlack);
    t = t.clamp(0.0, 1.0);
    t = math.pow(t, 1.0 / gamma).toDouble();
    return (t * 255).round();
  }

  List<int> buildLut() => List.generate(256, map);
}

/// Tone / white-balance block ("tone balance"): temperature & tint gains,
/// exposure, brightness, contrast, highlights, shadows and saturation.
class ToneAdjustment {
  double temperature = 0; // -1 (cool) .. 1 (warm)
  double tint = 0; // -1 (magenta) .. 1 (green)
  double exposure = 0; // stops, -2..2
  double brightness = 0; // -1..1
  double contrast = 0; // -1..1
  double highlights = 0; // -1 (recover) .. 1 (brighter)
  double shadows = 0; // -1 (deeper) .. 1 (open up)
  double saturation = 1; // 0..2
  double hue = 0; // degrees, -180..180

  ToneAdjustment clone() => ToneAdjustment()
    ..hue = hue
    ..temperature = temperature
    ..tint = tint
    ..exposure = exposure
    ..brightness = brightness
    ..contrast = contrast
    ..highlights = highlights
    ..shadows = shadows
    ..saturation = saturation;

  bool get isIdentity =>
      temperature == 0 &&
      tint == 0 &&
      exposure == 0 &&
      brightness == 0 &&
      contrast == 0 &&
      highlights == 0 &&
      shadows == 0 &&
      saturation == 1 &&
      hue == 0;

  Rgba apply(Rgba c) {
    var r = c.r / 255.0, g = c.g / 255.0, b = c.b / 255.0;
    // White balance gains.
    r *= 1 + 0.28 * temperature;
    b *= 1 - 0.28 * temperature;
    g *= 1 - 0.18 * tint;
    r *= 1 - 0.08 * tint;
    b *= 1 - 0.08 * tint;
    // Exposure.
    final e = math.pow(2.0, exposure).toDouble();
    r *= e;
    g *= e;
    b *= e;
    // Brightness / contrast.
    final br = brightness * 0.5;
    final cf = 1 + contrast; // contrast -1..1 -> factor 0..2 (around 0.5)
    r = ((r + br - 0.5) * cf) + 0.5;
    g = ((g + br - 0.5) * cf) + 0.5;
    b = ((b + br - 0.5) * cf) + 0.5;
    // Highlights / shadows: bend one end of the luma scale; black, white
    // and the other end stay.
    if (highlights != 0 || shadows != 0) {
      final l = (0.299 * r + 0.587 * g + 0.114 * b).clamp(0.0, 1.0);
      final u = 1 - l;
      (r, g, b) = relight(
        r,
        g,
        b,
        l,
        l +
            shadows * (shadows > 0 ? 1.6 : 1) * l * u * u * u +
            highlights * (highlights < 0 ? 1.6 : 1) * u * l * l * l,
      );
    }
    // Saturation via luma lerp.
    if (saturation != 1) {
      final l = 0.299 * r + 0.587 * g + 0.114 * b;
      r = l + (r - l) * saturation;
      g = l + (g - l) * saturation;
      b = l + (b - l) * saturation;
    }
    // Hue rotation around the grey axis (luma-preserving matrix).
    if (hue != 0) {
      final a = hue * math.pi / 180;
      final cosA = math.cos(a), sinA = math.sin(a);
      final nr =
          r * (0.299 + 0.701 * cosA + 0.168 * sinA) +
          g * (0.587 - 0.587 * cosA + 0.330 * sinA) +
          b * (0.114 - 0.114 * cosA - 0.497 * sinA);
      final ng =
          r * (0.299 - 0.299 * cosA - 0.328 * sinA) +
          g * (0.587 + 0.413 * cosA + 0.035 * sinA) +
          b * (0.114 - 0.114 * cosA + 0.292 * sinA);
      final nb =
          r * (0.299 - 0.300 * cosA + 1.250 * sinA) +
          g * (0.587 - 0.588 * cosA - 1.050 * sinA) +
          b * (0.114 + 0.886 * cosA - 0.203 * sinA);
      r = nr;
      g = ng;
      b = nb;
    }
    int q(double v) => (v.clamp(0.0, 1.0) * 255).round();
    return (r: q(r), g: q(g), b: q(b), a: c.a);
  }
}

/// All colour corrections of one adjustment layer, applied in order
/// tone → single colours → colour grading → levels → curves. A fresh instance is the identity.
class AdjustmentSettings {
  AdjustmentSettings({
    ToneAdjustment? tone,
    LevelsAdjustment? levels,
    CurvesAdjustment? curves,
    ColorMixer? colors,
    ColorGrading? grading,
  }) : tone = tone ?? ToneAdjustment(),
       levels = levels ?? LevelsAdjustment(),
       curves = curves ?? CurvesAdjustment(),
       colors = colors ?? ColorMixer(),
       grading = grading ?? ColorGrading();

  ToneAdjustment tone;
  LevelsAdjustment levels;
  CurvesAdjustment curves;
  ColorMixer colors;
  ColorGrading grading;

  AdjustmentSettings clone() => AdjustmentSettings(
    tone: tone.clone(),
    levels: levels.clone(),
    curves: curves.clone(),
    colors: colors.clone(),
    grading: grading.clone(),
  );

  bool get levelsIdentity =>
      levels.inBlack == 0 && levels.inWhite == 255 && levels.gamma == 1;

  bool get curvesIdentity {
    final lut = curves.buildLut();
    for (var i = 0; i < 256; i++) {
      if (lut[i] != i) return false;
    }
    return true;
  }

  bool get isIdentity =>
      tone.isIdentity &&
      colors.isIdentity &&
      grading.isIdentity &&
      levelsIdentity &&
      curvesIdentity;

  /// The steps before the channel curves, in order; those that change
  /// nothing are left out. Valid until a setting changes.
  List<Rgba Function(Rgba)> buildColorSteps() => [
    if (!tone.isIdentity) tone.apply,
    if (!colors.isIdentity) colors.compile(),
    if (!grading.isIdentity) grading.compile(),
  ];

  /// Levels followed by curves as one per-channel LUT; null = identity.
  List<int>? buildChannelLut() {
    final l = levelsIdentity ? null : levels.buildLut();
    final c = curvesIdentity ? null : curves.buildLut();
    if (l == null && c == null) return null;
    return List<int>.generate(256, (i) {
      var v = l == null ? i : l[i];
      if (c != null) v = c[v];
      return v;
    });
  }
}

/// Apply tone -> levels -> curves to [image] in place. When [mask] is
/// given, only masked pixels change (softly, by mask alpha); [opacity]
/// scales the whole adjustment. Transparent pixels keep their RGB but
/// adjustments are still applied where alpha > 0 (Photoshop-like).
void applyAdjustments(
  img.Image image, {
  CurvesAdjustment? curves,
  LevelsAdjustment? levels,
  ToneAdjustment? tone,
  SelectionMask? mask,
  double opacity = 1,
}) {
  final curveLut = curves?.buildLut();
  final levelLut = levels?.buildLut();
  final hasTone = tone != null && !tone.isIdentity;
  if (curveLut == null && levelLut == null && !hasTone) return;

  for (var y = 0; y < image.height; y++) {
    for (var x = 0; x < image.width; x++) {
      final p = image.getPixel(x, y);
      var c = (
        r: p.r.toInt().clamp(0, 255),
        g: p.g.toInt().clamp(0, 255),
        b: p.b.toInt().clamp(0, 255),
        a: p.a.toInt().clamp(0, 255),
      );
      if (c.a == 0) continue;
      var out = c;
      if (hasTone) out = tone.apply(out);
      if (levelLut != null) {
        out = (
          r: levelLut[out.r],
          g: levelLut[out.g],
          b: levelLut[out.b],
          a: out.a,
        );
      }
      if (curveLut != null) {
        out = (
          r: curveLut[out.r],
          g: curveLut[out.g],
          b: curveLut[out.b],
          a: out.a,
        );
      }
      final m = (mask?.alphaAt(x, y) ?? 255) / 255.0 * opacity;
      if (m <= 0) continue;
      if (m >= 1) {
        image.setPixelRgba(x, y, out.r, out.g, out.b, out.a);
      } else {
        int mix(int o, int orig) => (orig + (o - orig) * m).round();
        image.setPixelRgba(
          x,
          y,
          mix(out.r, c.r),
          mix(out.g, c.g),
          mix(out.b, c.b),
          c.a,
        );
      }
    }
  }
}

/// 256-bin luminance histogram of [image] (only pixels with alpha > 0).
List<int> luminanceHistogram(img.Image image) {
  final hist = List<int>.filled(256, 0);
  for (var y = 0; y < image.height; y++) {
    for (var x = 0; x < image.width; x++) {
      final p = image.getPixel(x, y);
      if (p.a == 0) continue;
      final l = (0.299 * p.r + 0.587 * p.g + 0.114 * p.b).round().clamp(0, 255);
      hist[l]++;
    }
  }
  return hist;
}
