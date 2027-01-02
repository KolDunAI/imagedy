import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:multiedy/engine/adjust_plan.dart';
import 'package:multiedy/engine/blend.dart';
import 'package:multiedy/engine/color_grade.dart';
import 'package:multiedy/engine/compositor.dart';
import 'package:multiedy/engine/parallel.dart';
import 'package:multiedy/model/document.dart';
import 'package:multiedy/state/editor_controller.dart';
import 'package:multiedy/ui/adjustment_gpu.dart';
import 'package:multiedy/ui/composite_feed.dart';

/// Smooth colours with some noise; [alpha] null = a soft transparent edge.
img.Image _photo(int w, int h, int seed, {int? alpha = 255}) {
  final rnd = math.Random(seed);
  final b = Uint8List(w * h * 4);
  for (var y = 0, o = 0; y < h; y++) {
    for (var x = 0; x < w; x++, o += 4) {
      int v(double f) => (128 + 120 * math.sin(f + seed) + rnd.nextInt(8))
          .round()
          .clamp(0, 255);
      b[o] = v(x / w * 6);
      b[o + 1] = v(y / h * 5);
      b[o + 2] = v((x + y) / w * 4);
      b[o + 3] = alpha ?? (x * 255 ~/ w);
    }
  }
  return imageFromRgba(w, h, b);
}

PhotoLayer _raster(String id, int w, int h, int seed, {int? alpha = 255}) =>
    PhotoLayer(
      id: id,
      name: id,
      image: _photo(w, h, seed, alpha: alpha),
    );

PhotoLayer _adjust(String id) {
  final l = PhotoLayer.adjustmentLayer()..id = id;
  l.adjustment!
    ..tone.shadows = 0.5
    ..tone.contrast = 0.2
    ..levels.gamma = 1.2
    ..colors[ColorBand.blue].saturation = 1.6
    ..colors[ColorBand.orange].hue = 20
    ..grading[ToneRange.highlights].hue = 45
    ..grading[ToneRange.highlights].saturation = 0.4;
  return l;
}

img.Image _mask(int w, int h) {
  final m = img.Image(width: w, height: h, numChannels: 4);
  for (final p in m) {
    final v = p.y * 255 ~/ h;
    p.setRgba(v, v, v, 255);
  }
  return m;
}

/// Mean and largest difference of two pictures, in levels.
(double, int) _difference(Uint8List a, Uint8List b) {
  expect(a.length, b.length);
  var sum = 0, most = 0;
  for (var i = 0; i < a.length; i++) {
    final d = (a[i] - b[i]).abs();
    sum += d;
    if (d > most) most = d;
  }
  return (sum / a.length, most);
}

