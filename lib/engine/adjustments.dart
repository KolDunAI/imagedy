import 'dart:math' as math;
import 'dart:ui' show Offset;

import 'package:image/image.dart' as img;

import 'blend.dart';
import 'color_grade.dart';
import 'selection.dart';

/// A tone curve: control points in the unit square (x = input, y = output),
/// joined by a smooth line that never leaves the range between two
/// neighbouring points.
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

  /// The curve as a function of the input, both 0..1. The editor draws it
  /// and [buildLut] applies it, so the line shown is the correction made.
  ///
  /// Monotone cubic interpolation (Fritsch–Butland slopes, as in PCHIP): a
  /// plain cubic spline would swing past the points and invert tones.
  double Function(double x) evaluator() {
    final pts = List<Offset>.of(points)..sort((a, b) => a.dx.compareTo(b.dx));
    if (pts.isEmpty || pts.first.dx > 0) pts.insert(0, const Offset(0, 0));
    if (pts.last.dx < 1) pts.add(const Offset(1, 1));
    // two points at one input: the later one wins
    for (var i = pts.length - 2; i >= 0; i--) {
      if (pts[i + 1].dx - pts[i].dx < 1e-6) pts.removeAt(i);
    }
    final n = pts.length;
    if (n == 1) return (_) => pts.first.dy.clamp(0.0, 1.0);
    final h = [for (var i = 0; i + 1 < n; i++) pts[i + 1].dx - pts[i].dx];
    final d = [
      for (var i = 0; i + 1 < n; i++) (pts[i + 1].dy - pts[i].dy) / h[i],
    ];
    final m = List<double>.filled(n, d.first);
    if (n > 2) {
      for (var i = 1; i + 1 < n; i++) {
        final w1 = 2 * h[i] + h[i - 1], w2 = h[i] + 2 * h[i - 1];
        m[i] = d[i - 1] * d[i] <= 0
            ? 0
            : (w1 + w2) / (w1 / d[i - 1] + w2 / d[i]);
      }
      m[0] = _endSlope(h[0], h[1], d[0], d[1]);
      m[n - 1] = _endSlope(h[n - 2], h[n - 3], d[n - 2], d[n - 3]);
    }
    return (x) {
      if (x <= pts.first.dx) return pts.first.dy.clamp(0.0, 1.0);
      if (x >= pts.last.dx) return pts.last.dy.clamp(0.0, 1.0);
      var s = 0;
      while (x > pts[s + 1].dx) {
        s++;
      }
      final t = (x - pts[s].dx) / h[s];
      final t2 = t * t, t3 = t2 * t;
      final y =
          (2 * t3 - 3 * t2 + 1) * pts[s].dy +
          (t3 - 2 * t2 + t) * h[s] * m[s] +
          (3 * t2 - 2 * t3) * pts[s + 1].dy +
          (t3 - t2) * h[s] * m[s + 1];
      return y.clamp(0.0, 1.0);
    };
  }

  /// Slope at an end from its two nearest segments, without overshoot.
  static double _endSlope(double h0, double h1, double d0, double d1) {
    final m = ((2 * h0 + h1) * d0 - h0 * d1) / (h0 + h1);
    if (m * d0 <= 0) return 0;
    if (d0 * d1 <= 0 && m.abs() > 3 * d0.abs()) return 3 * d0;
    return m;
  }

  List<int> buildLut() {
    final y = evaluator();
    return [for (var i = 0; i < 256; i++) (y(i / 255) * 255).round()];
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

  Rgba apply(Rgba c) => compile()(c);

  /// [apply] for many pixels: what they have in common is worked out once.
  Rgba Function(Rgba) compile() {
    final e = math.pow(2.0, exposure).toDouble();
    final a = hue * math.pi / 180;
    final cosA = math.cos(a), sinA = math.sin(a);
    return (c) => _apply(c, e, cosA, sinA);
  }

  Rgba _apply(Rgba c, double e, double cosA, double sinA) {
    var r = c.r / 255.0, g = c.g / 255.0, b = c.b / 255.0;
    // White balance gains.
    r *= 1 + 0.28 * temperature;
    b *= 1 - 0.28 * temperature;
    g *= 1 - 0.18 * tint;
    r *= 1 - 0.08 * tint;
    b *= 1 - 0.08 * tint;
    // Exposure.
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
      var l = 0.299 * r + 0.587 * g + 0.114 * b;
      l = l < 0
          ? 0
          : l > 1
          ? 1
          : l;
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
    return (r: unitToByte(r), g: unitToByte(g), b: unitToByte(b), a: c.a);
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
    if (!tone.isIdentity) tone.compile(),
    if (!colors.isIdentity) colors.compile(),
    if (!grading.isIdentity) grading.compile(),
  ];

  /// All corrections of one colour (channels 0..255 in, 0xRRGGBB out).
  /// Valid until a setting changes.
  int Function(int r, int g, int b) buildMap() {
    final steps = buildColorSteps();
    final lut = buildChannelLut();
    return (r, g, b) {
      var c = (r: r, g: g, b: b, a: 255);
      for (final step in steps) {
        c = step(c);
      }
      return lut == null
          ? c.r << 16 | c.g << 8 | c.b
          : lut[c.r] << 16 | lut[c.g] << 8 | lut[c.b];
    };
  }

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
