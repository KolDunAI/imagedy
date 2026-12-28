import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset;

import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as img;
import 'package:onnxruntime_v2/onnxruntime_v2.dart';

import '../engine/selection.dart';
import 'model_store.dart';

/// Local AI selection backed by SAM 2 Hiera Base+ (Segment Anything Model 2),
/// exported to ONNX. Significantly more accurate than MobileSAM for object
/// selection, especially on complex boundaries.
///
/// Model files from https://huggingface.co/vietanhdev/segment-anything-2-onnx-models:
///   - sam2_hiera_base_plus.encoder.onnx  (~70 MB)
///   - sam2_hiera_base_plus.decoder.onnx  (~60 MB)
///
/// Protocol (adapted from MobileSAM, SAM 2 uses similar interface):
///   1. Resize the image so its longest side is 1024.
///   2. Encoder input `input_image`: raw RGB float32 HWC, values 0..255
///      (normalisation + padding to 1024x1024 happen inside the graph).
///      Output `image_embeddings`: [1, 256, 64, 64].
///   3. Decoder inputs: embeddings, point_coords scaled by the same
///      resize factor (two copies of the tap point, labels both 1),
///      point_labels, zero mask_input with has_mask_input = 0, and
///      orig_im_size [h, w] of the *original* image.
///      Output `masks`: logits at original size — threshold at 0.
///
/// The encoder result is cached per image content hash, so repeated taps
/// on the same layer only re-run the (cheap) decoder.
class Sam2Segmenter {
  OrtSession? _encoder;
  OrtSession? _decoder;
  bool _initializing = false;

  /// Sessions dropped by [dispose] while a selection was using them: released
  /// when it ends (releasing a running session crashes the app).
  final List<OrtSession> _retired = [];
  int _running = 0;
  String? initError;
  bool get ready => _encoder != null && _decoder != null;

  static const _encoderUrl =
      'https://huggingface.co/vietanhdev/segment-anything-2-onnx-models/'
      'resolve/main/sam2_hiera_base_plus.encoder.onnx';
  static const _decoderUrl =
      'https://huggingface.co/vietanhdev/segment-anything-2-onnx-models/'
      'resolve/main/sam2_hiera_base_plus.decoder.onnx';
  static const _encoderFileName = 'sam2_hiera_base_plus_encoder.onnx';
  static const _decoderFileName = 'sam2_hiera_base_plus_decoder.onnx';
  static const _target = 1024;

  static final _encoderStore = ModelStore(
    url: _encoderUrl,
    fileName: _encoderFileName,
    minBytes: 10 * 1024 * 1024,
    approxMb: 70,
  );
  static final _decoderStore = ModelStore(
    url: _decoderUrl,
    fileName: _decoderFileName,
    minBytes: 10 * 1024 * 1024,
    approxMb: 60,
  );

  static Future<bool> allDownloaded() async {
    return (await _encoderStore.downloaded()) &&
        (await _decoderStore.downloaded());
  }

  /// Download both components (shown to the user once, then works offline).
  static Future<bool> download({void Function(double)? onProgress}) async {
    final stores = [_encoderStore, _decoderStore];
    var done = 0;
    for (final store in stores) {
      if (await store.downloaded()) {
        done++;
        onProgress?.call(done / stores.length);
        continue;
      }
      final ok = await store.download(
        onProgress: (v) {
          onProgress?.call((done + v) / stores.length);
        },
      );
      if (!ok) return false;
      done++;
      onProgress?.call(done / stores.length);
    }
    return true;
  }

  /// Last encoder embedding, keyed by a cheap content hash.
  Float32List? _cachedEmbedding;
  int _cachedHash = 0;

  /// Initialise ONNX Runtime sessions from downloaded files.
  /// Returns true on success; on failure [initError] describes why.
  Future<bool> init() async {
    if (ready) return true;
    if (_initializing) return false;
    _initializing = true;
    try {
      if (!await allDownloaded()) {
        initError = 'SAM 2 model components not downloaded';
        _initializing = false;
        return false;
      }
      OrtEnv.instance.init(logId: 'multiedy_sam2');
      final options = OrtSessionOptions()
        ..setInterOpNumThreads(2)
        ..setIntraOpNumThreads(4)
        ..setSessionGraphOptimizationLevel(GraphOptimizationLevel.ortEnableAll);
      final encBytes = (await _encoderStore.file()).readAsBytesSync();
      final decBytes = (await _decoderStore.file()).readAsBytesSync();
      _encoder = OrtSession.fromBuffer(encBytes, options);
      _decoder = OrtSession.fromBuffer(decBytes, options);
      initError = null;
      return true;
    } catch (e) {
      initError = '$e';
      _encoder = null;
      _decoder = null;
      return false;
    } finally {
      _initializing = false;
    }
  }

  int _contentHash(img.Image image) {
    var h = (image.width * 1000003) ^ (image.height * 9176);
    final sx = math.max(1, image.width ~/ 24);
    final sy = math.max(1, image.height ~/ 24);
    for (var y = 0; y < image.height; y += sy) {
      for (var x = 0; x < image.width; x += sx) {
        final p = image.getPixel(x, y);
        h =
            (h * 31 +
                p.r.toInt() * 3 +
                p.g.toInt() * 5 +
                p.b.toInt() * 7 +
                p.a.toInt()) &
            0x7fffffff;
      }
    }
    return h;
  }

