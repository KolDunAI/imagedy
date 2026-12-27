import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:onnxruntime_v2/onnxruntime_v2.dart';

import '../engine/selection.dart';
import 'model_store.dart';

/// Runs one 512×512 inpainting pass: [rgb] is the window resized to
/// 512×512 (RGBA bytes), [hole] its mask (255 = fill). Returns RGBA bytes
/// of the same size.
typedef InpaintPass = Future<Uint8List> Function(
  Uint8List rgba,
  Uint8List hole,
);

/// AI fill ("content-aware fill") backed by LaMa — Resolution-robust Large
/// Mask Inpainting with Fourier Convolutions (Suvorov et al., 2021,
/// Apache-2.0), exported to ONNX by Carve (huggingface.co/Carve/LaMa-ONNX,
/// `lama_fp32.onnx`, ~208 MB, fixed 512×512 input).
///
/// Protocol of that export:
///   inputs  `image` [1,3,512,512] float RGB 0..1, `mask` [1,1,512,512]
///           float, 1 = pixels to fill;
///   output  [1,3,512,512] RGB (0..255; 0..1 is detected and scaled).
///
/// The model is not bundled (it is large): it is downloaded once, on first
/// use, into the app support folder. Without it (offline, or the download
/// failed) [inpaint] falls back to a pure-Dart multiscale fill.
///
/// Quality first: holes are filled in 512-px windows at the image's own
/// resolution (LaMa's native size) instead of shrinking the whole picture,
/// each window sees the area already filled by the previous one, and the
/// window grows only when the hole is thick or the time budget (about 45 s
/// on a phone) would be exceeded.
class LamaInpainter {
  static const modelUrl =
      'https://huggingface.co/Carve/LaMa-ONNX/resolve/main/lama_fp32.onnx';
  static const modelFileName = 'lama_fp32.onnx';
  static const _minModelBytes = 150 * 1024 * 1024;
  static const size = 512;

  /// Whole-fill time budget.
  static const budget = Duration(seconds: 42);

  OrtSession? _session;
  String? initError;
  bool get ready => _session != null;
  Future<bool>? _loading;

  /// Bumped by [dispose]: a load that finishes after it is dropped.
  int _gen = 0;

  static const store = ModelStore(
    url: modelUrl,
    fileName: modelFileName,
    minBytes: _minModelBytes,
    approxMb: 208,
    asset: 'assets/models/lama_fp32.onnx',
  );

  static Future<bool> modelDownloaded() => store.downloaded();

  /// Load the downloaded model (no download here).
  Future<bool> init() => _loading ??= _init();

  Future<bool> _init() async {
    try {
      if (!await modelDownloaded()) {
        initError = 'model not downloaded';
        _loading = null;
        return false;
      }
      final gen = _gen;
      final opened = await openSessionInBackground(
        (await store.file()).path,
        basic: true,
      );
      if (gen != _gen) {
        opened.release();
        return false;
      }
      _session = opened;
      initError = null;
      return true;
    } catch (e) {
      initError = '$e';
      _session = null;
      _loading = null;
      return false;
    }
  }

  /// Sessions dropped by [dispose] while a fill was using them: they are
  /// released when that fill ends (releasing a running session crashes).
  final List<OrtSession> _retired = [];
  int _running = 0;

  /// Fill [hole] of [src] with the model. Everything (window cutting, the
  /// model, pasting) runs in a background isolate: the UI stays free.
  Future<img.Image> fill(
    img.Image src,
    SelectionMask hole, {
    void Function(double)? onProgress,
  }) async {
    final s = _session!;
    _running++;
    try {
      return await fillInBackground(
        src,
        hole,
        sessionAddress: s.address,
        onProgress: onProgress,
      );
    } finally {
      _running--;
      if (_running == 0) {
        for (final r in _retired) {
          r.release();
        }
        _retired.clear();
      }
    }
  }

