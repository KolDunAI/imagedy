import 'dart:io' show Platform;
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:image/image.dart' as img;
import 'package:onnxruntime_v2/onnxruntime_v2.dart';

import '../engine/matte.dart';
import '../engine/selection.dart';
import 'model_store.dart';

/// One matting pass: [rgba] w×h RGBA bytes, [trimap] w×h (0 background,
/// 128 unknown, 255 foreground). Returns alpha 0..1, w×h.
typedef MattePass = Future<Float32List> Function(
  Uint8List rgba,
  Uint8List trimap,
  int w,
  int h,
);

/// "Refine edges": fits the current selection to the object's real
/// boundary, hair and semi-transparent parts included (soft alpha).
///
/// Network: ViTMatte-S (Yao et al., 2023, "Boosting Image Matting with
/// Pretrained Plain Vision Transformers", MIT), trained on
/// Composition-1k, ONNX export from the Transformers.js model hub
/// (Xenova/vitmatte-small-composition-1k, `onnx/model.onnx`, ~100 MB).
/// It takes the picture plus a trimap and predicts the alpha in the
/// unknown band — what makes hair come out strand by strand.
///
/// Protocol (Hugging Face VitMatteImageProcessor):
///   input `pixel_values` [1,4,H,W]: RGB/255 normalised (x-0.5)/0.5, then
///   the trimap /255 (0, 0.5, 1); H and W padded to a multiple of 32.
///   output `alphas` [1,1,H,W], 0..1.
///
/// The trimap comes from the selection: a band of [band] px around its
/// edge is "unknown", inside is foreground, outside background. Without
/// the model a guided filter (edge-aware, also gives soft alpha) is used.
class EdgeRefiner {
  static const store = ModelStore(
    url:
        'https://huggingface.co/Xenova/vitmatte-small-composition-1k/'
        'resolve/main/onnx/model.onnx',
    fileName: 'vitmatte_small_composition_1k.onnx',
    minBytes: 60 * 1024 * 1024,
    approxMb: 100,
    asset: 'assets/models/vitmatte_small_composition_1k.onnx',
  );

  /// Longest side of the area sent to the network. Larger = finer hair,
  /// slower; phones stay within ~45 s.
  static int get maxSide {
    if (kIsWeb) return 768;
    return Platform.isAndroid || Platform.isIOS ? 1024 : 1536;
  }

  /// Windows of the detailed round; more only cost time on a phone.
  static int get maxTiles =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS) ? 8 : 20;

  OrtSession? _session;
  Future<bool>? _loading;

  /// Bumped by [dispose]: a load that finishes after it is dropped.
  int _gen = 0;
  bool _running = false;
  String? initError;

  Future<bool> init() => _loading ??= _init();

  Future<bool> _init() async {
    try {
      if (!await store.downloaded()) {
        _loading = null;
        return false;
      }
      final gen = _gen;
      final opened = await openSessionInBackground(
        (await store.file()).path,
        basic: false,
      );
      if (gen != _gen) {
        opened.release();
        return false;
      }
      _session = opened;
      return true;
    } catch (e) {
      initError = '$e';
      _session = null;
      _loading = null;
      return false;
    }
  }

  Future<Float32List> runPass(
    Uint8List rgba,
    Uint8List trimap,
    int w,
    int h,
  ) async {
    final s = _session!;
    _running = true;
    // pad to a multiple of 32 (edge replicate)
    final pw = (w + 31) ~/ 32 * 32, ph = (h + 31) ~/ 32 * 32;
    final n = pw * ph;
    final input = Float32List(4 * n);
    for (var y = 0; y < ph; y++) {
      final sy = math.min(y, h - 1);
      for (var x = 0; x < pw; x++) {
        final sx = math.min(x, w - 1);
        final si = sy * w + sx;
        final di = y * pw + x;
        input[di] = rgba[si * 4] / 127.5 - 1;
        input[n + di] = rgba[si * 4 + 1] / 127.5 - 1;
        input[2 * n + di] = rgba[si * 4 + 2] / 127.5 - 1;
        input[3 * n + di] = trimap[si] / 255;
      }
    }
    final t = OrtValueTensor.createTensorWithDataList(input, [1, 4, ph, pw]);
    final opts = OrtRunOptions();
    final inputs = {s.inputNames.first: t};
    List<OrtValue?> outputs;
    try {
      outputs = await s.runAsync(opts, inputs) ?? s.run(opts, inputs);
    } catch (_) {
      outputs = s.run(opts, inputs);
    } finally {
      _running = false;
      if (!identical(s, _session)) s.release(); // disposed meanwhile
    }
    t.release();
    opts.release();
    final flat = Float32List(n);
    var k = 0;
    void walk(Object? v) {
      if (v is List) {
        for (final e in v) {
          walk(e);
        }
      } else if (v is num) {
        if (k < n) flat[k++] = v.toDouble();
      }
    }

    walk(outputs.first?.value);
    for (final o in outputs) {
      o?.release();
    }
    final out = Float32List(w * h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        out[y * w + x] = flat[y * pw + x].clamp(0.0, 1.0);
      }
    }
    return out;
  }

  void dispose() {
    _gen++;
    if (!_running) _session?.release(); // else released after the pass
    _session = null;
    _loading = null;
  }
}

