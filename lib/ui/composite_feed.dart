import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ChangeNotifier, debugPrint;
import 'package:flutter/scheduler.dart' show SchedulerBinding;

import '../engine/compositor.dart';
import '../engine/parallel.dart';
import '../engine/preview.dart';
import '../model/document.dart';
import 'adjustment_gpu.dart';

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

  /// The graphics card made ready for one adjustment layer, and for which
  /// content of the document ([_gpuFor]).
  AdjustmentGpu? _gpu;
  (PhotoDocument, String, int)? _gpuFor;

  /// Content of the shown picture: when only values of the open layer have
  /// changed since, it may stay until the next one is ready.
  (PhotoDocument, int)? _shown;

  /// An exact picture is being made in the background.
  bool _exact = false;

  /// Starts a new picture when [image] is out of date and none is being
  /// made. Call it on every change, before [image] is read: it may already be
  /// the new one. Otherwise listeners hear when it is ready.
  ///
  /// While [adjusting], an adjustment layer, is open, its changes are drawn
  /// by the graphics card at once, and the exact picture follows from the
  /// other processor cores. [content] must grow with every other change.
  void sync(
    PhotoDocument doc,
    int revision, {
    bool live = false,
    int content = 0,
    String? adjusting,
    Future<T?> Function()? overlay,
  }) {
    final key = (doc, content);
    final ahead = overlay == null && adjusting != null;
    _ready(ahead ? (doc, adjusting, content) : null);
    if (_busy || (_revision == revision && (live || !_reduced))) return;
    if (_gpu != null && _revision != revision) {
      final now = _drawNow(_gpu!, doc);
      if (now != null) {
        _revision = revision;
        _reduced = true; // the exact one is still to come
        _put(now, null, key);
        return;
      }
      _busy = true;
      _draw(_gpu!, doc, revision, key);
      return;
    }
    if (ahead && !live && _shown == key) {
      if (!_exact) _finish(doc, revision, key);
      return;
    }
    _busy = true;
    _make(doc, revision, live, key, overlay);
  }

  /// Gets the graphics card ready for [key], or lets it go.
  Future<void> _ready((PhotoDocument, String, int)? key) async {
    if (key == _gpuFor) return;
    _gpuFor = key;
    _gpu?.dispose();
    _gpu = null;
    if (key == null) return;
    AdjustmentGpu? gpu;
    try {
      gpu = await AdjustmentGpu.prepare(key.$1, key.$2);
    } catch (e) {
      debugPrint('Adjustment on the graphics card is off: $e');
    }
    if (_disposed || _gpuFor != key) {
      gpu?.dispose();
    } else {
      _gpu = gpu;
    }
  }

  ui.Image? _drawNow(AdjustmentGpu gpu, PhotoDocument doc) {
    try {
      return gpu.renderNow(doc);
    } catch (e) {
      debugPrint('Adjustment on the graphics card failed: $e');
      return null;
    }
  }

  Future<void> _draw(
    AdjustmentGpu gpu,
    PhotoDocument doc,
    int revision,
    (PhotoDocument, int) key,
  ) async {
    _revision = revision;
    _reduced = true; // the exact one is still to come
    ui.Image? next;
    try {
      next = await gpu.render(doc);
    } catch (e) {
      debugPrint('Adjustment on the graphics card failed: $e');
    }
    _busy = false;
    if (next == null) {
      if (identical(gpu, _gpu)) {
        _gpu = null;
        gpu.dispose();
      }
      _revision = -1; // composite it instead
      if (!_disposed) notifyListeners();
      return;
    }
    _show(next, null, key);
  }

  Future<void> _finish(
    PhotoDocument doc,
    int revision,
    (PhotoDocument, int) key,
  ) async {
    _exact = true;
    ui.Image? next;
    try {
      final w = doc.width, h = doc.height;
      next = await uploadRgba(await compositeParallel(doc.layers, w, h), w, h);
    } catch (e) {
      debugPrint('Compositing in the background failed: $e');
      _shown = null; // do it here instead
    } finally {
      _exact = false;
      // dropped when something newer is on the screen or on its way
      if (next != null && !_busy && _shown == key && _revision <= revision) {
        _revision = revision;
        _reduced = false;
        _show(next, null, key);
      } else {
        next?.dispose();
        if (!_disposed) notifyListeners();
      }
    }
  }

  Future<void> _make(
    PhotoDocument doc,
    int revision,
    bool live,
    (PhotoDocument, int) key,
    Future<T?> Function()? overlay,
  ) async {
    _revision = revision;
    final step = live ? math.sqrt(_fullMs / _liveMs).ceil().clamp(1, 4) : 1;
    _reduced = step > 1;
    ui.Image? next;
    T? nextOverlay;
    try {
      final over = overlay?.call();
      final clock = Stopwatch()..start();
      final flat = _preview.render(doc, step);
      _fullMs = clock.elapsedMicroseconds / 1000 * step * step;
      if (!live) _preview.clear();
      // Raw RGBA upload instead of a PNG round-trip
      next = await uploadRgba(rgbaBytes(flat), flat.width, flat.height);
      nextOverlay = await over;
    } finally {
      _busy = false;
      if (next != null) {
        _show(next, nextOverlay, key);
      } else if (!_disposed) {
        notifyListeners();
      }
    }
  }

  void _show(ui.Image next, T? overlay, (PhotoDocument, int) key) {
    if (_disposed) {
      next.dispose();
      return;
    }
    _put(next, overlay, key);
    notifyListeners();
  }

  void _put(ui.Image next, T? overlay, (PhotoDocument, int) key) {
    final old = _image;
    _image = next;
    _overlay = overlay;
    _shown = key;
    // the canvas still holds the old one until it is rebuilt
    if (old != null) {
      SchedulerBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _image?.dispose();
    _gpu?.dispose();
    _gpu = null;
    super.dispose();
  }
}