  /// One model pass (see [InpaintPass]); blocks, call it off the UI
  /// isolate.
  static Uint8List _pass(OrtSession s, Uint8List rgba, Uint8List hole) {
    const n = size * size;
    final image = Float32List(3 * n);
    final mask = Float32List(n);
    for (var i = 0; i < n; i++) {
      final m = hole[i] > 0;
      mask[i] = m ? 1 : 0;
      // the model ignores the hole's content; keep it neutral
      image[i] = m ? 0 : rgba[i * 4] / 255;
      image[n + i] = m ? 0 : rgba[i * 4 + 1] / 255;
      image[2 * n + i] = m ? 0 : rgba[i * 4 + 2] / 255;
    }
    final names = s.inputNames;
    final maskName = names.firstWhere(
      (e) => e.toLowerCase().contains('mask'),
      orElse: () => names.last,
    );
    final imageName = names.firstWhere(
      (e) => e != maskName,
      orElse: () => names.first,
    );
    final ti = OrtValueTensor.createTensorWithDataList(image, [
      1,
      3,
      size,
      size,
    ]);
    final tm = OrtValueTensor.createTensorWithDataList(mask, [
      1,
      1,
      size,
      size,
    ]);
    final opts = OrtRunOptions();
    final outputs = s.run(opts, {imageName: ti, maskName: tm});
    ti.release();
    tm.release();
    opts.release();
    final flat = Float32List(3 * n);
    var k = 0;
    var maxV = 0.0;
    void walk(Object? v) {
      if (v is List) {
        for (final e in v) {
          walk(e);
        }
      } else if (v is num) {
        if (k < flat.length) {
          final d = v.toDouble();
          flat[k++] = d;
          if (d > maxV) maxV = d;
        }
      }
    }

    walk(outputs.first?.value);
    for (final o in outputs) {
      o?.release();
    }
    final scale = maxV <= 1.5 ? 255.0 : 1.0;
    final out = Uint8List(n * 4);
    for (var i = 0; i < n; i++) {
      out[i * 4] = (flat[i] * scale).round().clamp(0, 255);
      out[i * 4 + 1] = (flat[n + i] * scale).round().clamp(0, 255);
      out[i * 4 + 2] = (flat[2 * n + i] * scale).round().clamp(0, 255);
      out[i * 4 + 3] = 255;
    }
    return out;
  }

  void dispose() {
    _gen++;
    final s = _session;
    if (s != null) {
      if (_running > 0) {
        _retired.add(s);
      } else {
        s.release();
      }
    }
    _session = null;
    _loading = null;
  }
}

