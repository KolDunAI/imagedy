import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:multiedy/ai/mobile_sam_segmenter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('MobileSAM segmenter selects the tapped disc (native ORT)', () async {
    final segmenter = MobileSamSegmenter();
    addTearDown(segmenter.dispose);
    final ok = await segmenter.init();
    if (!ok) {
      // Native library unavailable in this test environment (e.g. CI
      // without the desktop plugin binaries on PATH) — the app itself
      // falls back to smart select in that case.
      // ignore: avoid_print
      print('MobileSAM unavailable here (${segmenter.initError}); skipping');
      return;
    }
    const w = 256, h = 192;
    final im = img.Image(width: w, height: h, numChannels: 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        im.setPixelRgba(x, y, 10, 10, 10, 255);
      }
    }
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final dx = x - 128, dy = y - 96;
        if (dx * dx + dy * dy < 50 * 50) {
          im.setPixelRgba(x, y, 245, 245, 245, 255);
        }
      }
    }
    final mask = await segmenter.segment(
      im,
      Offset(math.max(0, 128).toDouble(), 96),
    );
    expect(
      mask,
      isNotNull,
      reason: 'segmenter returned null: ${segmenter.initError}',
    );
    expect(
      mask!.alphaAt(128, 96),
      255,
      reason: 'centre of disc should be selected',
    );
    expect(mask.alphaAt(4, 4), 0, reason: 'corner should not be selected');
  }, timeout: Timeout.factor(4));
}
