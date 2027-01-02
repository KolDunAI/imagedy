import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:multiedy/engine/adjustments.dart';
import 'package:multiedy/engine/blend.dart';
import 'package:multiedy/engine/color_grade.dart';
import 'package:multiedy/engine/paint_ops.dart' show pixelAt, setPx;
import 'package:multiedy/io/open_image.dart';
import 'package:multiedy/model/document.dart';
import 'package:multiedy/model/project_io.dart';
import 'package:multiedy/projects/project_library.dart';

void main() {
  test('project save → load keeps layers, settings, masks, extents', () async {
    final tmp = Directory.systemTemp.createTempSync('medy');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final doc = blankWhiteDocument(40, 30, title: 'Trip');
    final top = PhotoLayer(
      id: 'top',
      name: 'Top',
      image: img.Image(width: 40, height: 30, numChannels: 4),
      opacity: 0.5,
      blend: BlendMode.multiply,
      mask: img.Image(width: 40, height: 30, numChannels: 4),
    );
    setPx(top.image, 3, 4, (r: 10, g: 20, b: 30, a: 255));
    top.effects.shadow.enabled = true;
    top.effects.shadow.blur = 3;
    top.extent = img.Image(width: 50, height: 30, numChannels: 4);
    top.extentX = -10;
    final adj = PhotoLayer.adjustmentLayer()
      ..adjustment!.tone.exposure = 0.7
      ..adjustment!.tone.shadows = 0.4
      ..adjustment!.colors[ColorBand.blue].contrast = 0.3
      ..adjustment!.grading[ToneRange.highlights].hue = 50
      ..adjustment!.grading[ToneRange.highlights].saturation = 0.2
      ..adjustment!.curves = CurvesAdjustment(const [
        Offset(0, 0),
        Offset(0.5, 0.7),
        Offset(1, 1),
      ]);
    final group = PhotoLayer.group(width: 40, height: 30, children: [top]);
    doc.layers.addAll([group, adj]);
    final dir = '${tmp.path}/p1';
    await saveProject(dir, doc);
    expect(File('$dir/thumb.png').existsSync(), isTrue);
    final back = await loadProject(dir);
    expect(back.title, 'Trip');
    expect(back.layers.length, 3);
    final t = back.layerById('top')!;
    expect(t.opacity, 0.5);
    expect(t.blend, BlendMode.multiply);
    expect(t.mask, isNotNull);
    expect(pixelAt(t.image, 3, 4).g, 20);
    expect(t.effects.shadow.enabled, isTrue);
    expect(t.effects.shadow.blur, 3);
    expect(t.extentX, -10);
    expect(back.layers.last.adjustment!.tone.exposure, 0.7);
    final a = back.layers.last.adjustment!;
    expect(a.tone.shadows, 0.4);
    expect(a.colors[ColorBand.blue].contrast, 0.3);
    expect(a.colors[ColorBand.red].isIdentity, isTrue);
    expect(a.grading[ToneRange.highlights].hue, 50);
    expect(a.grading[ToneRange.highlights].saturation, 0.2);
    expect(back.layers.last.adjustment!.curves.points[1].dy, 0.7);
    expect(pixelAt(back.layers.first.image, 0, 0).r, 255);
    final info = await peekProject(dir);
    expect(info!.width, 40);
  });

  test('library lists, renames, duplicates and deletes', () async {
    final tmp = Directory.systemTemp.createTempSync('medylib');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final lib = ProjectLibrary(rootOverride: tmp.path);
    await lib.create(blankWhiteDocument(8, 8, title: 'A'));
    await lib.refresh();
    expect(lib.entries.single.title, 'A');
    await lib.rename(lib.entries.single, 'B');
    expect(lib.entries.single.title, 'B');
    await lib.duplicate(lib.entries.single);
    expect(lib.entries.length, 2);
    await lib.delete(lib.entries.first);
    expect(lib.entries.length, 1);
  });
}
