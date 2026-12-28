import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:multiedy/ai/clip_tokenizer.dart';
import 'package:multiedy/ai/image_generator.dart';
import 'package:multiedy/engine/background.dart';
import 'package:multiedy/engine/paint_ops.dart' show pixelAt;
import 'package:multiedy/engine/selection.dart';

void main() {
  group('CLIP tokenizer', () {
    final t = ClipTokenizer.parse(
      jsonEncode({
        'c': 1,
        'a': 2,
        't</w>': 3,
        'ca': 4,
        'cat</w>': 5,
        '!</w>': 6,
        '2</w>': 7,
        'Ð¶</w>': 8,
      }),
      '#version: 0.2\nc a\nca t</w>\nÐ ¶</w>\n',
    );

    test('merges letters, splits digits and punctuation, ignores case', () {
      final ids = t.encode('  Cat 22!\nж');
      expect(ids.length, 77);
      expect(ids.take(8), [49406, 5, 7, 7, 6, 8, 49407, 49407]);
      expect(ids.last, 49407);
    });

    test('pads as asked and cuts a long prompt', () {
      expect(t.encode('cat', pad: 0).skip(1).take(3), [5, 49407, 0]);
      final long = t.encode('cat ' * 200);
      expect(long.length, 77);
      expect(long[75], 5);
      expect(long[76], 49407);
    });
  });

  test('denoising finds the latent when the noise is predicted', () {
    // A perfect network: knows the clean latent and returns the noise.
    final clean = Float32List.fromList([0.5, -1, 2, 0]);
    final start = noise(7, 4);
    final asked = <int>[];
    for (final steps in [1, 4]) {
      final out = denoise(start, steps, (x, t) {
        asked.add(t);
        // the input is (clean + noise·σ) / √(σ²+1), solve for σ
        final s = {999: 14.6146, 749: 4.0817, 499: 1.6129, 249: 0.6932}[t]!;
        return Float32List.fromList([
          for (var i = 0; i < x.length; i++)
            (x[i] * math.sqrt(s * s + 1) - clean[i]) / s,
        ]);
      });
      for (var i = 0; i < 4; i++) {
        expect(out[i], closeTo(clean[i], 0.02), reason: '$steps steps');
      }
    }
    expect(asked, [999, 999, 749, 499, 249]);
  });

  test('noise repeats for a seed and is normally distributed', () {
    final a = noise(3, 20000);
    expect(a, noise(3, 20000));
    expect(a, isNot(noise(4, 20000)));
    final mean = a.reduce((x, y) => x + y) / a.length;
    final power = a.fold(0.0, (s, v) => s + v * v) / a.length;
    expect(mean, closeTo(0, 0.03));
    expect(power, closeTo(1, 0.05));
  });

  test('sizes follow the area only where the model can', () {
    expect(GeneratorModel.fast.sizeFor(1000, 500), (512, 512));
    expect(GeneratorModel.quality.sizeFor(1080, 1920), (384, 704));
    expect(GeneratorModel.quality.sizeFor(5000, 100), (704, 384));
  });

  test('planes become RGB pixels', () {
    final image = planesToImage(
      Float32List.fromList([1, -1, 0, -3, -1, 5]),
      2,
      1,
    );
    expect(pixelAt(image, 0, 0), (r: 255, g: 128, b: 0, a: 255));
    expect(pixelAt(image, 1, 0), (r: 0, g: 0, b: 255, a: 255));
  });

  test('a picture takes the shape of the selection', () {
    final red = img.Image(width: 8, height: 8, numChannels: 4);
    img.fill(red, color: img.ColorRgba8(255, 0, 0, 255));
    final out = pictureInSelection(
      red,
      SelectionMask.rectangle(40, 30, const Rect.fromLTWH(10, 5, 20, 10)),
    );
    expect((out.width, out.height), (40, 30));
    expect(pixelAt(out, 20, 10), (r: 255, g: 0, b: 0, a: 255));
    expect(pixelAt(out, 5, 10).a, 0);
    expect(pixelAt(out, 20, 20).a, 0);
  });

  test('a failed download ends and can be tried again', () async {
    TestWidgetsFlutterBinding.ensureInitialized(); // answers HTTP 400
    final tmp = Directory.systemTemp.createTempSync('medy_gen');
    addTearDown(() => tmp.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => tmp.path,
        );
    for (var i = 0; i < 2; i++) {
      final run = GeneratorModel.fast.download();
      expect(GeneratorModel.fast.downloading, isTrue);
      expect(await run.timeout(const Duration(seconds: 5)), isFalse);
      expect(GeneratorModel.fast.downloading, isFalse);
    }
  });
}