/// Refine [sel] against the picture [src]. [band] is the width (px) of the
/// uncertain zone around the selection edge. Without [pass] a guided filter
/// finds the alpha there. With [pass] (ViTMatte) it is found in two rounds:
/// the whole edge at once, scaled to [maxSide], which tells hair from
/// background; then windows of [tile] px in full resolution, at most
/// [maxTiles] and only within [budget], which bring out single strands.
Future<SelectionMask> refineSelectionEdges(
  img.Image src,
  SelectionMask sel, {
  required int band,
  MattePass? pass,
  int maxSide = 1024,
  int tile = 768,
  int maxTiles = 16,
  Duration budget = const Duration(seconds: 60),
  void Function(double progress)? onProgress,
}) async {
  if (pass == null) return _refineOnce(src, sel, band, band);
  final clock = Stopwatch()..start();
  final w = src.width, h = src.height;
  final coarse = await _refineOnce(
    src,
    sel,
    band * 2,
    (band * 1.15).ceil(),
    pass: pass,
    maxSide: maxSide,
  );
  onProgress?.call(0.4);
  final tri = await _detailTrimap(src, coarse.alpha);
  final windows = _windows(tri, w, h, tile);
  final rgba = src.getBytes(order: img.ChannelOrder.rgba);
  final sum = Float32List(w * h), weight = Float32List(w * h);
  final count = math.min(maxTiles, windows.length);
  for (var n = 0; n < count; n++) {
    // enough time for one more of the same length?
    if (clock.elapsed + clock.elapsed ~/ (n + 2) > budget) break;
    final (x0, y0, _) = windows[n];
    final tw = math.min(tile, w), th = math.min(tile, h);
    final crop = Uint8List(tw * th * 4), ctri = Uint8List(tw * th);
    for (var y = 0; y < th; y++) {
      final o = (y + y0) * w + x0;
      crop.setRange(y * tw * 4, (y + 1) * tw * 4, rgba, o * 4);
      ctri.setRange(y * tw, (y + 1) * tw, tri, o);
    }
    final part = await pass(crop, ctri, tw, th);
    for (var y = 0; y < th; y++) {
      for (var x = 0; x < tw; x++) {
        // windows fade into each other
        final e = math.min(
          math.min(x + 1, tw - x),
          math.min(math.min(y + 1, th - y), _overlap),
        );
        final i = (y + y0) * w + x + x0;
        sum[i] += part[y * tw + x] * e;
        weight[i] += e;
      }
    }
    onProgress?.call(0.4 + 0.55 * (n + 1) / count);
  }
  final alpha = Uint8List(w * h);
  for (var i = 0; i < alpha.length; i++) {
    if (tri[i] != 128) {
      alpha[i] = tri[i];
    } else if (weight[i] == 0) {
      alpha[i] = coarse.alpha[i];
    } else {
      // almost clear and almost solid are noise of the network
      final v = (sum[i] / weight[i] - 0.03) / 0.94;
      alpha[i] = (v * 255).round().clamp(0, 255);
    }
  }
  return SelectionMask(w, h, await _limitByColor(src, alpha, tri));
}

