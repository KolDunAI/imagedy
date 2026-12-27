import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:onnxruntime/onnxruntime.dart';

import '../engine/selection.dart';
import 'clip_tokenizer.dart';
import 'model_store.dart';

/// Generative fill backed by Stable Diffusion 1.5 Inpainting.
///
/// Unlike LaMa (which only continues existing texture), a diffusion model
/// can synthesize *new* content inside a selection (a missing eye, sky,
/// clouds) guided by the mask boundaries and an optional text prompt.
///
/// Network: Stable Diffusion 1.5 Inpainting exported to ONNX by RanaLLC
/// (FP16 quantized). Components are downloaded once on first use into the
/// app support folder (none are bundled in the APK):
///
///   - `text_encoder.onnx`   CLIP text encoder → [1,77,768] embeddings
///   - `vae_encoder.onnx`    image → latent [1,4,64,64]
///   - `unet.onnx`           denoising UNet, in_channels=9 (inpainting)
///   - `vae_decoder.onnx`    latent → image [1,3,512,512]
///   - `vocab.json` + `merges.txt`   CLIP tokenizer (small, ~1 MB)
///
/// Source: https://huggingface.co/RanaLLC/stable-diffusion-v1-5-inpainting-onnx-fp16
/// Total download: ~2.7 GB (FP16). For Android this is large — use Wi-Fi and
/// expect a one-time download; the model then works offline.
///
/// Pipeline per fill (runs in a background isolate, UI stays free):
///   1. tokenize prompt → text embeddings (conditional + unconditional)
///   2. VAE-encode the masked image → latent
///   3. iterative UNet denoising with classifier-free guidance,
///      re-injecting the known (unmasked) latent each step
///   4. VAE-decode → composite into the original outside the mask
///
/// The result is *new* pixels inside the selection; outside is untouched.
const int _sdLatentSize = 64; // 512 / 8 (VAE downscale)
const int _sdImageSize = 512;

class StableDiffusionInpainter {
  // ---------- model locations (RanaLLC SD 1.5 Inpainting ONNX FP16 export) --
  static const _baseUrl =
      'https://huggingface.co/RanaLLC/stable-diffusion-v1-5-inpainting-onnx-fp16/'
      'resolve/main';
  static const _textEncoderUrl = '$_baseUrl/text_encoder/model.onnx';
  static const _vaeEncoderUrl = '$_baseUrl/vae_encoder/model.onnx';
  static const _unetUrl = '$_baseUrl/unet/model.onnx';
  static const _vaeDecoderUrl = '$_baseUrl/vae_decoder/model.onnx';
  static const _vocabUrl = '$_baseUrl/tokenizer/vocab.json';
  static const _mergesUrl = '$_baseUrl/tokenizer/merges.txt';

  static const _minModelBytes = 10 * 1024 * 1024;

  static final _textEncoderStore = ModelStore(
    url: _textEncoderUrl,
    fileName: 'sd_text_encoder.onnx',
    minBytes: _minModelBytes,
    approxMb: 330,
  );
  static final _vaeEncoderStore = ModelStore(
    url: _vaeEncoderUrl,
    fileName: 'sd_vae_encoder.onnx',
    minBytes: _minModelBytes,
    approxMb: 330,
  );
  static final _unetStore = ModelStore(
    url: _unetUrl,
    fileName: 'sd_unet.onnx',
    minBytes: _minModelBytes,
    approxMb: 2000, // use an INT8 quantized export (~1 GB) for Android
  );
  static final _vaeDecoderStore = ModelStore(
    url: _vaeDecoderUrl,
    fileName: 'sd_vae_decoder.onnx',
    minBytes: _minModelBytes,
    approxMb: 330,
  );
  static final _vocabStore = ModelStore(
    url: _vocabUrl,
    fileName: 'sd_vocab.json',
    minBytes: 1000,
    approxMb: 1,
  );
  static final _mergesStore = ModelStore(
    url: _mergesUrl,
    fileName: 'sd_merges.txt',
    minBytes: 1000,
    approxMb: 1,
  );

  static Future<bool> allDownloaded() async {
    return (await _textEncoderStore.downloaded()) &&
        (await _vaeEncoderStore.downloaded()) &&
        (await _unetStore.downloaded()) &&
        (await _vaeDecoderStore.downloaded()) &&
        (await _vocabStore.downloaded()) &&
        (await _mergesStore.downloaded());
  }

