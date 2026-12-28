import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:image/image.dart' as img;
import 'package:onnxruntime_v2/onnxruntime_v2.dart';

import 'clip_tokenizer.dart';
import 'model_store.dart';

/// A text-to-image model that runs on the device. Both are distilled Stable
/// Diffusion networks: one or a few steps, no negative prompt. The files are
/// downloaded once, on request, and pinned to a revision.
enum GeneratorModel {
  /// SDXS-512 DreamShaper (OpenRAIL++): one step, light enough for a phone.
  fast(
    label: 'Fast',
    repo:
        'blinkfy/CVClass-SDXS-ONNX/resolve/'
        '1fd4b780fb0ead12bbf73f60b90ab2f5d03b53a5',
    variant: 'model.fp16.onnx',
    unetBytes: 689988794,
    textBytes: 246280550,
    decoderBytes: 2468157,
    embedding: 768,
    pad: ClipTokenizer.end,
    latentScale: 1,
    steps: 1,
    freeSize: false,
    scalarTime: false,
  ),

  /// SD-Turbo (Stability AI Community License): several steps, other shapes
  /// than a square. Needs about 9 GB of free memory.
  quality(
    label: 'Quality',
    repo:
        'v6t2b9/local-image-generator-models/resolve/'
        'a57eca59951f40cf1dbf92a93ffbb83be4c8cc89/sd-turbo',
    variant: 'model.onnx',
    unetBytes: 1733131719,
    textBytes: 681342985,
    decoderBytes: 99126105,
    embedding: 1024,
    pad: 0,
    latentScale: 0.18215,
    steps: 4,
    freeSize: true,
    scalarTime: true,
  );

  const GeneratorModel({
    required this.label,
    required this.repo,
    required this.variant,
    required this.unetBytes,
    required this.textBytes,
    required this.decoderBytes,
    required this.embedding,
    required this.pad,
    required this.latentScale,
    required this.steps,
    required this.freeSize,
    required this.scalarTime,
  });

  final String label, repo, variant;
  final int unetBytes, textBytes, decoderBytes;

  /// Width of the text embedding.
  final int embedding;

  /// Token after the end of the prompt.
  final int pad;
  final double latentScale;
  final int steps;

  /// Takes other sizes than 512×512.
  final bool freeSize;

  /// The network wants the timestep without a dimension.
  final bool scalarTime;

  ModelStore _store(String path, String file, int bytes) => ModelStore(
    url: 'https://huggingface.co/$repo/$path',
    fileName: 'generate_${name}_$file',
    minBytes: bytes,
    approxMb: (bytes / 1e6).ceil(),
  );

  ModelStore get _text =>
      _store('text_encoder/$variant', 'text.onnx', textBytes);
  ModelStore get _unet => _store('unet/$variant', 'unet.onnx', unetBytes);
  ModelStore get _decoder =>
      _store('vae_decoder/$variant', 'decoder.onnx', decoderBytes);
  ModelStore get _vocab =>
      _store('tokenizer/vocab.json', 'vocab.json', 1059962);
  ModelStore get _merges =>
      _store('tokenizer/merges.txt', 'merges.txt', 524619);

  List<ModelStore> get _stores => [_vocab, _merges, _decoder, _text, _unet];

  int get megabytes => _stores.fold(0, (sum, s) => sum + s.approxMb);

  Future<bool> downloaded() async {
    for (final s in _stores) {
      if (!await s.downloaded()) return false;
    }
    return true;
  }

  static final _downloads = <GeneratorModel, Future<bool>>{};
  static final _progress = {
    for (final m in values) m: ValueNotifier<double>(0),
  };

  /// 0..1 while [download] runs.
  ValueListenable<double> get downloadProgress => _progress[this]!;

  bool get downloading => _downloads.containsKey(this);

