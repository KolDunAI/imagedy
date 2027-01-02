import 'dart:math' as math;
import 'dart:typed_data';

import 'blend.dart' show Rgba;

double _luma(double r, double g, double b) => 0.299 * r + 0.587 * g + 0.114 * b;

/// 0..1 as a byte; what is outside is cut off. Done for every colour of a
/// picture, where `clamp` and `round` take most of the time.
@pragma('vm:prefer-inline')
int unitToByte(double v) => v <= 0
    ? 0
    : v >= 1
    ? 255
    : (v * 255 + 0.5).toInt();

@pragma('vm:prefer-inline')
double _unit(double v) => v < 0
    ? 0
    : v > 1
    ? 1
    : v;

@pragma('vm:prefer-inline')
double _max(double a, double b) => a > b ? a : b;

@pragma('vm:prefer-inline')
int _maxInt(int a, int b) => a > b ? a : b;

@pragma('vm:prefer-inline')
int _minInt(int a, int b) => a < b ? a : b;

double _smooth(double from, double to, double x) {
  final t = _unit((x - from) / (to - from));
  return t * t * (3 - 2 * t);
}

/// Hue (degrees) as a fully saturated colour, channels 0..1.
(double, double, double) hueToRgb(double hue) {
  final h = hue >= 0 && hue < 360 ? hue / 60 : hue % 360 / 60;
  double f(double n) {
    var k = n + h;
    if (k >= 6) k -= 6;
    return 1 - _unit(k < 4 - k ? k : 4 - k);
  }

  return (f(5), f(3), f(1));
}

/// The pixel with its luma moved from [from] to [to], hue and colourfulness
/// kept. What this pushes out of 0..1 fades towards grey, not to another hue;
/// what was outside before stays as far outside.
(double, double, double) relight(
  double r,
  double g,
  double b,
  double from,
  double to,
) {
  if (from <= 0) return (r, g, b);
  final room = _max(1.0, _max(r, _max(g, b)));
  final k = to / from;
  r *= k;
  g *= k;
  b *= k;
  final top = _max(r, _max(g, b));
  if (top > room && to < room) {
    final t = (room - to) / (top - to);
    r = to + (r - to) * t;
    g = to + (g - to) * t;
    b = to + (b - to) * t;
  }
  return (r, g, b);
}

/// Colour and light of one tonal range.
class RangeGrade {
  double hue = 0; // degrees of the tint, 0..360
  double saturation = 0; // strength of the tint, 0..1
  double brightness = 0; // -1..1

  bool get isIdentity => saturation == 0 && brightness == 0;

  RangeGrade clone() => RangeGrade()
    ..hue = hue
    ..saturation = saturation
    ..brightness = brightness;
}

enum ToneRange {
  shadows('Shadows'),
  midtones('Midtones'),
  highlights('Highlights');

  const ToneRange(this.label);
  final String label;
}

/// Colour grading: a tint and a brightness for shadows, midtones and
/// highlights. The ranges overlap softly and add up to 1 everywhere; pure
/// black and pure white stay.
class ColorGrading {
  final List<RangeGrade> ranges = [
    for (final _ in ToneRange.values) RangeGrade(),
  ];

  RangeGrade operator [](ToneRange r) => ranges[r.index];

  bool get isIdentity => ranges.every((r) => r.isIdentity);

  ColorGrading clone() {
    final out = ColorGrading();
    for (var i = 0; i < ranges.length; i++) {
      out.ranges[i] = ranges[i].clone();
    }
    return out;
  }

  static const _tint = 0.35; // of a pure hue, at saturation 1
  static const _light = 0.18; // luma step at brightness ±1

  /// Share of each range at luma [l], in the order of [ToneRange].
  static (double, double, double) weights(double l) {
    final dark = 1 - _smooth(0, 0.5, l);
    final light = _smooth(0.5, 1, l);
    return (dark, 1 - dark - light, light);
  }

  /// Everything that depends on the luma alone is prepared once.
  Rgba Function(Rgba) compile() {
    const steps = 1024;
    final shift = Float64List((steps + 1) * 4); // dr, dg, db, new luma
    final tints = [
      for (final r in ranges)
        () {
          final (tr, tg, tb) = hueToRgb(r.hue);
          final l = _luma(tr, tg, tb);
          final k = r.saturation * _tint;
          return ((tr - l) * k, (tg - l) * k, (tb - l) * k);
        }(),
    ];
    for (var i = 0; i <= steps; i++) {
      final l = i / steps;
      final (dark, mid, light) = weights(l);
      final w = [dark, mid, light];
      final edge = math.pow(2 * l - 1, 4).toDouble();
      var to = l;
      for (var k = 0; k < 3; k++) {
        final tint = w[k] * (1 - edge);
        shift[i * 4] += tints[k].$1 * tint;
        shift[i * 4 + 1] += tints[k].$2 * tint;
        shift[i * 4 + 2] += tints[k].$3 * tint;
        to += ranges[k].brightness * w[k] * _light * 4 * l * (1 - l);
      }
      shift[i * 4 + 3] = to;
    }
    return (c) {
      final r0 = c.r / 255, g0 = c.g / 255, b0 = c.b / 255;
      final l = _unit(_luma(r0, g0, b0));
      final i = (l * steps + 0.5).toInt() * 4;
      final (r, g, b) = relight(
        r0,
        g0,
        b0,
        l,
        l + shift[i + 3] - i / 4 / steps,
      );
      return (
        r: unitToByte(r + shift[i]),
        g: unitToByte(g + shift[i + 1]),
        b: unitToByte(b + shift[i + 2]),
        a: c.a,
      );
    };
  }
}