/// [inpaintImage] in a background isolate. [sessionAddress] is a loaded
/// LaMa session; null = the built-in fill.
Future<img.Image> fillInBackground(
  img.Image src,
  SelectionMask hole, {
  int? sessionAddress,
  void Function(double)? onProgress,
}) async {
  final w = src.width, h = src.height;
  final port = ReceivePort();
  final done = Completer<Uint8List>();
  port.listen((m) {
    if (m is double) {
      onProgress?.call(m);
    } else if (done.isCompleted) {
      return;
    } else if (m is TransferableTypedData) {
      done.complete(m.materialize().asUint8List());
    } else {
      // [error, stack] from onError, null from onExit
      done.completeError(
        StateError(m is List ? '${m.first}' : 'the fill isolate stopped'),
      );
    }
  });
  try {
    await Isolate.spawn(
      _fillIsolate,
      (
        port: port.sendPort,
        rgba: Uint8List.fromList(src.getBytes(order: img.ChannelOrder.rgba)),
        hole: hole.alpha,
        w: w,
        h: h,
        session: sessionAddress,
      ),
      onError: port.sendPort,
      onExit: port.sendPort,
      debugName: 'ai-fill',
    );
    final bytes = await done.future;
    return img.Image.fromBytes(
      width: w,
      height: h,
      bytes: bytes.buffer,
      bytesOffset: bytes.offsetInBytes,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
  } finally {
    port.close();
  }
}

typedef _FillJob = ({
  SendPort port,
  Uint8List rgba,
  Uint8List hole,
  int w,
  int h,
  int? session,
});

Future<void> _fillIsolate(_FillJob job) async {
  final address = job.session;
  final session = address == null ? null : OrtSession.fromAddress(address);
  final out = await inpaintImage(
    img.Image.fromBytes(
      width: job.w,
      height: job.h,
      bytes: job.rgba.buffer,
      bytesOffset: job.rgba.offsetInBytes,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    ),
    SelectionMask(job.w, job.h, job.hole),
    pass: session == null
        ? null
        : (rgba, hole) async => LamaInpainter._pass(session, rgba, hole),
    onProgress: (v) => job.port.send(v),
  );
  job.port.send(
    TransferableTypedData.fromList([
      out.getBytes(order: img.ChannelOrder.rgba),
    ]),
  );
}

/// Fill the [hole] (alpha > 0) of [src] and return the new image. With
/// [pass] (a LaMa run) the fill is done in model windows; without it a
/// multiscale diffusion fill is used. Pixels outside the hole are kept;
/// filled pixels are opaque, the hole edge is feathered by a few pixels.
/// [onProgress] gets 0..1.
Future<img.Image> inpaintImage(
  img.Image src,
  SelectionMask hole, {
  InpaintPass? pass,
  Duration budget = LamaInpainter.budget,
  void Function(double)? onProgress,
}) async {
  final w = src.width, h = src.height;
  final rgba = Uint8List.fromList(src.getBytes(order: img.ChannelOrder.rgba));
  // binary hole, grown by a few px so the seam lands on known pixels
  final grow = math.max(3, (math.max(w, h) / 300).round());
  var todo = _dilate(_binary(hole.alpha), w, h, grow);
  final soft = _blurMask(todo, w, h, 2);
  if (!todo.any((v) => v != 0)) return img.Image.from(src);

  if (pass == null) {
    _diffusionFill(rgba, todo, w, h);
  } else {
    final started = DateTime.now();
    final thick = _maxDistance(todo, w, h);
    // window: native 512, larger only for thick holes (need context)
    var win = math.max(LamaInpainter.size, (thick * 5).round());
    var runs = 0;
    Duration? perRun;
    final total = todo.where((v) => v != 0).length;
    while (true) {
      final b = _bounds(todo, w, h);
      if (b == null) break;
      // keep within the time budget: grow the window when needed
      if (perRun != null) {
        final left = budget - DateTime.now().difference(started);
        final need = _windowCount(todo, w, h, win);
        final can = left.inMilliseconds ~/ math.max(1, perRun.inMilliseconds);
        if (can < 1) {
          _diffusionFill(rgba, todo, w, h);
          break;
        }
        if (need > can) {
          win = (win * math.sqrt(need / can)).ceil();
        }
      }
      // the first unfilled pixel decides the next window
      final (cx, cy) = _firstHole(todo, w, h, b);
      final ws = math.min(win, w), hs = math.min(win, h);
      final x0 = (cx - ws ~/ 4).clamp(0, w - ws);
      final y0 = (cy - hs ~/ 4).clamp(0, h - hs);
      final t0 = DateTime.now();
      final (winRgba, winHole) = _resizeWindow(rgba, todo, w, x0, y0, ws, hs);
      final res = await pass(winRgba, winHole);
      _pasteWindow(rgba, todo, w, x0, y0, ws, hs, res);
      runs++;
      perRun = DateTime.now().difference(t0);
      final left = todo.where((v) => v != 0).length;
      onProgress?.call(1 - left / total);
      if (runs > 400) {
        _diffusionFill(rgba, todo, w, h);
        break;
      }
    }
  }
  // blend: hole (soft edge) takes the fill, the rest stays
  final out = Uint8List.fromList(src.getBytes(order: img.ChannelOrder.rgba));
  for (var i = 0; i < w * h; i++) {
    final m = soft[i];
    if (m == 0) continue;
    final a = m / 255;
    for (var ch = 0; ch < 3; ch++) {
      out[i * 4 + ch] = (out[i * 4 + ch] * (1 - a) + rgba[i * 4 + ch] * a)
          .round();
    }
    out[i * 4 + 3] = math.max(out[i * 4 + 3], m);
  }
  onProgress?.call(1);
  return img.Image.fromBytes(
    width: w,
    height: h,
    bytes: out.buffer,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
}

Uint8List _binary(Uint8List a) {
  final o = Uint8List(a.length);
  for (var i = 0; i < a.length; i++) {
    o[i] = a[i] > 8 ? 255 : 0;
  }
  return o;
}

/// Square dilation by [r] (separable max).
Uint8List _dilate(Uint8List m, int w, int h, int r) {
  final tmp = Uint8List(m.length);
  for (var y = 0; y < h; y++) {
    var last = -1 << 30;
    for (var x = 0; x < w; x++) {
      if (m[y * w + x] != 0) last = x;
      if (x - last <= r) tmp[y * w + x] = 255;
    }
    last = 1 << 30;
    for (var x = w - 1; x >= 0; x--) {
      if (m[y * w + x] != 0) last = x;
      if (last - x <= r) tmp[y * w + x] = 255;
    }
  }
  final out = Uint8List(m.length);
  for (var x = 0; x < w; x++) {
    var last = -1 << 30;
    for (var y = 0; y < h; y++) {
      if (tmp[y * w + x] != 0) last = y;
      if (y - last <= r) out[y * w + x] = 255;
    }
    last = 1 << 30;
    for (var y = h - 1; y >= 0; y--) {
      if (tmp[y * w + x] != 0) last = y;
      if (last - y <= r) out[y * w + x] = 255;
    }
  }
  return out;
}

/// Box blur of the mask, keeping full strength inside it.
Uint8List _blurMask(Uint8List m, int w, int h, int r) {
  final grown = _dilate(m, w, h, r);
  final out = Uint8List(m.length);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = y * w + x;
      if (m[i] != 0) {
        out[i] = 255;
        continue;
      }
      if (grown[i] == 0) continue;
      var s = 0, n = 0;
      for (var dy = -r; dy <= r; dy++) {
        final yy = y + dy;
        if (yy < 0 || yy >= h) continue;
        for (var dx = -r; dx <= r; dx++) {
          final xx = x + dx;
          if (xx < 0 || xx >= w) continue;
          s += m[yy * w + xx];
          n++;
        }
      }
      out[i] = n == 0 ? 0 : s ~/ n;
    }
  }
  return out;
}

