import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:multiedy/ui/checkerboard.dart';

void main() {
  testWidgets('one call draws the same cells as a rectangle each', (t) async {
    const light = ui.Color(0xFFC7CDD6), dark = ui.Color(0xFFAEB6C2);
    await t.runAsync(() async {
      final rec = ui.PictureRecorder();
      paintCheckerboard(
        ui.Canvas(rec),
        const ui.Rect.fromLTWH(3, 2, 40, 24),
        cell: 8,
        light: light,
        dark: dark,
      );
      final image = await rec.endRecording().toImage(46, 28);
      final data = (await image.toByteData())!;
      for (var y = 0; y < 28; y++) {
        for (var x = 0; x < 46; x++) {
          final dx = x - 3, dy = y - 2;
          final inside = dx >= 0 && dy >= 0 && dx < 40 && dy < 24;
          final c = (dx ~/ 8 + dy ~/ 8).isEven ? light : dark;
          final argb = c.toARGB32();
          expect(
            data.getUint32((y * 46 + x) * 4),
            inside ? ((argb << 8) | 0xFF) & 0xFFFFFFFF : 0,
            reason: '$x, $y',
          );
        }
      }
    });
  });
}
