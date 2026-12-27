import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:multiedy/ai/lama_inpainter.dart';
import 'package:multiedy/engine/paint_ops.dart' show pixelAt, setPx;
import 'package:multiedy/engine/selection.dart';
import 'package:multiedy/model/document.dart';
import 'package:multiedy/state/editor_controller.dart';
import 'package:multiedy/ui/ai_fill_overlay.dart';

/// A 64×64 grey layer with the square 20..40 selected; the "network"
/// answers blue when [gate] is completed.
(EditorController, Completer<void>) _setup() {
  final c = EditorController();
  c.setDocument(PhotoDocument.blank(64, 64));
  img.fill(c.activeLayer!.image, color: img.ColorRgba8(90, 90, 90, 255));
  c.activeLayer!.version++;
  c.setSelection(
    SelectionMask.rectangle(64, 64, const Rect.fromLTWH(20, 20, 20, 20)),
  );
  final gate = Completer<void>();
  c.inpaintPassOverride = (rgba, hole) async {
    await gate.future;
    final out = Uint8List.fromList(rgba);
    for (var i = 0; i < hole.length; i++) {
      out.setAll(i * 4, const [0, 0, 250, 255]);
    }
    return out;
  };
  return (c, gate);
}

void main() {
  test('painting and deselecting during the fill are kept', () async {
    final (c, gate) = _setup();
    final done = c.aiFillSelection();
    expect(c.fillBusy, isTrue);
    expect(c.fillArea!.alphaAt(30, 30), 255);
    c.clearSelection();
    c.pushHistory();
    setPx(c.activeLayer!.image, 25, 25, (r: 255, g: 0, b: 0, a: 255)); // inside
    setPx(c.activeLayer!.image, 5, 5, (r: 0, g: 255, b: 0, a: 255)); // outside
    c.activeLayer!.version++;
    c.revision++;
    gate.complete();
    expect(await done, isTrue);
    final l = c.activeLayer!;
    expect(pixelAt(l.image, 30, 30).b, greaterThan(200));
    expect(pixelAt(l.image, 25, 25).r, 255);
    expect(pixelAt(l.image, 5, 5).g, 255);
    expect(pixelAt(l.image, 50, 50).b, 90);
    expect(c.fillArea, isNull);
    // the fill is one undo step, the painting another
    c.undo();
    expect(pixelAt(c.activeLayer!.image, 30, 30).b, 90);
    expect(pixelAt(c.activeLayer!.image, 25, 25).r, 255);
    c.undo();
    expect(pixelAt(c.activeLayer!.image, 25, 25).r, 90);
  });

  test('the fill follows its layer moved meanwhile (fractional too)', () async {
    final (c, gate) = _setup();
    final done = c.aiFillSelection();
    c.clearSelection();
    for (final by in const [Offset(10, 0), Offset(0.5, 4.3)]) {
      expect(c.beginTransform(const Offset(30, 30)), isTrue);
      c.setTransformQuad([for (final p in c.transformQuad) p + by]);
      // the animation follows the drag before it is committed
      expect(c.fillAreaMatrix![2], greaterThanOrEqualTo(10 - 1e-6));
      c.commitTransform();
    }
    expect(c.fillAreaMatrix![2], closeTo(10.5, 1e-6));
    expect(c.fillAreaMatrix![5], closeTo(4.3, 1e-6));
    gate.complete();
    expect(await done, isTrue);
    final im = c.activeLayer!.image;
    expect(pixelAt(im, 40, 34).b, greaterThan(200));
    expect(pixelAt(im, 32, 26).b, greaterThan(200));
    expect(pixelAt(im, 25, 26).b, closeTo(90, 2));
  });

  test('a fill that ends during a drag waits for the drag', () async {
    final (c, gate) = _setup();
    final done = c.aiFillSelection();
    c.clearSelection();
    expect(c.beginTransform(const Offset(30, 30)), isTrue);
    c.setTransformQuad([
      for (final p in c.transformQuad) p + const Offset(12, 0),
    ]);
    gate.complete();
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(c.fillBusy, isTrue);
    c.commitTransform();
    expect(await done, isTrue);
    expect(pixelAt(c.activeLayer!.image, 42, 30).b, greaterThan(200));
    expect(pixelAt(c.activeLayer!.image, 24, 30).b, 90);
  });

  test('undone past its start: dropped with a note; crop waits', () async {
    final (c, gate) = _setup();
    final sel = c.selection!.clone();
    c.clearSelection();
    c.beginTransform(const Offset(30, 30));
    c.setTransformQuad([
      for (final p in c.transformQuad) p + const Offset(5, 0),
    ]);
    c.commitTransform();
    c.setSelection(sel);
    final done = c.aiFillSelection();
    c.setTool(ToolType.crop);
    c.setCropRect(const Rect.fromLTWH(0, 0, 32, 32));
    await c.applyCrop();
    expect(c.doc.width, 64);
    c.undo(); // the selection
    c.undo(); // the move made before the fill
    expect(c.fillAreaMatrix, isNull);
    gate.complete();
    expect(await done, isFalse);
    expect(c.fillNote, isNotNull);
    expect(pixelAt(c.activeLayer!.image, 30, 30).b, 90);
  });

  test('closing the editor during a fill is safe', () async {
    final (c, gate) = _setup();
    final done = c.aiFillSelection();
    c.dispose();
    gate.complete();
    expect(await done, isFalse);
  });

  test('the fill runs in a background isolate', () async {
    final src = img.Image(width: 32, height: 32, numChannels: 4);
    img.fill(src, color: img.ColorRgba8(200, 40, 40, 255));
    setPx(src, 14, 14, (r: 0, g: 0, b: 0, a: 255));
    final out = await fillInBackground(
      src,
      SelectionMask.rectangle(32, 32, const Rect.fromLTWH(10, 10, 8, 8)),
    );
    expect(pixelAt(out, 14, 14).r, closeTo(200, 6));
    expect(pixelAt(out, 0, 0).r, 200);
  });

  testWidgets('the overlay animates and lets touches through', (t) async {
    late EditorController c;
    late Completer<void> gate;
    late Future<bool> done;
    var taps = 0;
    (c, gate) = _setup();
    done = c.aiFillSelection();
    await t.pumpWidget(
      MaterialApp(
        home: Stack(
          children: [
            Positioned.fill(
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: (_) => taps++,
              ),
            ),
            Positioned.fill(
              child: AiFillOverlay(controller: c, color: Colors.blue),
            ),
          ],
        ),
      ),
    );
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await t.pump(const Duration(milliseconds: 100));
    expect(t.hasRunningAnimations, isTrue);
    c.viewOffset += const Offset(10, 10);
    c.pingView();
    await t.pump(const Duration(milliseconds: 100));
    expect(t.takeException(), isNull);
    await t.tapAt(const Offset(50, 50));
    expect(taps, 1);
    await t.pumpWidget(const SizedBox());
    gate.complete();
    await t.runAsync(() => done);
  });
}