// On their own, so that the isolate gets nothing but the picture and alpha.
Future<Uint8List> _detailTrimap(img.Image src, Uint8List coarse) =>
    Isolate.run(() => detailTrimap(src, coarse));

Future<Uint8List> _limitByColor(
  img.Image src,
  Uint8List alpha,
  Uint8List tri,
) => Isolate.run(() {
  limitByColor(src, alpha, tri);
  return alpha;
});

/// How far neighbouring windows overlap at least.
const _overlap = 128;

/// Windows of [size] px that cover the unknown part of [tri], those with most
/// of it first.
List<(int x, int y, int unknown)> _windows(
  Uint8List tri,
  int w,
  int h,
  int size,
) {
  var minX = w, minY = h, maxX = -1, maxY = -1;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      if (tri[y * w + x] != 128) continue;
      minX = math.min(minX, x);
      maxX = math.max(maxX, x);
      minY = math.min(minY, y);
      maxY = math.max(maxY, y);
    }
  }
  if (maxX < 0) return const [];
  List<int> starts(int from, int to, int all) {
    final length = to - from;
    if (length <= size) {
      final centred = from - (size - length) ~/ 2;
      return [math.max(0, math.min(centred, all - size))];
    }
    final n = ((length - _overlap) / (size - _overlap)).ceil();
    return [
      for (var i = 0; i < n; i++)
        from + ((length - size) * i / (n - 1)).round(),
    ];
  }

  final out = <(int, int, int)>[];
  for (final y0 in starts(minY, maxY + 1, h)) {
    for (final x0 in starts(minX, maxX + 1, w)) {
      var unknown = 0;
      for (var y = y0; y < math.min(h, y0 + size); y++) {
        for (var x = x0; x < math.min(w, x0 + size); x++) {
          if (tri[y * w + x] == 128) unknown++;
        }
      }
      if (unknown > 0) out.add((x0, y0, unknown));
    }
  }
  return out..sort((a, b) => b.$3.compareTo(a.$3));
}

/// One round over the whole edge: unknown are [outside] px beyond the
/// selection edge and [inside] px within it.
Future<SelectionMask> _refineOnce(
  img.Image src,
  SelectionMask sel,
  int outside,
  int inside, {
  MattePass? pass,
  int maxSide = 1024,
}) async {
  final w = src.width, h = src.height;
  final bin = Uint8List(w * h);
  for (var i = 0; i < bin.length; i++) {
    bin[i] = sel.alpha[i] >= 128 ? 255 : 0;
  }
  final grown = _dilate(bin, w, h, outside);
  final shrunk = _erode(bin, w, h, inside);
  // trimap and its unknown bounds
  final tri = Uint8List(w * h);
  var minX = w, minY = h, maxX = -1, maxY = -1;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = y * w + x;
      if (shrunk[i] != 0) {
        tri[i] = 255;
      } else if (grown[i] != 0) {
        tri[i] = 128;
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;
      }
    }
  }
  final out = SelectionMask(w, h, Uint8List.fromList(tri));
  for (var i = 0; i < out.alpha.length; i++) {
    if (out.alpha[i] == 128) out.alpha[i] = 0;
  }
  if (maxX < 0) return out;
  // context margin around the band
  final m = outside * 2;
  final x0 = math.max(0, minX - m), y0 = math.max(0, minY - m);
  final x1 = math.min(w, maxX + 1 + m), y1 = math.min(h, maxY + 1 + m);
  final cw = x1 - x0, ch = y1 - y0;
  final rgba = src.getBytes(order: img.ChannelOrder.rgba);
  final crop = Uint8List(cw * ch * 4);
  final ctri = Uint8List(cw * ch);
  for (var y = 0; y < ch; y++) {
    final si = ((y + y0) * w + x0) * 4;
    crop.setRange(y * cw * 4, (y + 1) * cw * 4, rgba, si);
    for (var x = 0; x < cw; x++) {
      ctri[y * cw + x] = tri[(y + y0) * w + x0 + x];
    }
  }
  Float32List alpha;
  if (pass != null) {
    final scale = math.min(1.0, maxSide / math.max(cw, ch));
    if (scale < 1) {
      final sw = math.max(1, (cw * scale).round());
      final sh = math.max(1, (ch * scale).round());
      final si = img.copyResize(
        img.Image.fromBytes(
          width: cw,
          height: ch,
          bytes: crop.buffer,
          numChannels: 4,
          order: img.ChannelOrder.rgba,
        ),
        width: sw,
        height: sh,
        interpolation: img.Interpolation.cubic,
      );
      final st = img.copyResize(
        img.Image.fromBytes(
          width: cw,
          height: ch,
          bytes: ctri.buffer,
          numChannels: 1,
        ),
        width: sw,
        height: sh,
        interpolation: img.Interpolation.nearest,
      );
      final small = await pass(
        Uint8List.fromList(si.getBytes(order: img.ChannelOrder.rgba)),
        Uint8List.fromList(st.getBytes()),
        sw,
        sh,
      );
      alpha = _upsample(small, sw, sh, cw, ch);
    } else {
      alpha = await pass(crop, ctri, cw, ch);
    }
  } else {
    alpha = _guidedAlpha(crop, ctri, cw, ch, math.max(2, outside ~/ 2));
  }
  for (var y = 0; y < ch; y++) {
    for (var x = 0; x < cw; x++) {
      final i = (y + y0) * w + x0 + x;
      if (tri[i] != 128) continue;
      out.alpha[i] = (alpha[y * cw + x] * 255).round().clamp(0, 255);
    }
  }
  return out;
}