  OrtSession? _textEncoder;
  OrtSession? _vaeEncoder;
  OrtSession? _unet;
  OrtSession? _vaeDecoder;
  ClipTokenizer? _tokenizer;

  Future<bool>? _loading;
  static String? initError; // set by init() and download()
  int _gen = 0;
  int _running = 0;

  bool get ready =>
      _textEncoder != null &&
      _vaeEncoder != null &&
      _unet != null &&
      _vaeDecoder != null &&
      _tokenizer != null;

  /// Load all components (no download here — call [download] first).
  Future<bool> init() => _loading ??= _init();

  Future<bool> _init() async {
    try {
      if (!await allDownloaded()) {
        initError = 'SD model components not downloaded';
        _loading = null;
        return false;
      }
      final gen = _gen;
      final files = await Future.wait([
        _textEncoderStore.file(),
        _vaeEncoderStore.file(),
        _unetStore.file(),
        _vaeDecoderStore.file(),
        _vocabStore.file(),
        _mergesStore.file(),
      ]);
      final sessions = await Future.wait([
        openSessionInBackground(files[0].path, basic: true),
        openSessionInBackground(files[1].path, basic: true),
        openSessionInBackground(files[2].path, basic: true),
        openSessionInBackground(files[3].path, basic: true),
      ]);
      if (gen != _gen) {
        for (final s in sessions) s.release();
        return false;
      }
      _textEncoder = sessions[0];
      _vaeEncoder = sessions[1];
      _unet = sessions[2];
      _vaeDecoder = sessions[3];
      final vocabText = await files[4].readAsString();
      final mergesText = await files[5].readAsString();
      _tokenizer = ClipTokenizer(
        ClipTokenizer.loadVocab(vocabText),
        ClipTokenizer.loadMerges(mergesText),
      );
      initError = null;
      return true;
    } catch (e) {
      initError = '$e';
      _textEncoder = null;
      _vaeEncoder = null;
      _unet = null;
      _vaeDecoder = null;
      _tokenizer = null;
      _loading = null;
      return false;
    }
  }

  /// Download all components (shown to the user once, then works offline).
  /// [onProgress] gets 0..1 across all files.
  static Future<bool> download({void Function(double)? onProgress}) async {
    final stores = [
      _textEncoderStore,
      _vaeEncoderStore,
      _unetStore,
      _vaeDecoderStore,
      _vocabStore,
      _mergesStore,
    ];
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
      if (!ok) {
        final f = await store.file();
        initError =
            'Failed to download ${store.fileName} from '
            '${store.url} — check URL and network. File on disk: '
            '${f.existsSync()}, ${f.existsSync() ? f.lengthSync() : 0} bytes';
        return false;
      }
      done++;
      onProgress?.call(done / stores.length);
    }
    return true;
  }

  /// Generate new content inside [hole] of [src], guided by [prompt]
  /// (may be empty). Everything runs in a background isolate.
  Future<img.Image> fill(
    img.Image src,
    SelectionMask hole, {
    String prompt = '',
    double guidanceScale = 7.5,
    int steps = 20,
    void Function(double)? onProgress,
  }) async {
    final sText = _textEncoder!;
    final sVaeEnc = _vaeEncoder!;
    final sUnet = _unet!;
    final sVaeDec = _vaeDecoder!;
    final tok = _tokenizer!;
    _running++;
    try {
      return await sdFillInBackground(
        src,
        hole,
        textEncoderAddress: sText.address,
        vaeEncoderAddress: sVaeEnc.address,
        unetAddress: sUnet.address,
        vaeDecoderAddress: sVaeDec.address,
        tokenizer: tok,
        prompt: prompt,
        guidanceScale: guidanceScale,
        steps: steps,
        onProgress: onProgress,
      );
    } finally {
      _running--;
      if (_running == 0) {
        _retireSessions();
      }
    }
  }

  final List<OrtSession> _retired = [];

  void _retireSessions() {
    for (final r in _retired) r.release();
    _retired.clear();
  }

  void dispose() {
    _gen++;
    for (final s in [_textEncoder, _vaeEncoder, _unet, _vaeDecoder]) {
      if (s == null) continue;
      if (_running > 0)
        _retired.add(s);
      else
        s.release();
    }
    _textEncoder = null;
    _vaeEncoder = null;
    _unet = null;
    _vaeDecoder = null;
    _tokenizer = null;
    _loading = null;
  }
}