  /// Goes on in the background when the caller stops waiting; a second call
  /// joins the one that runs. What is already there is kept, so another try
  /// after a failure loads only the rest.
  Future<bool> download() =>
      _downloads[this] ??= _download((v) => _progress[this]!.value = v)
          .whenComplete(() {
            // No arrow: remove() returns this very future, which would wait for
            // itself.
            _downloads.remove(this);
          });

  Future<bool> _download(void Function(double) onProgress) async {
    final total = _stores.fold(0, (sum, s) => sum + s.minBytes);
    var done = 0;
    for (final s in _stores) {
      final ok = await s.download(
        onProgress: (v) => onProgress((done + v * s.minBytes) / total),
      );
      if (!ok) return false;
      done += s.minBytes;
    }
    onProgress(1);
    return true;
  }

  /// Size to generate for an area of [w]×[h]: the same shape as far as the
  /// model allows, about 512×512 pixels in all.
  (int, int) sizeFor(int w, int h) {
    if (!freeSize) return (512, 512);
    final stretch = math.sqrt((w / h).clamp(0.5, 2.0));
    int side(double v) => (v / 64).round() * 64;
    return (side(512 * stretch), side(512 / stretch));
  }
}

/// Makes a picture for [prompt] (English). The same [seed] gives the same
/// picture. Runs in an isolate; the networks are loaded one after another and
/// released, so only the largest has to fit in memory.
Future<img.Image> generateImage(
  GeneratorModel model,
  String prompt, {
  required int seed,
  required int width,
  required int height,
  int? steps,
  void Function(double)? onProgress,
}) async {
  final files = (
    vocab: (await model._vocab.file()).path,
    merges: (await model._merges.file()).path,
    text: (await model._text.file()).path,
    unet: (await model._unet.file()).path,
    decoder: (await model._decoder.file()).path,
  );
  final port = ReceivePort();
  final listening = port.listen((v) => onProgress?.call(v as double));
  try {
    return await _inIsolate(
      port.sendPort,
      model,
      files,
      prompt,
      seed,
      width,
      height,
      steps ?? model.steps,
    );
  } finally {
    await listening.cancel();
    port.close();
  }
}

typedef _Files = ({
  String vocab,
  String merges,
  String text,
  String unet,
  String decoder,
});

// Its own function: the closure must not capture the callback of the caller.
Future<img.Image> _inIsolate(
  SendPort progress,
  GeneratorModel model,
  _Files files,
  String prompt,
  int seed,
  int width,
  int height,
  int steps,
) => Isolate.run(() async {
  final ids = ClipTokenizer.parse(
    File(files.vocab).readAsStringSync(),
    File(files.merges).readAsStringSync(),
  ).encode(prompt, pad: model.pad);
  final threads = (Platform.numberOfProcessors ~/ 2).clamp(2, 8);

  // The release has to be awaited: it is asynchronous, and the isolate would
  // end before it, leaving gigabytes in memory.
  Future<T> load<T>(String path, T Function(OrtSession) use) async {
    final session = openSession(path, threads: threads);
    try {
      return use(session);
    } finally {
      await session.release();
    }
  }

  final text = await load(
    files.text,
    (s) => _run(
      s,
      {
        'input_ids': (Int64List.fromList(ids), [1, ClipTokenizer.length]),
      },
      'last_hidden_state',
      ClipTokenizer.length * model.embedding,
    ),
  );
  progress.send(0.15);
  final w = width ~/ 8, h = height ~/ 8;
  final latent = await load(files.unet, (s) {
    progress.send(0.3);
    return denoise(
      noise(seed, 4 * w * h),
      steps,
      (x, t) => _run(
        s,
        {
          'sample': (x, [1, 4, h, w]),
          'timestep': (
            Float32List.fromList([t.toDouble()]),
            model.scalarTime ? [] : [1],
          ),
          'encoder_hidden_states': (
            text,
            [1, ClipTokenizer.length, model.embedding],
          ),
        },
        'out_sample',
        x.length,
      ),
      onStep: (i) => progress.send(0.3 + 0.55 * i / steps),
    );
  });
  for (var i = 0; i < latent.length; i++) {
    latent[i] /= model.latentScale;
  }
  final pixels = await load(
    files.decoder,
    (s) => _run(
      s,
      {
        'latent_sample': (latent, [1, 4, h, w]),
      },
      'sample',
      3 * width * height,
    ),
  );
  progress.send(1.0);
  return planesToImage(pixels, width, height);
});

