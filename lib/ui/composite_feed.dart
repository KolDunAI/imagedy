import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter/scheduler.dart' show SchedulerBinding;

import '../engine/compositor.dart';
import '../engine/preview.dart';
import '../model/document.dart';

/// The flattened picture shown on the canvas.
///
/// One picture is made at a time and every finished one is shown, then the
/// next is started if the document has changed meanwhile. So during a drag
/// the canvas follows as fast as it can instead of waiting for a pause.
/// While a value is dragged ([sync] with `live`) a big document is drawn
/// smaller, to keep up with the finger; the full picture follows at the end.
class CompositeFeed<T extends Object> extends ChangeNotifier {
  final _preview = PreviewCompositor();

  ui.Image? get image => _image;
  ui.Image? _image;

  /// What is drawn over [image] because the document lacked it when the
  /// picture was made (a layer being transformed); changes with [image].
  T? get overlay => _overlay;
  T? _overlay;

  int _revision = -1;
  bool _reduced = false;
  bool _busy = false;
  bool _disposed = false;

  /// Measured time of a full-size picture, in milliseconds.
  double _fullMs = 0;

  /// A live picture should not take much longer than this.
  static const _liveMs = 40;

  /// Starts a new picture when [image] is out of date and none is being
  /// made. Call it on every change; listeners hear when one is ready.
  void sync(
    PhotoDocument doc,
    int revision, {
    bool live = false,
    Future<T?> Function()? overlay,
  }) {
    if (_busy || (_revision == revision && (live || !_reduced))) return;
    _busy = true;
    _make(doc, revision, live, overlay);
  }

  Future<void> _make(
    PhotoDocument doc,
    int revision,
    bool live,
    Future<T?> Function()? overlay,
  ) async {
    _revision = revision;
    final step = live ? math.sqrt(_fullMs / _liveMs).ceil().clamp(1, 4) : 1;
    _reduced = step > 1;
    try {
      final over = overlay?.call();
      final clock = Stopwatch()..start();
      final flat = _preview.render(doc, step);
      _fullMs = clock.elapsedMicroseconds / 1000 * step * step;
      if (!live) _preview.clear();
      // Raw RGBA upload instead of a PNG round-trip
      final buffer = await ui.ImmutableBuffer.fromUint8List(rgbaBytes(flat));
      final descriptor = ui.ImageDescriptor.raw(
        buffer,
        width: flat.width,
        height: flat.height,
        pixelFormat: ui.PixelFormat.rgba8888,
      );
      final codec = await descriptor.instantiateCodec();
      final frame = await codec.getNextFrame();
      final nextOverlay = await over;
      codec.dispose();
      descriptor.dispose();
      buffer.dispose();
      if (_disposed) {
        frame.image.dispose();
        return;
      }
      final old = _image;
      _image = frame.image;
      _overlay = nextOverlay;
      // the canvas still holds the old one until it is rebuilt
      if (old != null) {
        SchedulerBinding.instance.addPostFrameCallback((_) => old.dispose());
      }
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _image?.dispose();
    super.dispose();
  }
}