Float32List _upsample(Float32List a, int sw, int sh, int w, int h) {
  final out = Float32List(w * h);
  for (var y = 0; y < h; y++) {
    final fy = ((y + 0.5) * sh / h - 0.5).clamp(0.0, sh - 1.0);
    final y0 = fy.floor(), y1 = math.min(y0 + 1, sh - 1);
    final ty = fy - y0;
    for (var x = 0; x < w; x++) {
      final fx = ((x + 0.5) * sw / w - 0.5).clamp(0.0, sw - 1.0);
      final x0 = fx.floor(), x1 = math.min(x0 + 1, sw - 1);
      final tx = fx - x0;
      final top = a[y0 * sw + x0] * (1 - tx) + a[y0 * sw + x1] * tx;
      final bot = a[y1 * sw + x0] * (1 - tx) + a[y1 * sw + x1] * tx;
      out[y * w + x] = top * (1 - ty) + bot * ty;
    }
  }
  return out;
}

/// Without the network: per pixel of the band, the local mean colour of
/// the known foreground (F) and background (B) around it; alpha is the
/// position of the pixel's colour between them, (I−B)·(F−B)/|F−B|². This
/// follows the real edge and gives partial alpha on soft / thin parts.
/// A light guided filter (He et al.) then removes noise along the image
/// edges.
Float32List _guidedAlpha(Uint8List rgba, Uint8List tri, int w, int h, int r) {
  final n = w * h;
  final rad = r * 4;
  final fm = Float64List(n), bm = Float64List(n);
  final fc = [Float64List(n), Float64List(n), Float64List(n)];
  final bc = [Float64List(n), Float64List(n), Float64List(n)];
  for (var i = 0; i < n; i++) {
    final f = tri[i] == 255, b = tri[i] == 0;
    fm[i] = f ? 1 : 0;
    bm[i] = b ? 1 : 0;
    for (var ch = 0; ch < 3; ch++) {
      final v = rgba[i * 4 + ch] / 255;
      fc[ch][i] = f ? v : 0;
      bc[ch][i] = b ? v : 0;
    }
  }
  final sfm = _box(fm, w, h, rad), sbm = _box(bm, w, h, rad);
  final sfc = [for (final a in fc) _box(a, w, h, rad)];
  final sbc = [for (final a in bc) _box(a, w, h, rad)];
  // global fallbacks when a side has no known pixel nearby
  final gF = List<double>.filled(3, 1), gB = List<double>.filled(3, 0);
  var nf = 0.0, nb = 0.0;
  final tf = [0.0, 0.0, 0.0], tb = [0.0, 0.0, 0.0];
  for (var i = 0; i < n; i++) {
    nf += fm[i];
    nb += bm[i];
    for (var ch = 0; ch < 3; ch++) {
      tf[ch] += fc[ch][i];
      tb[ch] += bc[ch][i];
    }
  }
  for (var ch = 0; ch < 3; ch++) {
    if (nf > 0) gF[ch] = tf[ch] / nf;
    if (nb > 0) gB[ch] = tb[ch] / nb;
  }
  final alpha = Float64List(n);
  final guide = Float64List(n);
  for (var i = 0; i < n; i++) {
    guide[i] =
        (0.299 * rgba[i * 4] +
            0.587 * rgba[i * 4 + 1] +
            0.114 * rgba[i * 4 + 2]) /
        255;
    if (tri[i] != 128) {
      alpha[i] = tri[i] == 255 ? 1 : 0;
      continue;
    }
    var num = 0.0, den = 0.0;
    for (var ch = 0; ch < 3; ch++) {
      final f = sfm[i] > 1e-9 ? sfc[ch][i] / sfm[i] : gF[ch];
      final b = sbm[i] > 1e-9 ? sbc[ch][i] / sbm[i] : gB[ch];
      final v = rgba[i * 4 + ch] / 255;
      num += (v - b) * (f - b);
      den += (f - b) * (f - b);
    }
    alpha[i] = den < 1e-6 ? 0.5 : (num / den).clamp(0.0, 1.0);
  }
  // smooth along the image edges
  final rr = math.max(1, r ~/ 3);
  final ip = Float64List(n), ii = Float64List(n);
  for (var i = 0; i < n; i++) {
    ip[i] = guide[i] * alpha[i];
    ii[i] = guide[i] * guide[i];
  }
  final mI = _box(guide, w, h, rr), mP = _box(alpha, w, h, rr);
  final mIP = _box(ip, w, h, rr), mII = _box(ii, w, h, rr);
  const eps = 1e-4;
  final a = Float64List(n), b = Float64List(n);
  for (var i = 0; i < n; i++) {
    final cov = mIP[i] - mI[i] * mP[i];
    final v = mII[i] - mI[i] * mI[i];
    a[i] = cov / (v + eps);
    b[i] = mP[i] - a[i] * mI[i];
  }
  final ma = _box(a, w, h, rr), mb = _box(b, w, h, rr);
  final out = Float32List(n);
  for (var i = 0; i < n; i++) {
    out[i] = (ma[i] * guide[i] + mb[i]).clamp(0.0, 1.0);
  }
  return out;
}