/// Largest chamfer distance from a hole pixel to the nearest known pixel.
double _maxDistance(Uint8List m, int w, int h) {
  const inf = 1 << 28;
  final d = Int32List(w * h);
  for (var i = 0; i < d.length; i++) {
    d[i] = m[i] != 0 ? inf : 0;
  }
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = y * w + x;
      if (d[i] == 0) continue;
      var v = d[i];
      if (x > 0) v = math.min(v, d[i - 1] + 3);
      if (y > 0) v = math.min(v, d[i - w] + 3);
      if (x > 0 && y > 0) v = math.min(v, d[i - w - 1] + 4);
      if (x < w - 1 && y > 0) v = math.min(v, d[i - w + 1] + 4);
      d[i] = v;
    }
  }
  var best = 0;
  for (var y = h - 1; y >= 0; y--) {
    for (var x = w - 1; x >= 0; x--) {
      final i = y * w + x;
      if (d[i] == 0) continue;
      var v = d[i];
      if (x < w - 1) v = math.min(v, d[i + 1] + 3);
      if (y < h - 1) v = math.min(v, d[i + w] + 3);
      if (x < w - 1 && y < h - 1) v = math.min(v, d[i + w + 1] + 4);
      if (x > 0 && y < h - 1) v = math.min(v, d[i + w - 1] + 4);
      d[i] = v;
      if (v < inf && v > best) best = v;
    }
  }
  return best / 3;
}