/// Correction of one colour of the picture.
class ColorShift {
  double hue = 0; // degrees, -180..180
  double saturation = 1; // 0..2
  double brightness = 0; // -1..1
  double contrast = 0; // -1..1

  bool get isIdentity =>
      hue == 0 && saturation == 1 && brightness == 0 && contrast == 0;

  ColorShift clone() => ColorShift()
    ..hue = hue
    ..saturation = saturation
    ..brightness = brightness
    ..contrast = contrast;
}

enum ColorBand {
  red('Reds', 0),
  orange('Oranges', 30),
  yellow('Yellows', 60),
  green('Greens', 120),
  aqua('Aquas', 180),
  blue('Blues', 230),
  purple('Purples', 270),
  magenta('Magentas', 315);

  const ColorBand(this.label, this.hue);
  final String label;

  /// Hue where the band acts at full strength, in degrees.
  final double hue;
}

/// Hue, saturation, brightness and contrast for each colour on its own.
/// A band is a whole group of similar colours that changes together, with a
/// soft passage to the next group; greys belong to no colour and do not
/// change.
class ColorMixer {
  final List<ColorShift> bands = [
    for (final _ in ColorBand.values) ColorShift(),
  ];

  ColorShift operator [](ColorBand b) => bands[b.index];

  bool get isIdentity => bands.every((b) => b.isIdentity);

  ColorMixer clone() {
    final out = ColorMixer();
    for (var i = 0; i < bands.length; i++) {
      out.bands[i] = bands[i].clone();
    }
    return out;
  }

  /// The two bands around [hue] (0..360) and the share of the second one.
  static (ColorBand, ColorBand, double) bandsAt(double hue) {
    const all = ColorBand.values;
    for (var i = all.length - 1; i >= 0; i--) {
      if (hue < all[i].hue) continue;
      final next = all[(i + 1) % all.length];
      final end = next.hue <= all[i].hue ? next.hue + 360 : next.hue;
      // the group is equally strong around its middle, only the passage
      // between two groups is a mixture
      final gap = end - all[i].hue;
      return (
        all[i],
        next,
        _smooth(all[i].hue + gap * 0.2, end - gap * 0.2, hue),
      );
    }
    return (all.first, all.first, 0);
  }

  /// The group [c] belongs to, null for a grey.
  static ColorBand? bandOf(Rgba c) {
    final hue = _hueOf(c);
    if (hue == null) return null;
    final max = _maxInt(c.r, _maxInt(c.g, c.b));
    final min = _minInt(c.r, _minInt(c.g, c.b));
    if (max - min < 12) return null;
    final (a, b, t) = bandsAt(hue * 60);
    return t < 0.5 ? a : b;
  }

  /// Hue in sixths of the circle (0..6), null when all channels are equal.
  static double? _hueOf(Rgba c) {
    final max = _maxInt(c.r, _maxInt(c.g, c.b));
    final d = max - _minInt(c.r, _minInt(c.g, c.b));
    if (d == 0) return null;
    if (max == c.r) {
      final h = (c.g - c.b) / d;
      return h < 0 ? h + 6 : h;
    }
    return max == c.g ? (c.b - c.r) / d + 2 : (c.r - c.g) / d + 4;
  }

  static const _light = 0.7; // part of the way to white / black at ±1

  Rgba Function(Rgba) compile() {
    // per half degree of hue: hue, saturation, brightness, contrast
    const steps = 720;
    final table = Float64List((steps + 1) * 4);
    for (var i = 0; i <= steps; i++) {
      final (a, b, t) = bandsAt(i % steps / 2);
      final x = this[a], y = this[b];
      double mix(double p, double q) => p + (q - p) * t;
      table[i * 4] = mix(x.hue, y.hue);
      table[i * 4 + 1] = mix(x.saturation, y.saturation) - 1;
      table[i * 4 + 2] = mix(x.brightness, y.brightness) * _light;
      table[i * 4 + 3] = mix(x.contrast, y.contrast);
    }
    return (c) {
      final max = _maxInt(c.r, _maxInt(c.g, c.b));
      final min = _minInt(c.r, _minInt(c.g, c.b));
      final d = max - min;
      var h = _hueOf(c);
      if (h == null) return c;
      final i = (h * 120 + 0.5).toInt() * 4;
      final dh = table[i],
          ds = table[i + 1],
          dl = table[i + 2],
          dc = table[i + 3];
      if (dh == 0 && ds == 0 && dl == 0 && dc == 0) return c;
      // almost grey pixels have a random hue: fade in with colourfulness
      final k = _smooth(0, 0.16, d / 255);
      var l = (max + min) / 510;
      var s = d / 255 / (1 - (2 * l - 1).abs());
      h += dh * k / 60;
      s = _unit(s * (1 + ds * k));
      final ct = dc * k;
      if (ct < 0) {
        l = 0.5 + (l - 0.5) * (1 + ct);
      } else if (ct > 0) {
        // steeper in the middle, never past black or white
        l = l < 0.5
            ? l / (ct * (1 - 2 * l) + 1)
            : 1 - (1 - l) / (ct * (2 * l - 1) + 1);
      }
      final br = dl * k;
      final (r, g, b) = hueToRgb(h * 60);
      final chroma = s * (1 - (2 * l - 1).abs());
      int q(double v) {
        v = l + (v - 0.5) * chroma;
        v = br > 0 ? v + (1 - v) * br : v * (1 + br);
        return unitToByte(v);
      }

      return (r: q(r), g: q(g), b: q(b), a: c.a);
    };
  }
}
