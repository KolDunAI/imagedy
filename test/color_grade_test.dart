import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:multiedy/engine/adjustments.dart';
import 'package:multiedy/engine/blend.dart';
import 'package:multiedy/engine/color_grade.dart';

Rgba _px(int r, int g, int b) => (r: r, g: g, b: b, a: 255);
int _grey(ToneAdjustment t, int v) => t.apply(_px(v, v, v)).g;

Rgba _run(AdjustmentSettings s, Rgba c) =>
    s.buildColorSteps().fold(c, (v, step) => step(v));

void main() {
  test('highlights and shadows each move their own end', () {
    final shadows = ToneAdjustment()..shadows = 1;
    expect(_grey(shadows, 60), greaterThan(90));
    expect((_grey(shadows, 220) - 220).abs(), lessThan(4));
    final highlights = ToneAdjustment()..highlights = -1;
    expect(_grey(highlights, 190), lessThan(155));
    expect((_grey(highlights, 40) - 40).abs(), lessThan(4));
    for (final t in [shadows, highlights]) {
      expect(_grey(t, 0), 0);
      expect(_grey(t, 255), 255);
    }
  });

  test('a little of shadows is a little change, also in bright colours', () {
    for (final c in [_px(238, 190, 55), _px(214, 198, 84), _px(60, 90, 250)]) {
      final plain = ToneAdjustment()..exposure = 0.4;
      final a = plain.apply(c);
      final b = (plain.clone()..shadows = 0.02).apply(c);
      for (final d in [a.r - b.r, a.g - b.g, a.b - b.b]) {
        expect(d.abs(), lessThan(4), reason: '$c: $a, $b');
      }
    }
  });

  test('no setting turns the order of greys around', () {
    for (final a in [-1.0, 0.0, 1.0]) {
      for (final b in [-1.0, 0.0, 1.0]) {
        for (final m in [-1.0, 0.0, 1.0]) {
          final tone = ToneAdjustment()
            ..shadows = a
            ..highlights = b;
          final grading = ColorGrading();
          grading[ToneRange.shadows].brightness = a;
          grading[ToneRange.midtones].brightness = m;
          grading[ToneRange.highlights].brightness = b;
          final grade = grading.compile();
          var t0 = -1, g0 = -1;
          for (var v = 0; v < 256; v++) {
            final t1 = _grey(tone, v), g1 = grade(_px(v, v, v)).g;
            expect(t1, greaterThanOrEqualTo(t0), reason: 'tone $a $b at $v');
            expect(g1, greaterThanOrEqualTo(g0), reason: '$a $m $b at $v');
            t0 = t1;
            g0 = g1;
          }
        }
      }
    }
  });

  test('a tint stays in its tonal range', () {
    final s = AdjustmentSettings();
    s.grading[ToneRange.shadows]
      ..hue = 240
      ..saturation = 1;
    final dark = _run(s, _px(50, 50, 50));
    expect(dark.b - dark.r, greaterThan(40));
    expect(_run(s, _px(200, 200, 200)), _px(200, 200, 200));
    expect(_run(s, _px(0, 0, 0)), _px(0, 0, 0));
  });

  test('a colour band changes only its colour', () {
    final s = AdjustmentSettings();
    s.colors[ColorBand.blue].saturation = 0;
    final blue = _run(s, _px(60, 90, 200));
    expect(blue.b - blue.r, lessThan(40));
    for (final c in [_px(200, 60, 50), _px(70, 180, 70), _px(128, 128, 128)]) {
      expect(_run(s, c), c);
    }
    final hue = AdjustmentSettings()..colors[ColorBand.red].hue = 120;
    final green = _run(hue, _px(220, 30, 30));
    expect(green.g, greaterThan(200));
    expect(green.r, lessThan(50));
  });

  test('a group of similar colours changes together', () {
    final s = AdjustmentSettings()..colors[ColorBand.blue].saturation = 0;
    // from azure to deep blue, pale to dark
    for (final c in [
      _px(40, 90, 200),
      _px(30, 30, 160),
      _px(120, 150, 230),
      _px(20, 30, 90),
    ]) {
      expect(ColorMixer.bandOf(c), ColorBand.blue);
      final o = _run(s, c);
      expect(o.b - o.r, lessThan(12), reason: '$c');
    }
    expect(ColorMixer.bandOf(_px(210, 40, 30)), ColorBand.red);
    expect(ColorMixer.bandOf(_px(200, 30, 50)), ColorBand.red);
    expect(ColorMixer.bandOf(_px(90, 92, 94)), isNull);
  });

  test('brightness and contrast of one colour', () {
    final s = AdjustmentSettings()..colors[ColorBand.red].contrast = 1;
    final light = _px(230, 130, 130), dark = _px(120, 30, 30);
    expect(_run(s, light).r, greaterThan(light.r));
    expect(_run(s, dark).r, lessThan(dark.r));
    final b = AdjustmentSettings()..colors[ColorBand.red].brightness = -0.5;
    expect(_run(b, light).r, lessThan(190));
  });

  test('neighbouring hues do not jump', () {
    final mixer = ColorMixer();
    mixer[ColorBand.orange].saturation = 0;
    mixer[ColorBand.blue].brightness = 1;
    mixer[ColorBand.magenta].contrast = 1;
    final f = mixer.compile();
    Rgba? last;
    for (var h = 0.0; h <= 360; h += 0.5) {
      final (r, g, b) = hueToRgb(h);
      int q(double v) => (40 + v * 160).round();
      final c = f(_px(q(r), q(g), q(b)));
      if (last != null) {
        final jump = [
          (c.r - last.r).abs(),
          (c.g - last.g).abs(),
          (c.b - last.b).abs(),
        ].reduce(math.max);
        expect(jump, lessThan(12), reason: 'at $h');
      }
      last = c;
    }
  });

  test('neutral values of the single colours keep the pixel', () {
    // one band is changed, so the others really go through the conversion
    final mixer = ColorMixer()..[ColorBand.red].hue = 1e-9;
    final f = mixer.compile();
    for (var i = 0; i < 4096; i++) {
      final c = _px((i * 37) % 256, (i * 91) % 256, (i * 173) % 256);
      final o = f(c);
      expect((o.r - c.r).abs() + (o.g - c.g).abs() + (o.b - c.b).abs(), 0);
    }
  });

  test('copies are independent', () {
    final a = AdjustmentSettings()..tone.shadows = 0.5;
    a.colors[ColorBand.red].hue = 10;
    a.grading[ToneRange.midtones].brightness = 0.2;
    final b = a.clone();
    a.colors[ColorBand.red].hue = 20;
    a.grading[ToneRange.midtones].brightness = 0;
    expect(b.tone.shadows, 0.5);
    expect(b.colors[ColorBand.red].hue, 10);
    expect(b.grading[ToneRange.midtones].brightness, 0.2);
    expect(b.isIdentity, isFalse);
  });
}