/// [fill] in a background isolate. Sessions are referenced by address; the
/// tokenizer object travels with the job (it is immutable after init).
Future<img.Image> sdFillInBackground(
  img.Image src,
  SelectionMask hole, {
  required int textEncoderAddress,
  required int vaeEncoderAddress,
  required int unetAddress,
  required int vaeDecoderAddress,
  required ClipTokenizer tokenizer,
  required String prompt,
  required double guidanceScale,
  required int steps,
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
      done.completeError(
        StateError(m is List ? '${m.first}' : 'the SD fill isolate stopped'),
      );
    }
  });
  try {
    await Isolate.spawn(
      _sdFillIsolate,
      (
        port: port.sendPort,
        rgba: Uint8List.fromList(src.getBytes(order: img.ChannelOrder.rgba)),
        hole: hole.alpha,
        w: w,
        h: h,
        textEncoder: textEncoderAddress,
        vaeEncoder: vaeEncoderAddress,
        unet: unetAddress,
        vaeDecoder: vaeDecoderAddress,
        tokenizer: tokenizer,
        prompt: prompt,
        guidanceScale: guidanceScale,
        steps: steps,
      ),
      onError: port.sendPort,
      onExit: port.sendPort,
      debugName: 'sd-inpaint',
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

typedef _SdJob = ({
  SendPort port,
  Uint8List rgba,
  Uint8List hole,
  int w,
  int h,
  int textEncoder,
  int vaeEncoder,
  int unet,
  int vaeDecoder,
  ClipTokenizer tokenizer,
  String prompt,
  double guidanceScale,
  int steps,
});

Future<void> _sdFillIsolate(_SdJob job) async {
  final textEncoder = OrtSession.fromAddress(job.textEncoder);
  final vaeEncoder = OrtSession.fromAddress(job.vaeEncoder);
  final unet = OrtSession.fromAddress(job.unet);
  final vaeDecoder = OrtSession.fromAddress(job.vaeDecoder);
  try {
    final out = await sdInpaint(
      img.Image.fromBytes(
        width: job.w,
        height: job.h,
        bytes: job.rgba.buffer,
        bytesOffset: job.rgba.offsetInBytes,
        numChannels: 4,
        order: img.ChannelOrder.rgba,
      ),
      SelectionMask(job.w, job.h, job.hole),
      textEncoder: textEncoder,
      vaeEncoder: vaeEncoder,
      unet: unet,
      vaeDecoder: vaeDecoder,
      tokenizer: job.tokenizer,
      prompt: job.prompt,
      guidanceScale: job.guidanceScale,
      steps: job.steps,
      onProgress: (v) => job.port.send(v),
    );
    job.port.send(TransferableTypedData.fromList([out]));
  } finally {
    textEncoder.release();
    vaeEncoder.release();
    unet.release();
    vaeDecoder.release();
  }
}

/// Core SD 1.5 inpainting pipeline. Returns RGBA bytes of size [w×h] with
/// new content inside [hole] and the original pixels outside it.
///
/// Uses multi-pass windowed processing: the mask is filled in overlapping
/// windows at 512×512 native resolution, each window is denoised with the
/// SD inpainting UNet, and results are blended with feathered boundaries.
/// Multiple passes progressively fill thick holes. This avoids the
/// rectangular artifacts that a single global pass produces.
Future<Uint8List> sdInpaint(
  img.Image src,
  SelectionMask hole, {
  required OrtSession textEncoder,
  required OrtSession vaeEncoder,
  required OrtSession unet,
  required OrtSession vaeDecoder,
  required ClipTokenizer tokenizer,
  required String prompt,
  required double guidanceScale,
  required int steps,
  void Function(double)? onProgress,
}) async {
  final w = src.width;
  final h = src.height;
  final rgba = src.getBytes(order: img.ChannelOrder.rgba);

  // 1. text embeddings (conditional + unconditional for classifier-free guidance)
  final condIds = tokenizer.encode(prompt);
  final uncondIds = tokenizer.encode('');
  final cond = _runTextEncoder(textEncoder, condIds); // [77*768] flat
  final uncond = _runTextEncoder(textEncoder, uncondIds);

  // 2. Prepare binary hole mask, dilated so the seam lands on known pixels
  final grow = math.max(3, (math.max(w, h) / 300).round());
  var todo = _dilate(_binary(hole.alpha), w, h, grow);
  final soft = _blurMask(todo, w, h, 3);
  if (!todo.any((v) => v != 0)) return Uint8List.fromList(rgba);

  // Work on a copy so we can paste filled windows back
  final out = Uint8List.fromList(rgba);

  final n = _sdLatentSize * _sdLatentSize; // 4096
  final timesteps = _timesteps(steps);
  final alphaProd = _alphaProd(timesteps);

  final started = DateTime.now();
  final budget = const Duration(seconds: 45);
  var totalPasses = 0;
  final maxPasses = 400;

  while (true) {
    final b = _bounds(todo, w, h);
    if (b == null) break;
    totalPasses++;
    if (totalPasses > maxPasses) break;

    // Time budget: if we're running out, stop and keep what we have
    if (totalPasses > 1) {
      final left = budget - DateTime.now().difference(started);
      if (left.inMilliseconds <= 0) break;
    }

    final (minX, minY, maxX, maxY) = b;
    // Window: native 512, centered on the first remaining hole pixel
    final cx = minX + (maxX - minX) ~/ 2;
    final cy = minY + (maxY - minY) ~/ 2;
    final ws = math.min(_sdImageSize, w);
    final hs = math.min(_sdImageSize, h);
    final x0 = (cx - ws ~/ 2).clamp(0, w - ws);
    final y0 = (cy - hs ~/ 2).clamp(0, h - hs);

    // Extract the window region from the current output
    final windowRgba = _extractWindow(out, w, h, x0, y0, ws, hs);
    final windowMask = _extractWindow(todo, w, h, x0, y0, ws, hs);

    // Run SD inpainting on this window
    final filled = await _inpaintWindow(
      windowRgba,
      windowMask,
      ws,
      hs,
      textEncoder: textEncoder,
      vaeEncoder: vaeEncoder,
      unet: unet,
      vaeDecoder: vaeDecoder,
      tokenizer: tokenizer,
      prompt: prompt,
      guidanceScale: guidanceScale,
      steps: steps,
      cond: cond,
      uncond: uncond,
      alphaProd: alphaProd,
      timesteps: timesteps,
    );

    // Paste the filled window back, only where the mask is active
    _pasteWindow(out, filled, w, x0, y0, ws, hs, windowMask);

    // Update todo mask: mark filled pixels as done
    for (var yy = 0; yy < hs; yy++) {
      for (var xx = 0; xx < ws; xx++) {
        final i = (y0 + yy) * w + x0 + xx;
        if (windowMask[yy * ws + xx] > 0) {
          todo[i] = 0;
        }
      }
    }

    final remaining = todo.where((v) => v != 0).length;
    final total = hole.alpha.where((v) => v != 0).length;
    onProgress?.call(total > 0 ? 1.0 - remaining / total : 1.0);
  }

  // Final composite: blended soft mask for smooth boundaries
  final result = Uint8List.fromList(rgba);
  for (var i = 0; i < w * h; i++) {
    final m = soft[i];
    if (m == 0) continue;
    final a = m / 255;
    for (var ch = 0; ch < 3; ch++) {
      result[i * 4 + ch] = (out[i * 4 + ch] * (1 - a) + rgba[i * 4 + ch] * a)
          .round()
          .clamp(0, 255);
    }
    result[i * 4 + 3] = 255;
  }
  onProgress?.call(1);
  return result;
}

/// Run one SD inpainting pass on a window [ws×hs], returning RGBA bytes
/// of the same size. The mask is resized to 512×512 for the model.
Future<Uint8List> _inpaintWindow(
  Uint8List rgba,
  Uint8List mask,
  int w,
  int h, {
  required OrtSession textEncoder,
  required OrtSession vaeEncoder,
  required OrtSession unet,
  required OrtSession vaeDecoder,
  required ClipTokenizer tokenizer,
  required String prompt,
  required double guidanceScale,
  required int steps,
  required Float32List cond,
  required Float32List uncond,
  required List<double> alphaProd,
  required List<double> timesteps,
}) async {
  // Resize to 512×512 for the model
  final masked512 = _resizeRgba(
    _maskedImage(rgba, mask, w, h),
    w,
    h,
    _sdImageSize,
    _sdImageSize,
  );
  final mask512 = _resizeMask(mask, w, h, _sdImageSize, _sdImageSize);
  final maskedLatent = _runVaeEncoder(vaeEncoder, masked512); // [4,64,64]
  final maskLatent = _maskToLatent(mask512); // [1,64,64]

  final n = _sdLatentSize * _sdLatentSize; // 4096
  var latent = Float32List(4 * n);
  _randomFill(latent);

  for (var step = 0; step < steps; step++) {
    final t = timesteps[step];
    final sqrtAlphaProd = math.sqrt(alphaProd[step]);
    final sqrtOneMinus = math.sqrt(1 - alphaProd[step]);

    // UNet input: concat([masked_latent(4ch), mask(1ch), latent(4ch)]) = 9ch
    // interleaved per pixel: [c0..c3, mask, c4..c7]
    final modelInput = Float32List(9 * n);
    for (var i = 0; i < n; i++) {
      for (var c = 0; c < 4; c++) {
        modelInput[i * 9 + c] = maskedLatent[i * 4 + c];
      }
      modelInput[i * 9 + 4] = maskLatent[i];
      for (var c = 0; c < 4; c++) {
        modelInput[i * 9 + 5 + c] = latent[i * 4 + c];
      }
    }

    final tTensor = Float32List.fromList([t]);
    final noiseCond = _runUnet(unet, modelInput, tTensor, cond);
    final noiseUncond = _runUnet(unet, modelInput, tTensor, uncond);

    // classifier-free guidance
    final noisePred = Float32List(4 * n);
    for (var i = 0; i < 4 * n; i++) {
      noisePred[i] =
          noiseUncond[i] + guidanceScale * (noiseCond[i] - noiseUncond[i]);
    }

    // simplified Euler scheduler step
    final a = alphaProd[step];
    final aPrev = step + 1 < steps ? alphaProd[step + 1] : 0.0;
    final newLatent = Float32List(4 * n);
    for (var i = 0; i < 4 * n; i++) {
      final x0 = (latent[i] - sqrtOneMinus * noisePred[i]) / sqrtAlphaProd;
      newLatent[i] =
          math.sqrt(aPrev) * x0 + math.sqrt(1 - aPrev) * noisePred[i];
    }

    // inpaint constraint: known (unmasked) area stays from the encoded image
    for (var i = 0; i < n; i++) {
      if (maskLatent[i] < 0.5) {
        for (var c = 0; c < 4; c++) {
          newLatent[i * 4 + c] = maskedLatent[i * 4 + c];
        }
      }
    }
    latent = newLatent;
  }

  // VAE-decode → RGB [3,512,512] as 0..255 flat bytes
  final decoded = _runVaeDecoder(vaeDecoder, latent);

  // Build RGBA from planar RGB
  final genRgba512 = Uint8List(_sdImageSize * _sdImageSize * 4);
  for (var i = 0; i < _sdImageSize * _sdImageSize; i++) {
    genRgba512[i * 4] = decoded[i].round().clamp(0, 255);
    genRgba512[i * 4 + 1] = decoded[_sdImageSize * _sdImageSize + i]
        .round()
        .clamp(0, 255);
    genRgba512[i * 4 + 2] = decoded[2 * _sdImageSize * _sdImageSize + i]
        .round()
        .clamp(0, 255);
    genRgba512[i * 4 + 3] = 255;
  }

  // Resize back to window size
  return _resizeRgba(genRgba512, _sdImageSize, _sdImageSize, w, h);
}

/// Extract a rectangular window [x0,y0,ws,hs] from [src] as RGBA bytes.
Uint8List _extractWindow(
  Uint8List src,
  int w,
  int h,
  int x0,
  int y0,
  int ws,
  int hs,
) {
  final out = Uint8List(ws * hs * 4);
  for (var y = 0; y < hs; y++) {
    final si = ((y0 + y) * w + x0) * 4;
    final di = y * ws * 4;
    for (var x = 0; x < ws; x++) {
      out[di + x * 4] = src[si + x * 4];
      out[di + x * 4 + 1] = src[si + x * 4 + 1];
      out[di + x * 4 + 2] = src[si + x * 4 + 2];
      out[di + x * 4 + 3] = src[si + x * 4 + 3];
    }
  }
  return out;
}

/// Paste [filled] (same size as window) back into [dst] at [x0,y0].
void _pasteWindow(
  Uint8List dst,
  Uint8List filled,
  int w,
  int x0,
  int y0,
  int ws,
  int hs,
  Uint8List windowMask,
) {
  for (var y = 0; y < hs; y++) {
    for (var x = 0; x < ws; x++) {
      final i = (y0 + y) * w + x0 + x;
      final j = y * ws + x;
      if (windowMask[j] == 0) continue;
      dst[i * 4] = filled[j * 4];
      dst[i * 4 + 1] = filled[j * 4 + 1];
      dst[i * 4 + 2] = filled[j * 4 + 2];
      dst[i * 4 + 3] = filled[j * 4 + 3];
    }
  }
}

// ---------------------------------------------------------------------------
// ONNX runners

/// CLIP text encoder: [1,77] int ids → [77*768] float embeddings (flat).
Float32List _runTextEncoder(OrtSession session, List<int> tokens) {
  final n = tokens.length;
  // CLIP text encoder expects int32 token ids (ONNX tensor type int32).
  final ti = OrtValueTensor.createTensorWithDataList(
    Int32List.fromList(tokens),
    [1, n],
  );
  final opts = OrtRunOptions();
  final inputs = {session.inputNames.first: ti};
  final outputs = session.run(opts, inputs);
  ti.release();
  opts.release();
  final flat = Float32List(77 * 768);
  var k = 0;
  void walk(Object? v) {
    if (v is List) {
      for (final e in v) walk(e);
    } else if (v is num && k < flat.length) {
      flat[k++] = v.toDouble();
    }
  }

  walk(outputs.first?.value);
  for (final o in outputs) o?.release();
  return flat;
}

/// UNet: [1,9,64,64] sample + timestep + text → [4,64,64] noise prediction.
Float32List _runUnet(
  OrtSession session,
  Float32List modelInput, // [9*4096] interleaved
  Float32List timestep, // [1]
  Float32List textEmbeddings, // [77*768]
) {
  final n = 64 * 64;
  final names = session.inputNames;
  final ti = OrtValueTensor.createTensorWithDataList(modelInput, [
    1,
    9,
    64,
    64,
  ]);
  final tt = OrtValueTensor.createTensorWithDataList(timestep, [1]);
  final te = OrtValueTensor.createTensorWithDataList(textEmbeddings, [
    1,
    77,
    768,
  ]);
  final opts = OrtRunOptions();
  final inputs = <String, OrtValue>{};
  for (final nm in names) {
    final lower = nm.toLowerCase();
    if (lower.contains('sample') || lower.contains('latent')) {
      inputs[nm] = ti;
    } else if (lower.contains('time') || lower.contains('timestep')) {
      inputs[nm] = tt;
    } else if (lower.contains('encoder') ||
        lower.contains('hidden') ||
        lower.contains('text') ||
        lower.contains('cond')) {
      inputs[nm] = te;
    } else {
      inputs[nm] = ti;
    }
  }
  final outputs = session.run(opts, inputs);
  ti.release();
  tt.release();
  te.release();
  opts.release();
  final flat = Float32List(4 * n);
  var k = 0;
  void walk(Object? v) {
    if (v is List) {
      for (final e in v) walk(e);
    } else if (v is num && k < flat.length) {
      flat[k++] = v.toDouble();
    }
  }

  walk(outputs.first?.value);
  for (final o in outputs) o?.release();
  return flat;
}

/// VAE encoder: [1,3,512,512] → [4,64,64] latent.
Float32List _runVaeEncoder(OrtSession session, Uint8List rgba512) {
  final n = 512 * 512;
  final input = Float32List(3 * n);
  for (var i = 0; i < n; i++) {
    input[i] = rgba512[i * 4] / 255.0;
    input[n + i] = rgba512[i * 4 + 1] / 255.0;
    input[2 * n + i] = rgba512[i * 4 + 2] / 255.0;
  }
  // normalise to [-1, 1]
  for (var i = 0; i < input.length; i++) {
    input[i] = input[i] * 2.0 - 1.0;
  }
  final ti = OrtValueTensor.createTensorWithDataList(input, [1, 3, 512, 512]);
  final opts = OrtRunOptions();
  final inputs = {session.inputNames.first: ti};
  final outputs = session.run(opts, inputs);
  ti.release();
  opts.release();
  final flat = Float32List(4 * 64 * 64);
  var k = 0;
  void walk(Object? v) {
    if (v is List) {
      for (final e in v) walk(e);
    } else if (v is num && k < flat.length) {
      flat[k++] = v.toDouble();
    }
  }

  walk(outputs.first?.value);
  for (final o in outputs) o?.release();
  return flat;
}

/// VAE decoder: [4,64,64] latent → RGB [3,512,512] as 0..255 flat bytes.
Float32List _runVaeDecoder(OrtSession session, Float32List latent) {
  final ti = OrtValueTensor.createTensorWithDataList(latent, [1, 4, 64, 64]);
  final opts = OrtRunOptions();
  final inputs = {session.inputNames.first: ti};
  final outputs = session.run(opts, inputs);
  ti.release();
  opts.release();
  final flat = Float32List(3 * 512 * 512);
  var k = 0;
  void walk(Object? v) {
    if (v is List) {
      for (final e in v) walk(e);
    } else if (v is num && k < flat.length) {
      flat[k++] = v.toDouble();
    }
  }

  walk(outputs.first?.value);
  for (final o in outputs) o?.release();
  final out = Float32List(flat.length);
  var maxV = 0.0;
  for (final v in flat) if (v > maxV) maxV = v;
  final scale = maxV <= 1.5 ? 255.0 : 1.0;
  for (var i = 0; i < flat.length; i++) {
    out[i] = (flat[i] * scale).clamp(0, 255);
  }
  return out;
}

// ---------------------------------------------------------------------------
// image helpers

Uint8List _maskedImage(Uint8List rgba, Uint8List holeAlpha, int w, int h) {
  final out = Uint8List.fromList(rgba);
  for (var i = 0; i < w * h; i++) {
    if (holeAlpha[i] > 0) {
      out[i * 4] = 0;
      out[i * 4 + 1] = 0;
      out[i * 4 + 2] = 0;
      out[i * 4 + 3] = 0;
    }
  }
  return out;
}

Uint8List _resizeRgba(Uint8List rgba, int sw, int sh, int dw, int dh) {
  final src = img.Image.fromBytes(
    width: sw,
    height: sh,
    bytes: Uint8List.fromList(rgba).buffer,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
  final resized = img.copyResize(
    src,
    width: dw,
    height: dh,
    interpolation: img.Interpolation.cubic,
  );
  return Uint8List.fromList(resized.getBytes(order: img.ChannelOrder.rgba));
}

Uint8List _resizeMask(Uint8List mask, int sw, int sh, int dw, int dh) {
  final src = img.Image.fromBytes(
    width: sw,
    height: sh,
    bytes: Uint8List.fromList(mask).buffer,
    numChannels: 1,
  );
  final resized = img.copyResize(
    src,
    width: dw,
    height: dh,
    interpolation: img.Interpolation.nearest,
  );
  return Uint8List.fromList(resized.getBytes());
}

Float32List _maskToLatent(Uint8List mask512) {
  final n = 64 * 64;
  final out = Float32List(n);
  for (var ty = 0; ty < 64; ty++) {
    for (var tx = 0; tx < 64; tx++) {
      var sum = 0;
      for (var dy = 0; dy < 8; dy++) {
        for (var dx = 0; dx < 8; dx++) {
          sum += mask512[(ty * 8 + dy) * 512 + tx * 8 + dx] > 0 ? 1 : 0;
        }
      }
      out[ty * 64 + tx] = sum / 64.0;
    }
  }
  return out;
}

void _randomFill(Float32List list) {
  final r = math.Random();
  for (var i = 0; i < list.length; i++) list[i] = r.nextDouble() * 2 - 1;
}

List<double> _timesteps(int steps) {
  return List.generate(steps, (i) => 1.0 - (i / (steps - 1)));
}

List<double> _alphaProd(List<double> timesteps) =>
    timesteps.map((t) => t * t).toList();

Uint8List _blurMask(Uint8List m, int w, int h, int r) {
  final out = Uint8List(m.length);
  final rad = r;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = y * w + x;
      if (m[i] != 0) {
        out[i] = 255;
        continue;
      }
      var s = 0, cnt = 0;
      for (var dy = -rad; dy <= rad; dy++) {
        final yy = y + dy;
        if (yy < 0 || yy >= h) continue;
        for (var dx = -rad; dx <= rad; dx++) {
          final xx = x + dx;
          if (xx < 0 || xx >= w) continue;
          final mi = yy * w + xx;
          if (m[mi] != 0) s++;
          cnt++;
        }
      }
      out[i] = cnt == 0 ? 0 : ((s / cnt) * 255).round();
    }
  }
  return out;
}

/// Binary threshold: alpha > 8 → 255, else 0.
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

/// Bounding box of non-zero pixels, or null if empty.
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
