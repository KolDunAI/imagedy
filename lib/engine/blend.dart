import 'dart:math' as math;

/// RGBA colour with 8-bit channels, as a record `(r, g, b, a)`.
typedef Rgba = ({int r, int g, int b, int a});

Rgba rgba(int r, int g, int b, [int a = 255]) => (
  r: r.clamp(0, 255),
  g: g.clamp(0, 255),
  b: b.clamp(0, 255),
  a: a.clamp(0, 255),
);

Rgba rgbaFromArgb(int argb) => (
  r: (argb >> 16) & 0xFF,
  g: (argb >> 8) & 0xFF,
  b: argb & 0xFF,
  a: (argb >> 24) & 0xFF,
);

int argbFromRgba(Rgba c) =>
    ((c.a & 0xFF) << 24) |
    ((c.r & 0xFF) << 16) |
    ((c.g & 0xFF) << 8) |
    (c.b & 0xFF);

/// Layer blend modes (Photoshop-style). Formulas follow the W3C
/// "Compositing and Blending" specification, applied in gamma (sRGB) space
/// like desktop editors do.
enum BlendMode {
  normal,
  multiply,
  screen,
  overlay,
  softLight,
  hardLight,
  darken,
  lighten,
  colorDodge,
  colorBurn,
  linearDodge,
  linearBurn,
  vividLight,
  linearLight,
  pinLight,
  hardMix,
  difference,
  exclusion,
  hue,
  saturation,
  color,
  luminosity;

  String get label => switch (this) {
    BlendMode.normal => 'Normal',
    BlendMode.multiply => 'Multiply',
    BlendMode.screen => 'Screen',
    BlendMode.overlay => 'Overlay',
    BlendMode.softLight => 'Soft Light',
    BlendMode.hardLight => 'Hard Light',
    BlendMode.darken => 'Darken',
    BlendMode.lighten => 'Lighten',
    BlendMode.colorDodge => 'Color Dodge',
    BlendMode.colorBurn => 'Color Burn',
    BlendMode.linearDodge => 'Linear Dodge',
    BlendMode.linearBurn => 'Linear Burn',
    BlendMode.vividLight => 'Vivid Light',
    BlendMode.linearLight => 'Linear Light',
    BlendMode.pinLight => 'Pin Light',
    BlendMode.hardMix => 'Hard Mix',
    BlendMode.difference => 'Difference',
    BlendMode.exclusion => 'Exclusion',
    BlendMode.hue => 'Hue',
    BlendMode.saturation => 'Saturation',
    BlendMode.color => 'Color',
    BlendMode.luminosity => 'Luminosity',
  };
}

double _lum(double r, double g, double b) => 0.3 * r + 0.59 * g + 0.11 * b;

double _sat(double r, double g, double b) {
  final mx = math.max(r, math.max(g, b));
  final mn = math.min(r, math.min(g, b));
  return mx - mn;
}

double _clip010(double v) => v < 0 ? 0 : (v > 1 ? 1 : v);

(double, double, double) _setLum(double r, double g, double b, double l) {
  final d = l - _lum(r, g, b);
  r += d;
  g += d;
  b += d;
  final mn = math.min(r, math.min(g, b));
  final mx = math.max(r, math.max(g, b));
  if (mn < 0) {
    final f = l / (l - mn);
    r = l + (r - l) * f;
    g = l + (g - l) * f;
    b = l + (b - l) * f;
  }
  if (mx > 1) {
    final f = (1 - l) / (mx - l);
    r = l + (r - l) * f;
    g = l + (g - l) * f;
    b = l + (b - l) * f;
  }
  return (r, g, b);
}

(double, double, double) _setSat(double r, double g, double b, double s) {
  final mx = math.max(r, math.max(g, b));
  final mn = math.min(r, math.min(g, b));
  final d = mx - mn;
  if (d <= 1e-9) return (0, 0, 0);
  // Remap min/mid/max to 0 / s / scaled so that max-min == s.
  double map(double v) {
    if (v == mx) return s;
    if (v == mn) return 0;
    return (v - mn) * s / d;
  }

  return (map(r), map(g), map(b));
}

double _softD(double c) =>
    c <= 0.25 ? ((16 * c - 12) * c + 4) * c : math.sqrt(c);