  Future<Float32List> _embed(img.Image src) async {
    final hash = _contentHash(src);
    final cached = _cachedEmbedding;
    if (cached != null && _cachedHash == hash) return cached;

    final longest = math.max(src.width, src.height);
    final scale = _target / longest;
    final nw = (src.width * scale).round().clamp(1, _target);
    final nh = (src.height * scale).round().clamp(1, _target);
    final resized = (nw == src.width && nh == src.height)
        ? src
        : img.copyResize(
            src,
            width: nw,
            height: nh,
            interpolation: img.Interpolation.average,
          );

    final pixels = Float32List(nw * nh * 3);
    var i = 0;
    for (var y = 0; y < nh; y++) {
      for (var x = 0; x < nw; x++) {
        final p = resized.getPixel(x, y);
        pixels[i++] = p.r.toDouble();
        pixels[i++] = p.g.toDouble();
        pixels[i++] = p.b.toDouble();
      }
    }
    final input = OrtValueTensor.createTensorWithDataList(pixels, [nh, nw, 3]);
    final runOptions = OrtRunOptions();
    List<OrtValue?> outputs;
    try {
      outputs =
          await _encoder!.runAsync(runOptions, {'input_image': input}) ??
          _encoder!.run(runOptions, {'input_image': input});
    } catch (_) {
      outputs = _encoder!.run(runOptions, {'input_image': input});
    }
    input.release();
    runOptions.release();
    final flat = _flatten(outputs.first?.value, 256 * 64 * 64);
    for (final o in outputs) {
      o?.release();
    }
    _cachedEmbedding = flat;
    _cachedHash = hash;
    return flat;
  }

  /// Segment starting from [point] (document coords). If [maskHint] is given
  /// (e.g. a drawn lasso/rectangle), it is passed to the decoder as
  /// mask_input so SAM refines/grows from that area instead of guessing
  /// from a single point. Returns null when the model is unavailable or
  /// inference fails.
  Future<SelectionMask?> segment(
    img.Image src,
    Offset point, {
    SelectionMask? maskHint,
  }) async {
    if (!ready) {
      if (!await init()) return null;
    }
    _running++;
    try {
      final embedding = await _embed(src);
      final longest = math.max(src.width, src.height);
      final scale = _target / longest;
      final px = point.dx.clamp(0.0, src.width - 1.0) * scale;
      final py = point.dy.clamp(0.0, src.height - 1.0) * scale;

      final embTensor = OrtValueTensor.createTensorWithDataList(embedding, [
        1,
        256,
        64,
        64,
      ]);
      final coordsTensor = OrtValueTensor.createTensorWithDataList(
        Float32List.fromList([px, py, px, py]),
        [1, 2, 2],
      );
      final labelsTensor = OrtValueTensor.createTensorWithDataList(
        Float32List.fromList([1, 1]),
        [1, 2],
      );
      // Build mask_input: hint mask resized to 256x256, or zeros.
      final hint = maskHint != null ? _maskTo256(maskHint) : null;
      final maskInput = OrtValueTensor.createTensorWithDataList(
        hint ?? Float32List(256 * 256),
        [1, 1, 256, 256],
      );
      final hasMask = OrtValueTensor.createTensorWithDataList(
        Float32List.fromList([hint != null ? 1 : 0]),
        [1],
      );
      final origSize = OrtValueTensor.createTensorWithDataList(
        Float32List.fromList([src.height.toDouble(), src.width.toDouble()]),
        [2],
      );
      final runOptions = OrtRunOptions();
      final inputs = {
        'image_embeddings': embTensor,
        'point_coords': coordsTensor,
        'point_labels': labelsTensor,
        'mask_input': maskInput,
        'has_mask_input': hasMask,
        'orig_im_size': origSize,
      };
      List<OrtValue?> outputs;
      try {
        outputs =
            await _decoder!.runAsync(runOptions, inputs) ??
            _decoder!.run(runOptions, inputs);
      } catch (_) {
        outputs = _decoder!.run(runOptions, inputs);
      }
      final logits = _flatten(outputs.first?.value, src.width * src.height);
      for (final t in [
        embTensor,
        coordsTensor,
        labelsTensor,
        maskInput,
        hasMask,
        origSize,
      ]) {
        t.release();
      }
      runOptions.release();
      for (final o in outputs) {
        o?.release();
      }

      final mask = SelectionMask(src.width, src.height);
      for (var i = 0; i < logits.length && i < mask.alpha.length; i++) {
        mask.alpha[i] = logits[i] > 0 ? 255 : 0;
      }
      return mask;
    } catch (_) {
      return null;
    } finally {
      _running--;
      if (_running == 0) {
        for (final s in _retired) {
          s.release();
        }
        _retired.clear();
      }
    }
  }

  /// Resize a [SelectionMask] to 256x256 float mask for SAM decoder input.
  Float32List _maskTo256(SelectionMask mask) {
    final out = Float32List(256 * 256);
    final w = mask.width;
    final h = mask.height;
    for (var ty = 0; ty < 256; ty++) {
      for (var tx = 0; tx < 256; tx++) {
        final sx = (tx * w / 256).round().clamp(0, w - 1);
        final sy = (ty * h / 256).round().clamp(0, h - 1);
        out[ty * 256 + tx] = mask.alphaAt(sx, sy) > 0 ? 1.0 : 0.0;
      }
    }
    return out;
  }

  /// Flatten the plugin's nested-list tensor value into a Float32List
  /// (row-major, matching the tensor layout).
  Float32List _flatten(Object? value, int expected) {
    final out = Float32List(expected);
    var n = 0;
    void walk(Object? v) {
      if (v is List) {
        for (final e in v) {
          walk(e);
        }
      } else if (v is num) {
        if (n < expected) out[n++] = v.toDouble();
      }
    }

    walk(value);
    return out;
  }

  void dispose() {
    for (final s in [?_encoder, ?_decoder]) {
      if (_running > 0) {
        _retired.add(s);
      } else {
        s.release();
      }
    }
    _encoder = null;
    _decoder = null;
    _cachedEmbedding = null;
  }
}