Float64List _box(Float64List src, int w, int h, int r) {
  final tmp = Float64List(w * h), out = Float64List(w * h);
  for (var y = 0; y < h; y++) {
    var s = 0.0;
    var c = 0;
    for (var x = -r; x < w; x++) {
      final add = x + r;
      if (add < w) {
        s += src[y * w + add];
        c++;
      }
      final rem = x - r - 1;
      if (rem >= 0) {
        s -= src[y * w + rem];
        c--;
      }
      if (x >= 0) tmp[y * w + x] = s / c;
    }
  }
  for (var x = 0; x < w; x++) {
    var s = 0.0;
    var c = 0;
    for (var y = -r; y < h; y++) {
      final add = y + r;
      if (add < h) {
        s += tmp[add * w + x];
        c++;
      }
      final rem = y - r - 1;
      if (rem >= 0) {
        s -= tmp[rem * w + x];
        c--;
      }
      if (y >= 0) out[y * w + x] = s / c;
    }
  }
  return out;
}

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

Uint8List _erode(Uint8List m, int w, int h, int r) {
  final inv = Uint8List(m.length);
  for (var i = 0; i < m.length; i++) {
    inv[i] = m[i] == 0 ? 255 : 0;
  }
  final d = _dilate(inv, w, h, r);
  for (var i = 0; i < d.length; i++) {
    d[i] = d[i] == 0 ? 255 : 0;
  }
  return d;
}
