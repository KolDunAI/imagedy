import 'dart:io';

/// Puts the AI models, which are not in git, into assets/models.
///
///   dart run tool/setup_models.dart                  download them
///   dart run tool/setup_models.dart --placeholders   empty files instead
///
/// The build needs every asset listed in pubspec.yaml to exist. Empty files
/// are enough for `flutter analyze` and `flutter test`; the app
/// then runs on its built-in fallbacks (AI fill and Refine edges can still
/// download their models).
/// A real model that is already there is never touched.
const _models = [
  (
    name: 'mobile_sam_image_encoder.onnx',
    url:
        'https://huggingface.co/Acly/MobileSAM/'
        'resolve/main/mobile_sam_image_encoder.onnx',
    bytes: 28157093,
  ),
  (
    name: 'sam_mask_decoder_single.onnx',
    url:
        'https://huggingface.co/Acly/MobileSAM/'
        'resolve/main/sam_mask_decoder_single.onnx',
    bytes: 16501323,
  ),
  (
    name: 'lama_fp32.onnx',
    url: 'https://huggingface.co/Carve/LaMa-ONNX/resolve/main/lama_fp32.onnx',
    bytes: 208044816,
  ),
  (
    name: 'vitmatte_small_composition_1k.onnx',
    url:
        'https://huggingface.co/Xenova/vitmatte-small-composition-1k/'
        'resolve/main/onnx/model.onnx',
    bytes: 103885865,
  ),
];

Future<void> main(List<String> args) async {
  final placeholders = args.contains('--placeholders');
  final dir = Directory.fromUri(Platform.script.resolve('../assets/models/'));
  dir.createSync(recursive: true);
  for (final m in _models) {
    final file = File('${dir.path}${m.name}');
    if (file.existsSync() && file.lengthSync() > 0) {
      stdout.writeln('${m.name}: already here');
    } else if (placeholders) {
      file.writeAsBytesSync(const []);
      stdout.writeln('${m.name}: empty placeholder');
    } else {
      stdout.writeln('${m.name}: downloading ${m.bytes ~/ 1000000} MB');
      try {
        await _download(Uri.parse(m.url), file, m.bytes);
      } catch (e) {
        stderr.writeln('${m.name}: $e');
        stderr.writeln('To work without the models, pass --placeholders.');
        exitCode = 1;
      }
    }
  }
}

/// Loads [url] through `target.part`. A broken or stalled connection goes on
/// from the same byte, also in the next run of this script; five attempts in a
/// row without new data end the download.
Future<void> _download(Uri url, File target, int bytes) async {
  final part = File('${target.path}.part');
  var failures = 0;
  while (true) {
    final from = part.existsSync() ? part.lengthSync() : 0;
    if (from == bytes) break;
    if (from > bytes) {
      part.deleteSync();
      throw HttpException('got $from bytes, expected $bytes', uri: url);
    }
    try {
      await _fetch(url, part, from);
    } catch (e) {
      final got = part.existsSync() ? part.lengthSync() : 0;
      failures = got > from ? 0 : failures + 1;
      if (failures >= 5) rethrow;
      stdout.writeln('  interrupted at ${got ~/ 1000000} MB, going on');
      await Future<void>.delayed(Duration(seconds: 1 + failures * 2));
    }
  }
  if (target.existsSync()) target.deleteSync(); // an empty placeholder
  part.renameSync(target.path);
}

Future<void> _fetch(Uri url, File part, int from) async {
  const stall = Duration(seconds: 30);
  final client = HttpClient()..connectionTimeout = stall;
  IOSink? sink;
  try {
    final request = await client.getUrl(url);
    if (from > 0) request.headers.set(HttpHeaders.rangeHeader, 'bytes=$from-');
    final response = await request.close().timeout(stall);
    final resumed = response.statusCode == HttpStatus.partialContent;
    if (!resumed && response.statusCode != HttpStatus.ok) {
      throw HttpException('HTTP ${response.statusCode}', uri: url);
    }
    sink = part.openWrite(mode: resumed ? FileMode.append : FileMode.write);
    await sink.addStream(response.timeout(stall));
  } finally {
    // Windows cannot rename or delete a file that is still open.
    try {
      await sink?.close();
    } catch (_) {}
    client.close(force: true);
  }
}