Future<Uint8List> _bytes(ui.Image i) async =>
    (await i.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer
        .asUint8List();

const w = 120, h = 90;

/// Documents that the graphics card must draw like the compositor.
final Map<String, List<PhotoLayer> Function()> _documents = {
  'over a photo': () => [_raster('p', w, h, 1), _adjust('a')],
  'with a mask and opacity': () => [
    _raster('p', w, h, 1),
    _adjust('a')
      ..mask = _mask(w, h)
      ..opacity = 0.6,
  ],
  'under layers and another adjustment': () => [
    _raster('p', w, h, 1),
    _raster('q', w, h, 2)
      ..blend = BlendMode.multiply
      ..opacity = 0.5,
    _adjust('a'),
    _raster('r', w, h, 3, alpha: null)..opacity = 0.7,
    _adjust('b')..adjustment!.tone.exposure = -0.4,
    _raster('s', w, h, 4, alpha: null)..mask = _mask(w, h),
  ],
  'clipped to a layer': () => [
    _raster('p', w, h, 1),
    _raster('q', w, h, 2, alpha: null)..opacity = 0.8,
    _adjust('a')..clippedToPrevious = true,
    _raster('c', w, h, 5)
      ..clippedToPrevious = true
      ..opacity = 0.4,
    _raster('r', w, h, 3, alpha: null),
  ],
  'inside a group': () => [
    _raster('p', w, h, 1),
    PhotoLayer.group(
      width: w,
      height: h,
      children: [_raster('q', w, h, 2, alpha: null), _adjust('a')],
    ),
    _raster('r', w, h, 3, alpha: null),
  ],
};

void main() {
  test('remembered colours do not change the result', () {
    final l = _adjust('a');
    final buf = Uint8List.fromList(rgbaBytes(_photo(300, 200, 7)));
    final map = l.adjustment!.buildMap();
    final want = Uint8List.fromList(buf);
    for (var i = 0; i < want.length; i += 4) {
      final c = map(want[i], want[i + 1], want[i + 2]);
      want[i] = c >> 16;
      want[i + 1] = (c >> 8) & 255;
      want[i + 2] = c & 255;
    }
    applyAdjustmentLayer(buf, l, 300, 200);
    expect(buf, want);
  });

  test('several cores give the same picture', () async {
    const w = 640, h = 481;
    final group = PhotoLayer.group(
      width: w,
      height: h,
      children: [
        _raster('g', w, h, 4, alpha: null)..blend = BlendMode.screen,
        _adjust('b')..clippedToPrevious = true,
      ],
    )..opacity = 0.7;
    final layers = [
      _raster('p', w, h, 1),
      _adjust('a')..mask = _mask(w, h),
      _raster('hidden', w, h, 2)..visible = false,
      group,
    ];
    final doc = PhotoDocument(width: w, height: h, layers: layers);
    final want = rgbaBytes(compositeDocument(doc));
    final made = compositeParallel(layers, w, h, cores: 3);
    // later changes do not get into the picture
    layers.first.image.clear();
    layers[1].adjustment!.tone.exposure = 2;
    expect(_difference(await made, want), (0.0, 0));

    layers.last.children!.first.effects.shadow.enabled = true;
    expect(
      _difference(
        await compositeParallel(layers, w, h, cores: 3),
        rgbaBytes(compositeDocument(doc)),
      ),
      (0.0, 0),
    );
  });

  for (final MapEntry(key: name, value: layers) in _documents.entries) {
    testWidgets('the graphics card agrees: $name', (tester) async {
      await tester.runAsync(() async {
        final doc = PhotoDocument(width: w, height: h, layers: layers());
        final gpu = await AdjustmentGpu.prepare(doc, 'a');
        expect(gpu, isNotNull);
        // new values after it was prepared
        doc.layerById('a')!.adjustment!.tone.exposure = 0.3;
        final image = (await gpu!.render(doc))!;
        final got = await _bytes(image);
        final want = rgbaBytes(compositeDocument(doc));
        final (mean, most) = _difference(got, want);
        var far = 0;
        for (var i = 0; i < got.length; i++) {
          if ((got[i] - want[i]).abs() > 8) far++;
        }
        printOnFailure('mean $mean, most $most, far $far of ${got.length}');
        expect(mean, lessThan(0.7));
        // single colours at a bend of the curve lie between two cells
        expect(far / got.length, lessThan(0.01));
        image.dispose();
        gpu.dispose();
      });
    });
  }

  test('what the graphics card cannot draw is left to the compositor', () {
    PhotoDocument doc(List<PhotoLayer> l) =>
        PhotoDocument(width: w, height: h, layers: l);
    final photo = _raster('p', w, h, 1);
    for (final layers in [
      [photo, _adjust('a'), _raster('q', w, h, 2)..blend = BlendMode.multiply],
      [
        photo,
        PhotoLayer.group(width: w, height: h, children: [_adjust('a')])
          ..opacity = 0.5,
      ],
      [photo, _adjust('a')..visible = false],
      [photo, _adjust('a'), _raster('q', w, h, 2)..clippedToPrevious = true],
    ]) {
      expect(AdjustPlan.of(doc(layers), 'a'), isNull);
    }
  });

  testWidgets('the canvas follows a slider and ends exact', (tester) async {
    await tester.runAsync(() async {
      const w = 900, h = 700;
      final doc = PhotoDocument(
        width: w,
        height: h,
        layers: [_raster('p', w, h, 1), _adjust('a')],
      );
      final c = EditorController(initial: doc);
      final feed = CompositeFeed<Object>();
      void sync() => feed.sync(
        c.doc,
        c.revision,
        live: c.liveEdit,
        content: c.contentRevision,
        adjusting: c.adjusting,
      );
      c.addListener(sync);
      c.adjustValues.addListener(sync);
      feed.addListener(sync);
      Future<void> wait() =>
          Future<void>.delayed(const Duration(milliseconds: 700));
      sync();
      c.adjusting = 'a';
      await wait();
      c.setLiveEdit(true);
      final layer = c.doc.layerById('a')!;
      c.editAdjustment(layer, (s) => s.tone.exposure = 0.1);
      var shown = 0;
      var last = feed.image;
      for (var i = 0; i < 10; i++) {
        c.editAdjustment(layer, (s) => s.tone.exposure = i / 10);
        await Future<void>.delayed(const Duration(milliseconds: 60));
        if (!identical(feed.image, last)) shown++;
        last = feed.image;
      }
      expect(shown, greaterThan(4));
      expect(feed.image!.width, w); // not reduced
      c.setLiveEdit(false);
      await wait();
      Future<(double, int)> off() async => _difference(
        await _bytes(feed.image!),
        rgbaBytes(compositeDocument(c.doc)),
      );
      expect(await off(), (0.0, 0));
      // another change of the document and undo are not missed
      c.doc.layerById('p')!.opacity = 0.5;
      c.notifyLayerPropertyChanged();
      await wait();
      expect(await off(), (0.0, 0));
      c.undo();
      await wait();
      expect(await off(), (0.0, 0));
      c.adjusting = null;
      feed.dispose();
      c.dispose();
    });
  });

  test('speed', () async {
    const w = 2048, h = 1536;
    final doc = PhotoDocument(
      width: w,
      height: h,
      layers: [_raster('p', w, h, 1), _adjust('a')],
    );
    final t = Stopwatch()..start();
    buildColorTable(doc.layers.last.adjustment!);
    // ignore: avoid_print
    print('table ${t.elapsedMilliseconds} ms');
    t.reset();
    compositeDocument(doc);
    // ignore: avoid_print
    print('one core ${t.elapsedMilliseconds} ms');
    t.reset();
    final f = compositeParallel(doc.layers, w, h);
    // ignore: avoid_print
    print('handed over ${t.elapsedMilliseconds} ms');
    await f;
    // ignore: avoid_print
    print('parallel ${t.elapsedMilliseconds} ms');
  }, skip: !const bool.fromEnvironment('SPEED'));
}
