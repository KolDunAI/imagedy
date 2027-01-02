import 'dart:typed_data';
import 'dart:ui' as ui;

import '../engine/adjust_plan.dart';
import '../engine/blend.dart';
import '../model/document.dart';

/// RGBA bytes as an image for the canvas.
Future<ui.Image> uploadRgba(Uint8List bytes, int width, int height) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  final descriptor = ui.ImageDescriptor.raw(
    buffer,
    width: width,
    height: height,
    pixelFormat: ui.PixelFormat.rgba8888,
  );
  final codec = await descriptor.instantiateCodec();
  final frame = await codec.getNextFrame();
  codec.dispose();
  descriptor.dispose();
  buffer.dispose();
  return frame.image;
}

/// Draws the picture with new values of one adjustment layer on the graphics
/// card: the layers below and above it are uploaded once, each new value is
/// only a small colour table. The colours are interpolated in the table, so
/// they may be off by a few levels; the compositor gives the exact ones.
class AdjustmentGpu {
  AdjustmentGpu._(this._program, this._plan);

  static Future<ui.FragmentProgram?>? _loading;

  static Future<ui.FragmentProgram?> _load() async {
    try {
      return await ui.FragmentProgram.fromAsset('shaders/adjust.frag');
    } catch (_) {
      return null; // no shaders here: the processor does it all
    }
  }

  final ui.FragmentProgram _program;
  final AdjustPlan _plan;
  final _images = <Object, ui.Image>{};

  /// Null when this document or device cannot be drawn this way.
  static Future<AdjustmentGpu?> prepare(
    PhotoDocument doc,
    String layerId,
  ) async {
    // reads the document at once
    final plan = AdjustPlan.of(doc, layerId);
    if (plan == null) return null;
    final program = await (_loading ??= _load());
    if (program == null) return null;
    final gpu = AdjustmentGpu._(program, plan);
    Future<void> up(Object key, Uint8List bytes) async =>
        gpu._images[key] = await uploadRgba(bytes, plan.width, plan.height);
    await up(plan, await plan.base);
    for (final s in plan.steps) {
      switch (s) {
        case RecolorStep(:final mask?):
          await up(s, mask);
        case RecolorStep():
          break;
        case CoverStep(:final pixels):
          await up(s, await pixels);
        case LandStep(:final below):
          await up(s, await below);
      }
    }
    return gpu;
  }

  static const _tableWidth = kTableCells * kTableCells;

  /// Whether a small image can be uploaded at once: with Impeller only.
  static bool instant = true;

  /// The picture with the settings that the layers of [doc] have now, or
  /// null when it has to be composited.
  Future<ui.Image?> render(PhotoDocument doc) async {
    final wanted = _tables(doc);
    if (wanted == null) return null;
    final tables = <AdjustStep, (ui.Image, double)>{};
    for (final (s, bytes, opacity) in wanted) {
      tables[s] = (await uploadRgba(bytes, _tableWidth, kTableCells), opacity);
    }
    return _paint(tables);
  }

  /// Like [render], ready in the same frame; null also when this is not
  /// possible here ([instant] is false then).
  ui.Image? renderNow(PhotoDocument doc) {
    if (!instant) return null;
    final wanted = _tables(doc);
    if (wanted == null) return null;
    final tables = <AdjustStep, (ui.Image, double)>{};
    try {
      for (final (s, bytes, opacity) in wanted) {
        final image = ui.decodeImageFromPixelsSync(
          bytes,
          _tableWidth,
          kTableCells,
          ui.PixelFormat.rgba8888,
        );
        tables[s] = (image, opacity);
      }
    } catch (_) {
      instant = false;
      for (final t in tables.values) {
        t.$1.dispose();
      }
      return null;
    }
    return _paint(tables);
  }

  /// Colour tables of the steps that change something, with the strength.
  List<(RecolorStep, Uint8List, double)>? _tables(PhotoDocument doc) {
    final out = <(RecolorStep, Uint8List, double)>[];
    for (final s in _plan.steps) {
      if (s is! RecolorStep) continue;
      final l = doc.layerById(s.layer.id);
      final a = l?.adjustment;
      if (l == null || a == null || l.blend != BlendMode.normal) return null;
      if (a.isIdentity || l.opacity <= 0) continue;
      out.add((s, buildColorTable(a), l.opacity.clamp(0.0, 1.0)));
    }
    return out;
  }

  ui.Image _paint(Map<AdjustStep, (ui.Image, double)> tables) {
    final passes = <ui.Image>[];
    try {
      var picture = _images[_plan]!;
      ui.Image draw(
        ui.Image base, {
        (ui.Image, double)? table,
        ui.Image? mask,
        ui.Image? top,
        double opacity = 1,
        bool atop = false,
      }) {
        final out = _pass(base, table, mask, top, opacity, atop);
        passes.add(out);
        return out;
      }

      for (final s in _plan.steps) {
        switch (s) {
          case RecolorStep():
            final table = tables[s];
            if (table == null) continue;
            picture = draw(picture, table: table, mask: _images[s]);
          case CoverStep():
            picture = draw(
              picture,
              top: _images[s]!,
              opacity: s.opacity,
              atop: s.atop,
            );
          case LandStep():
            picture = draw(_images[s]!, top: picture, opacity: s.opacity);
        }
      }
      if (passes.isEmpty) return picture.clone();
      return passes.removeLast();
    } finally {
      for (final t in tables.values) {
        t.$1.dispose();
      }
      for (final p in passes) {
        p.dispose();
      }
    }
  }

  ui.Image _pass(
    ui.Image base,
    (ui.Image, double)? table,
    ui.Image? mask,
    ui.Image? top,
    double opacity,
    bool atop,
  ) {
    final w = _plan.width, h = _plan.height;
    final shader = _program.fragmentShader();
    final numbers = [
      w.toDouble(),
      h.toDouble(),
      kTableCells.toDouble(),
      table?.$2 ?? 0.0,
      mask == null ? 0.0 : 1.0,
      top == null ? 0.0 : (atop ? 2.0 : 1.0),
      opacity,
    ];
    for (var i = 0; i < numbers.length; i++) {
      shader.setFloat(i, numbers[i]);
    }
    shader
      ..setImageSampler(0, base)
      ..setImageSampler(1, table?.$1 ?? base)
      ..setImageSampler(2, mask ?? base)
      ..setImageSampler(3, top ?? base);
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawRect(
      ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      ui.Paint()
        ..shader = shader
        ..blendMode = ui.BlendMode.src,
    );
    final picture = recorder.endRecording();
    final image = picture.toImageSync(w, h);
    picture.dispose();
    shader.dispose();
    return image;
  }

  void dispose() {
    for (final i in _images.values) {
      i.dispose();
    }
    _images.clear();
  }
}