(int, int, int, int)? _bounds(Uint8List m, int w, int h) {
  var minX = w, minY = h, maxX = -1, maxY = -1;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      if (m[y * w + x] == 0) continue;
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
    }
  }
  return maxX < 0 ? null : (minX, minY, maxX, maxY);
}

(int, int) _firstHole(Uint8List m, int w, int h, (int, int, int, int) b) {
  for (var y = b.$2; y <= b.$4; y++) {
    for (var x = b.$1; x <= b.$3; x++) {
      if (m[y * w + x] != 0) return (x, y);
    }
  }
  return (b.$1, b.$2);
}

/// Rough number of windows of side [win] that cover the hole.
int _windowCount(Uint8List m, int w, int h, int win) {
  final step = math.max(1, (win * 0.75).floor());
  final seen = <int>{};
  for (var y = 0; y < h; y += 4) {
    for (var x = 0; x < w; x += 4) {
      if (m[y * w + x] != 0) seen.add((y ~/ step) * 100000 + x ~/ step);
    }
  }
  return math.max(1, seen.length);
}

/// Cut the window (x0, y0, ws, hs) and resize it to 512×512.
(Uint8List, Uint8List) _resizeWindow(
  Uint8List rgba,
  Uint8List hole,
  int w,
  int x0,
  int y0,
  int ws,
  int hs,
) {
  const s = LamaInpainter.size;
  final crop = img.Image(width: ws, height: hs, numChannels: 4);
  final cm = img.Image(width: ws, height: hs, numChannels: 1);
  final cb = crop.getBytes(order: img.ChannelOrder.rgba);
  final mb = cm.getBytes();
  for (var y = 0; y < hs; y++) {
    final si = ((y + y0) * w + x0) * 4;
    cb.setRange(y * ws * 4, (y + 1) * ws * 4, rgba, si);
    for (var x = 0; x < ws; x++) {
      mb[y * ws + x] = hole[(y + y0) * w + x0 + x];
      // transparent known pixels: show them as mid grey to the model
      final a = cb[(y * ws + x) * 4 + 3];
      if (a < 255) {
        for (var ch = 0; ch < 3; ch++) {
          final i = (y * ws + x) * 4 + ch;
          cb[i] = ((cb[i] * a + 128 * (255 - a)) / 255).round();
        }
      }
    }
  }
  final r = ws == s && hs == s
      ? crop
      : img.copyResize(
          crop,
          width: s,
          height: s,
          interpolation: img.Interpolation.cubic,
        );
  final rm = ws == s && hs == s
      ? cm
      : img.copyResize(
          cm,
          width: s,
          height: s,
          interpolation: img.Interpolation.nearest,
        );
  final hb = Uint8List.fromList(rm.getBytes());
  for (var i = 0; i < hb.length; i++) {
    hb[i] = hb[i] > 0 ? 255 : 0;
  }
  return (Uint8List.fromList(r.getBytes(order: img.ChannelOrder.rgba)), hb);
}