Float32List _run(
  OrtSession session,
  Map<String, (List<num>, List<int>)> inputs,
  String output,
  int size,
) {
  final options = OrtRunOptions();
  final tensors = {
    for (final MapEntry(:key, value: (data, shape)) in inputs.entries)
      key: OrtValueTensor.createTensorWithDataList(data, shape),
  };
  List<OrtValue?> results = const [];
  try {
    results = session.run(options, tensors, [output]);
    final out = Float32List(size);
    var i = 0;
    void copy(Object? v) {
      if (v is List) {
        v.forEach(copy);
      } else {
        out[i++] = (v! as num).toDouble();
      }
    }

    copy(results.first?.value);
    if (i != size) throw StateError('Unexpected size of $output: $i');
    return out;
  } finally {
    for (final r in results) {
      r?.release();
    }
    for (final t in tensors.values) {
      t.release();
    }
    options.release();
  }
}

/// Gaussian noise that depends only on [seed].
Float32List noise(int seed, int length) {
  final random = math.Random(seed);
  final out = Float32List(length);
  for (var i = 0; i < length; i++) {
    final r = math.sqrt(-2 * math.log(1 - random.nextDouble()));
    out[i] = r * math.cos(2 * math.pi * random.nextDouble());
  }
  return out;
}

/// Euler steps from [start] (plain noise) to a clean latent, with "trailing"
/// timesteps as the distilled models were trained. [predict] returns the
/// noise in a latent at a timestep (999..0).
Float32List denoise(
  Float32List start,
  int steps,
  Float32List Function(Float32List latent, int timestep) predict, {
  void Function(int done)? onStep,
}) {
  final times = [
    for (var i = 0; i < steps; i++) (1000 - i * 1000 / steps).round() - 1,
  ];
  final sigmas = [for (final t in times) _sigmas[t], 0.0];
  final x = Float32List(start.length);
  for (var i = 0; i < x.length; i++) {
    x[i] = start[i] * sigmas.first;
  }
  for (var s = 0; s < steps; s++) {
    final scale = 1 / math.sqrt(sigmas[s] * sigmas[s] + 1);
    final input = Float32List(x.length);
    for (var i = 0; i < x.length; i++) {
      input[i] = x[i] * scale;
    }
    final eps = predict(input, times[s]);
    final step = sigmas[s + 1] - sigmas[s];
    for (var i = 0; i < x.length; i++) {
      x[i] += eps[i] * step;
    }
    onStep?.call(s + 1);
  }
  return x;
}

/// Noise level of each of the 1000 training steps of Stable Diffusion.
final List<double> _sigmas = () {
  final from = math.sqrt(0.00085), to = math.sqrt(0.012);
  var kept = 1.0;
  return [
    for (var t = 0; t < 1000; t++)
      () {
        final beta = math.pow(from + (to - from) * t / 999, 2);
        kept *= 1 - beta;
        return math.sqrt((1 - kept) / kept);
      }(),
  ];
}();

/// Planar RGB in −1..1 to a picture.
img.Image planesToImage(Float32List planes, int width, int height) {
  final n = width * height;
  final out = Uint8List(n * 4);
  for (var i = 0; i < n; i++) {
    for (var ch = 0; ch < 3; ch++) {
      out[i * 4 + ch] = ((planes[ch * n + i] + 1) * 127.5).round().clamp(
        0,
        255,
      );
    }
    out[i * 4 + 3] = 255;
  }
  return img.Image.fromBytes(
    width: width,
    height: height,
    bytes: out.buffer,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
}
