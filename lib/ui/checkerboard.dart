import 'dart:typed_data';
import 'dart:ui' as ui;

final Map<(ui.Color, ui.Color, double), ui.ImageShader> _shaders = {};

/// Fills [rect] with the transparency checkerboard in ONE draw call. A
/// rectangle per cell is thousands of calls for a full-size document, and the
/// graphics card repeats all of them on every frame, under an opaque picture
/// too.
void paintCheckerboard(
  ui.Canvas canvas,
  ui.Rect rect, {
  required double cell,
  required ui.Color light,
  required ui.Color dark,
}) {
  final shader = _shaders[(light, dark, cell)] ??= _makeShader(
    light,
    dark,
    cell,
  );
  canvas.save();
  canvas.translate(rect.left, rect.top);
  canvas.drawRect(ui.Offset.zero & rect.size, ui.Paint()..shader = shader);
  canvas.restore();
}

/// A 2×2 picture, one pixel per cell, repeated.
ui.ImageShader _makeShader(ui.Color light, ui.Color dark, double cell) {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder)
    ..drawRect(const ui.Rect.fromLTWH(0, 0, 2, 2), ui.Paint()..color = light)
    ..drawRect(const ui.Rect.fromLTWH(1, 0, 1, 1), ui.Paint()..color = dark)
    ..drawRect(const ui.Rect.fromLTWH(0, 1, 1, 1), ui.Paint()..color = dark);
  final picture = recorder.endRecording();
  final tile = picture.toImageSync(2, 2);
  picture.dispose();
  return ui.ImageShader(
    tile,
    ui.TileMode.repeated,
    ui.TileMode.repeated,
    Float64List.fromList([
      ...[cell, 0, 0, 0],
      ...[0, cell, 0, 0],
      ...[0, 0, 1, 0],
      ...[0, 0, 0, 1],
    ]),
    filterQuality: ui.FilterQuality.none,
  );
}