/// Blended colour B(cb, cs) for one channel (non-separable modes handled
/// by the caller on whole colours).
double _blendChannel(BlendMode mode, double cb, double cs) {
  switch (mode) {
    case BlendMode.normal:
      return cs;
    case BlendMode.multiply:
      return cb * cs;
    case BlendMode.screen:
      return 1 - (1 - cb) * (1 - cs);
    case BlendMode.overlay:
      return cb <= 0.5 ? 2 * cb * cs : 1 - 2 * (1 - cb) * (1 - cs);
    case BlendMode.softLight:
      if (cs <= 0.5) return cb - (1 - 2 * cs) * cb * (1 - cb);
      return cb + (2 * cs - 1) * (_softD(cb) - cb);
    case BlendMode.hardLight:
      return cs <= 0.5 ? 2 * cb * cs : 1 - 2 * (1 - cb) * (1 - cs);
    case BlendMode.darken:
      return math.min(cb, cs);
    case BlendMode.lighten:
      return math.max(cb, cs);
    case BlendMode.colorDodge:
      if (cs >= 1) return 1;
      return _clip010(cb / (1 - cs));
    case BlendMode.colorBurn:
      if (cs <= 0) return 0;
      return _clip010(1 - math.min(1, (1 - cb) / cs));
    case BlendMode.linearDodge:
      return _clip010(cb + cs);
    case BlendMode.linearBurn:
      return _clip010(cb + cs - 1);
    case BlendMode.vividLight:
      return cs <= 0.5
          ? _blendChannel(BlendMode.colorBurn, cb, 2 * cs)
          : _blendChannel(BlendMode.colorDodge, cb, 2 * (cs - 0.5));
    case BlendMode.linearLight:
      return cs <= 0.5
          ? _clip010(cb + 2 * cs - 1)
          : _clip010(cb + 2 * (cs - 0.5));
    case BlendMode.pinLight:
      return cs <= 0.5 ? math.min(cb, 2 * cs) : math.max(cb, 2 * (cs - 0.5));
    case BlendMode.hardMix:
      final v = cs <= 0.5
          ? _blendChannel(BlendMode.colorBurn, cb, 2 * cs)
          : _blendChannel(BlendMode.colorDodge, cb, 2 * (cs - 0.5));
      return v < 0.5 ? 0 : 1;
    case BlendMode.difference:
      return (cb - cs).abs();
    case BlendMode.exclusion:
      return 0.5 - 2 * (cb - 0.5) * (cs - 0.5);
    case BlendMode.hue:
    case BlendMode.saturation:
    case BlendMode.color:
    case BlendMode.luminosity:
      return cs; // handled as whole colour by caller
  }
}

(double, double, double) _blendNonSeparable(
  BlendMode mode,
  (double, double, double) cb,
  (double, double, double) cs,
) {
  switch (mode) {
    case BlendMode.hue:
      final s = _setSat(cs.$1, cs.$2, cs.$3, _sat(cb.$1, cb.$2, cb.$3));
      return _setLum(s.$1, s.$2, s.$3, _lum(cb.$1, cb.$2, cb.$3));
    case BlendMode.saturation:
      final s = _setSat(cb.$1, cb.$2, cb.$3, _sat(cs.$1, cs.$2, cs.$3));
      return _setLum(s.$1, s.$2, s.$3, _lum(cb.$1, cb.$2, cb.$3));
    case BlendMode.color:
      return _setLum(cs.$1, cs.$2, cs.$3, _lum(cb.$1, cb.$2, cb.$3));
    default: // luminosity
      return _setLum(cb.$1, cb.$2, cb.$3, _lum(cs.$1, cs.$2, cs.$3));
  }
}

bool _isNonSeparable(BlendMode m) =>
    m == BlendMode.hue ||
    m == BlendMode.saturation ||
    m == BlendMode.color ||
    m == BlendMode.luminosity;

/// Composite [top] over [bottom] with [mode] and extra [opacity] (0..1),
/// using the W3C source-over-with-blending equation:
///
///   αo = αs + αb − αs·αb
///   Co = αs(1−αb)Cs + αsαb·B(Cb,Cs) + (1−αs)αb·Cb
Rgba compositePixel(Rgba bottom, Rgba top, BlendMode mode, double opacity) {
  if (opacity <= 0 || top.a == 0) return bottom;
  final ab = bottom.a / 255.0;
  final as_ = (top.a / 255.0) * opacity.clamp(0.0, 1.0);
  if (as_ <= 0) return bottom;

  final cb = (bottom.r / 255.0, bottom.g / 255.0, bottom.b / 255.0);
  final cs = (top.r / 255.0, top.g / 255.0, top.b / 255.0);

  (double, double, double) blended;
  if (_isNonSeparable(mode)) {
    blended = _blendNonSeparable(mode, cb, cs);
  } else {
    blended = (
      _blendChannel(mode, cb.$1, cs.$1),
      _blendChannel(mode, cb.$2, cs.$2),
      _blendChannel(mode, cb.$3, cs.$3),
    );
  }

  final ao = as_ + ab - as_ * ab;
  if (ao <= 1e-9) return rgba(0, 0, 0, 0);
  double chan(double cB, double cS, double b) {
    final co = as_ * (1 - ab) * cS + as_ * ab * b + (1 - as_) * ab * cB;
    return _clip010(co / ao) * 255;
  }

  return rgba(
    chan(cb.$1, cs.$1, blended.$1).round(),
    chan(cb.$2, cs.$2, blended.$2).round(),
    chan(cb.$3, cs.$3, blended.$3).round(),
    (ao * 255).round(),
  );
}

/// Source-over ("Normal") shortcut with an extra opacity multiplier.
Rgba sourceOver(Rgba bottom, Rgba top, [double opacity = 1]) =>
    compositePixel(bottom, top, BlendMode.normal, opacity);
