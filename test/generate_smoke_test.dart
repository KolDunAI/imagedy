@Timeout(Duration(minutes: 40))
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:multiedy/ai/image_generator.dart';

/// Really generates pictures; skipped unless asked for, as it downloads the
/// model (about 1 GB, 2.5 GB for quality) into the app's folder. Needs the
/// native ONNX library on PATH, see CLAUDE.md. Settings come from the
/// environment: GENERATE_DIR (app support folder), GENERATE_MODEL,
/// GENERATE_PROMPT, GENERATE_OUT (PNG to write).
void main() {
  final env = Platform.environment;
  final dir = env['GENERATE_DIR'];

  test('generates a picture from a prompt', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => dir,
        );
    final model = GeneratorModel.values.byName(env['GENERATE_MODEL'] ?? 'fast');
    final watch = Stopwatch()..start();
    var shown = -1;
    expect(
      await model.download(
        onProgress: (v) {
          final tenth = (v * 10).floor();
          if (tenth != shown) printOnFailure('download ${shown = tenth}0%');
        },
      ),
      isTrue,
    );
    stdout.writeln('files ready after ${watch.elapsed}');
    watch.reset();
    final (w, h) = model.sizeFor(1024, 1024);
    final out = await generateImage(
      model,
      env['GENERATE_PROMPT'] ?? 'a red fox in a snowy forest, photo',
      seed: 1,
      width: w,
      height: h,
      onProgress: (v) =>
          stdout.writeln('${(v * 100).round()}% ${watch.elapsed}'),
    );
    stdout.writeln('generated ${out.width}x${out.height} in ${watch.elapsed}');
    final path = env['GENERATE_OUT'];
    if (path != null) File(path).writeAsBytesSync(img.encodePng(out));
    // neither flat nor noise around one level
    final levels = {for (final p in out) p.r.toInt() ~/ 16};
    expect(levels.length, greaterThan(8));
  }, skip: dir == null ? 'set GENERATE_DIR to run' : false);
}
