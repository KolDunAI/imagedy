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

Future<void> _download(Uri url, File target, int bytes) async {
  final part = File('${target.path}.part');
  final client = HttpClient();
  try {
    final response = await (await client.getUrl(url)).close();
    if (response.statusCode != 200) {
      throw HttpException('HTTP ${response.statusCode}', uri: url);
    }
    await response.pipe(part.openWrite());
    if (part.lengthSync() != bytes) {
      throw HttpException('got ${part.lengthSync()} bytes, expected $bytes');
    }
    part.renameSync(target.path);
  } finally {
    client.close(force: true);
    if (part.existsSync()) part.deleteSync();
  }
}