/// Put the model result back (only hole pixels) and mark them filled.
void _pasteWindow(
  Uint8List rgba,
  Uint8List hole,
  int w,
  int x0,
  int y0,
  int ws,
  int hs,
  Uint8List res,
) {
  const s = LamaInpainter.size;
  var r = img.Image.fromBytes(
    width: s,
    height: s,
    bytes: Uint8List.fromList(res).buffer,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
  if (ws != s || hs != s) {
    r = img.copyResize(
      r,
      width: ws,
      height: hs,
      interpolation: img.Interpolation.cubic,
    );
  }
  final rb = r.getBytes(order: img.ChannelOrder.rgba);
  for (var y = 0; y < hs; y++) {
    for (var x = 0; x < ws; x++) {
      final i = (y + y0) * w + x0 + x;
      if (hole[i] == 0) continue;
      final j = (y * ws + x) * 4;
      rgba[i * 4] = rb[j];
      rgba[i * 4 + 1] = rb[j + 1];
      rgba[i * 4 + 2] = rb[j + 2];
      rgba[i * 4 + 3] = 255;
      hole[i] = 0;
    }
  }
}

/// Pure-Dart fallback: push-pull pyramid fill (smooth colours from the
/// hole's border). Clears [hole].
void _diffusionFill(Uint8List rgba, Uint8List hole, int w, int h) {
  // level 0: known = not hole and not transparent
  final levels = <(Float32List, Float32List, int, int)>[];
  var cw = w, chh = h;
  var col = Float32List(w * h * 3);
  var wt = Float32List(w * h);
  for (var i = 0; i < w * h; i++) {
    if (hole[i] != 0) continue;
    final a = rgba[i * 4 + 3] / 255;
    if (a == 0) continue;
    wt[i] = a;
    for (var c = 0; c < 3; c++) {
      col[i * 3 + c] = rgba[i * 4 + c] * a;
    }
  }
  levels.add((col, wt, cw, chh));
  while (cw > 1 || chh > 1) {
    final nw = math.max(1, (cw + 1) ~/ 2), nh = math.max(1, (chh + 1) ~/ 2);
    final nc = Float32List(nw * nh * 3), nwt = Float32List(nw * nh);
    for (var y = 0; y < chh; y++) {
      for (var x = 0; x < cw; x++) {
        final i = y * cw + x, j = (y ~/ 2) * nw + x ~/ 2;
        nwt[j] += wt[i];
        for (var c = 0; c < 3; c++) {
          nc[j * 3 + c] += col[i * 3 + c];
        }
      }
    }
    col = nc;
    wt = nwt;
    cw = nw;
    chh = nh;
    levels.add((col, wt, cw, chh));
  }
  // pull: fill each level's unknowns from the coarser level
  for (var l = levels.length - 2; l >= 0; l--) {
    final (c0, w0, aw, ah) = levels[l];
    final (c1, w1, bw, bh) = levels[l + 1];
    for (var y = 0; y < ah; y++) {
      // bilinear, otherwise the coarse levels show up as blocks
      final ny = (y ~/ 2 + (y.isEven ? -1 : 1)).clamp(0, bh - 1);
      for (var x = 0; x < aw; x++) {
        final i = y * aw + x;
        if (w0[i] >= 0.999) continue;
        final nx = (x ~/ 2 + (x.isEven ? -1 : 1)).clamp(0, bw - 1);
        final near = (y ~/ 2) * bw, far = ny * bw;
        final from = [near + x ~/ 2, near + nx, far + x ~/ 2, far + nx];
        const share = [0.5625, 0.1875, 0.1875, 0.0625];
        var sum = 0.0;
        for (var k = 0; k < 4; k++) {
          if (w1[from[k]] > 0) sum += share[k];
        }
        if (sum == 0) continue;
        final need = 1 - w0[i];
        for (var k = 0; k < 4; k++) {
          final j = from[k];
          if (w1[j] <= 0) continue;
          final f = need * share[k] / sum / w1[j];
          for (var c = 0; c < 3; c++) {
            c0[i * 3 + c] += c1[j * 3 + c] * f;
          }
        }
        w0[i] = 1;
      }
    }
  }
  final (c0, w0, _, _) = levels.first;
  for (var i = 0; i < w * h; i++) {
    if (hole[i] == 0) continue;
    final ww = w0[i] <= 0 ? 1.0 : w0[i];
    for (var c = 0; c < 3; c++) {
      rgba[i * 4 + c] = (c0[i * 3 + c] / ww).round().clamp(0, 255);
    }
    rgba[i * 4 + 3] = 255;
    hole[i] = 0;
  }
}
