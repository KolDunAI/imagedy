import 'dart:ui' show Rect;
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:multiedy/control/app_control.dart';
import 'package:multiedy/engine/filters.dart';
import 'package:multiedy/engine/compositor.dart';
import 'package:multiedy/engine/paint_ops.dart' show pixelAt;
import 'package:multiedy/engine/selection.dart';
import 'package:multiedy/projects/project_library.dart';
import 'package:multiedy/state/editor_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// An outside client: talks to the running app over HTTP like Claude Code.
class _Client {
  _Client(this.control);
  final AppControl control;

  Future<(int, Map<String, dynamic>)> post(
    Object body, {
    String? token,
    String? origin,
  }) async {
    final client = HttpClient();
    try {
      final r = await client.postUrl(control.url!);
      r.headers.set('Authorization', 'Bearer ${token ?? control.token}');
      if (origin != null) r.headers.set('Origin', origin);
      r.add(utf8.encode(jsonEncode(body)));
      final answer = await r.close();
      final text = await utf8.decodeStream(answer);
      return (
        answer.statusCode,
        text.isEmpty
            ? <String, dynamic>{}
            : jsonDecode(text) as Map<String, dynamic>,
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, dynamic>> raw(
    String tool, [
    Map<String, dynamic> args = const {},
  ]) async {
    final (_, m) = await post({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': {'name': tool, 'arguments': args},
    });
    return m['result'] as Map<String, dynamic>;
  }

  Future<dynamic> call(
    String tool, [
    Map<String, dynamic> args = const {},
  ]) async {
    final r = await raw(tool, args);
    final text = (r['content'] as List).last['text'] as String;
    if (r['isError'] == true) fail('$tool: $text');
    return jsonDecode(text);
  }

  Future<String> error(
    String tool, [
    Map<String, dynamic> args = const {},
  ]) async {
    final r = await raw(tool, args);
    expect(r['isError'], isTrue, reason: tool);
    return (r['content'] as List).last['text'] as String;
  }
}

void main() {
  late Directory tmp;
  late AppControl control;
  late _Client client;
  late ProjectLibrary library;
  EditorController? editor;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tmp = Directory.systemTemp.createTempSync('medy_ctl');
    library = ProjectLibrary(rootOverride: '${tmp.path}/projects');
    control = AppControl(connectionDir: tmp.path);
    control.attachHost(
      ControlHost(
        library: library,
        open: (dir, doc) {
          final c = editor = EditorController(initial: doc)
            ..setSelectionModel(SelectionModel.none)
            ..fillEngine = FillEngine.none;
          late final EditorSession session;
          session = EditorSession(
            controller: c,
            save: () => library.save(dir, c.doc),
            close: () async {
              await library.save(dir, c.doc);
              control.detachEditor(session);
              c.dispose();
              editor = null;
            },
          );
          control.attachEditor(session);
        },
      ),
    );
    await control.start(port: 0);
    client = _Client(control);
  });

  tearDown(() async {
    await control.stop();
    editor?.dispose();
    editor = null;
    library.dispose();
    tmp.deleteSync(recursive: true);
  });

  test('needs the key, refuses web pages, removes its file when off', () async {
    final file = File(control.connectionFile!);
    final info = jsonDecode(file.readAsStringSync()) as Map;
    expect(info['url'], '${control.url}');
    expect(info['token'], control.token);
    const list = {'jsonrpc': '2.0', 'id': 1, 'method': 'tools/list'};
    expect((await client.post(list, token: 'wrong')).$1, 401);
    expect((await client.post(list, origin: 'https://example.com')).$1, 403);
    final (code, body) = await client.post(list);
    expect(code, 200);
    final names = [for (final t in body['result']['tools']) t['name']];
    expect(names, containsAll(['app_status', 'open_image', 'view_canvas']));
    expect(names.toSet().length, names.length);
    final token = control.token;
    await control.stop();
    expect(file.existsSync(), isFalse);
    await control.start(port: 0);
    expect(control.token, token, reason: 'a configured client keeps working');
  });

  test('opens a photo, edits it, exports and saves', () async {
    expect((await client.call('app_status'))['screen'], 'projects');
    expect(await client.error('get_document'), contains('No picture is open'));

    final photo = img.Image(width: 80, height: 60);
    img.fill(photo, color: img.ColorRgb8(200, 200, 200));
    img.fillRect(
      photo,
      x1: 30,
      y1: 20,
      x2: 49,
      y2: 39,
      color: img.ColorRgb8(20, 20, 20),
    );
    final path = '${tmp.path}/in.png';
    File(path).writeAsBytesSync(img.encodePng(photo));
    final status = await client.call('open_image', {'path': path});
    expect(status, containsPair('title', 'in'));
    expect(status['width'], 80);

    // remove the dark square
    final sel = await client.call('select_by_color', {'x': 40, 'y': 30});
    expect(sel['selection']['width'], 20);
    await client.call('modify_selection', {'action': 'grow', 'amount': 2});
    await client.call('ai_fill');
    expect(pixelAt(editor!.activeLayer!.image, 40, 30).r, greaterThan(180));

    // adjustment only where selected, as one undo step
    final undos = editor!.canUndo;
    expect(undos, isTrue);
    final added = await client.call('add_layer', {'kind': 'adjustment'});
    expect(added['layer']['mask'], 'on');
    await client.call('set_adjustment', {'exposure': -1});
    await client.call('undo', {'steps': 2});
    expect(editor!.doc.layers.length, 1);
    await client.call('undo', {'steps': 2, 'redo': true});
    expect(editor!.doc.layers.last.adjustment!.tone.exposure, -1);
    final correction = editor!.doc.layers.last.id;
    final graded = await client.call('set_adjustment', {
      'layer_id': correction,
      'shadows': 0.3,
      'colors': {
        'blue': {'saturation': 1.5},
      },
      'grading': {
        'highlights': {'hue': 40, 'saturation': 0.2},
      },
    });
    final adjustment = graded['layer']['adjustment'];
    expect(adjustment['exposure'], -1);
    expect(adjustment['shadows'], 0.3);
    expect(adjustment['colors']['blue']['saturation'], 1.5);
    expect(adjustment['grading']['highlights']['hue'], 40);
    expect(
      await client.error('set_adjustment', {
        'layer_id': correction,
        'colors': {'pink': <String, dynamic>{}},
      }),
      contains('magenta'),
    );

    final view = await client.raw('view_canvas', {'show_selection': true});
    final shot = img.decodeJpg(
      base64Decode((view['content'] as List).first['data'] as String),
    )!;
    expect(shot.width / shot.height, closeTo(80 / 60, 0.01));

    await client.call('crop', {'x': 10, 'y': 0, 'width': 60, 'height': 60});
    expect(editor!.doc.width, 60);
    expect(editor!.cropRect, isNull);

    final out = '${tmp.path}/out.png';
    await client.call('export_image', {'path': out});
    expect(img.decodePng(File(out).readAsBytesSync())!.width, 60);
    expect(
      await client.error('export_image', {'path': out}),
      contains('exists'),
    );
    await client.call('export_image', {'format': 'jpeg'});

    await client.call('save_project', {'close': true});
    expect((await client.call('app_status'))['screen'], 'projects');
    final projects = await client.call('list_projects') as List;
    expect(projects.single['width'], 60);
    await client.call('open_project', {'id': projects.single['id']});
    final doc = await client.call('get_document');
    expect(doc['layers_bottom_to_top'], hasLength(2));
  });

  test('paint, fill, transform, text, shapes and bad input', () async {
    await client.call('new_document', {'width': 100, 'height': 100});
    final c = editor!;
    final brush = (c.brushSize, c.foregroundArgb);
    await client.call('add_layer', {'kind': 'empty', 'name': 'Ink'});
    await client.call('paint', {
      'points': [
        [10, 10],
        [30, 10],
      ],
      'size': 8,
      'color': '#FF0000',
      'hardness': 1,
    });
    expect((c.brushSize, c.foregroundArgb), brush);
    expect(pixelAt(c.activeLayer!.image, 20, 10), (r: 255, g: 0, b: 0, a: 255));
    await client.call('transform', {'dx': 40, 'dy': 40});
    expect(pixelAt(c.activeLayer!.image, 60, 50).r, 255);
    expect(pixelAt(c.activeLayer!.image, 20, 10).a, 0);
    await client.call('transform', {
      'corners': [
        [10, 10],
        [30, 10],
        [40, 30],
        [0, 30],
      ],
    });
    expect(pixelAt(c.activeLayer!.image, 20, 20).r, 255);
    expect(pixelAt(c.activeLayer!.image, 5, 12).a, 0);

    await client.call('select_shape', {
      'shape': 'ellipse',
      'x': 0,
      'y': 0,
      'width': 20,
      'height': 20,
    });
    await client.call('fill', {'color': '#0000FF'});
    expect(pixelAt(c.activeLayer!.image, 10, 10).b, 255);
    expect(pixelAt(c.activeLayer!.image, 1, 1).a, 0);
    await client.call('fill', {'delete': true});
    expect(pixelAt(c.activeLayer!.image, 10, 10).a, 0);

    await client.call('layer_action', {'action': 'mask_from_selection'});
    await client.call('set_layer', {'opacity': 0.5, 'blend': 'multiply'});
    expect(c.activeLayer!.opacity, 0.5);
    await client.call('layer_action', {'action': 'mask_remove'});
    await client.call('modify_selection', {'action': 'none'});

    // stamp a green dot elsewhere, then split the layer
    await client.call('layer_action', {'action': 'duplicate'});
    await client.call('paint', {
      'points': [
        [80, 80],
      ],
      'size': 10,
      'color': '#00FF00',
      'hardness': 1,
    });
    await client.call('clone_stamp', {
      'source': [80, 80],
      'points': [
        [20, 80],
      ],
      'size': 8,
    });
    expect(pixelAt(c.activeLayer!.image, 20, 80).g, 255);
    expect(c.stampSource, isNull);
    final split = await client.call('frequency_separation', {'radius': 5});
    expect(split['layer']['children_bottom_to_top'], hasLength(2));

    // new background from another picture
    final green = img.Image(width: 30, height: 60, numChannels: 4);
    img.fill(green, color: img.ColorRgba8(0, 200, 0, 255));
    await client.call('new_document', {'width': 100, 'height': 100});
    final d = editor!;
    final photo = d.activeLayer!;
    final added = await client.call('add_image', {
      'data_base64': base64Encode(img.encodePng(green)),
      'fit': 'cover',
      'name': 'Green',
    });
    expect(
      await client.error('replace_background', {
        'kind': 'layer',
        'background_layer_id': added['layer_id'],
        'layer_id': photo.id,
      }),
      contains('Select the subject'),
    );
    await client.call('select_shape', {
      'shape': 'rectangle',
      'x': 30,
      'y': 30,
      'width': 40,
      'height': 40,
    });
    await client.call('replace_background', {
      'kind': 'layer',
      'background_layer_id': added['layer_id'],
      'layer_id': photo.id,
      'match_light': 0,
    });
    await client.call('set_layer', {
      'layer_id': added['layer_id'],
      'visible': false,
    });
    final flat = compositeDocument(d.doc);
    expect(pixelAt(flat, 5, 5), (r: 0, g: 200, b: 0, a: 255));
    expect(pixelAt(flat, 50, 50), (r: 255, g: 255, b: 255, a: 255));
    final shape = await client.call('modify_selection', {
      'action': 'from_layer',
    });
    expect(shape['selection']['width'], 40);

    // a generated picture lands in the selection (40×40 at 30,30)
    expect(
      await client.error('generate_image', {'prompt': 'a fox'}),
      contains('"download": true'),
    );
    d.generateOverride = (prompt, w, h) async {
      final blue = img.Image(width: w, height: h, numChannels: 4);
      return img.fill(blue, color: img.ColorRgba8(0, 0, 200, 255));
    };
    expect(await client.error('generate_image'), contains('prompt'));
    final made = await client.call('generate_image', {'prompt': 'a fox'});
    expect(made['layer']['name'], 'a fox');
    expect(d.activeLayerId, made['layer']['id']);
    final withFox = compositeDocument(d.doc);
    expect(pixelAt(withFox, 50, 50), (r: 0, g: 0, b: 200, a: 255));
    expect(pixelAt(withFox, 5, 5), (r: 0, g: 200, b: 0, a: 255));
    d.undo();
    expect(d.doc.layerById(made['layer']['id'] as String), isNull);

    await client.call('modify_selection', {'action': 'none'});
    expect(await client.error('ai_fill'), contains('Nothing is selected'));
    expect(await client.error('paint', {'points': []}), contains('size'));
    expect(
      await client.error('fill', {'colour': '#FFFFFF'}),
      contains('Unknown argument'),
    );
    expect(
      await client.error('set_layer', {'layer_id': 'x'}),
      contains('get_document'),
    );
    expect(
      await client.error('open_image', {'path': '${tmp.path}/none.png'}),
      contains('No file'),
    );
  });

  group('selection edge', () {
    SelectionMask square() =>
        SelectionMask.rectangle(40, 40, const Rect.fromLTWH(10, 10, 20, 20));

    test('grow, shrink, canvas border', () {
      final grown = square()..dilate(3);
      expect(grown.bounds, const Rect.fromLTWH(7, 7, 26, 26));
      expect((square()..erode(3)).bounds, const Rect.fromLTWH(13, 13, 14, 14));
      expect(
        (SelectionMask.filled(40, 40)..erode(5)).bounds,
        const Rect.fromLTWH(5, 5, 30, 30),
      );
      final soft = square()..alpha[20 * 40 + 20] = 90;
      expect((soft..erode(1)).alphaAt(21, 21), 90);
    });

    test('close gaps joins parts and keeps the outer edge', () {
      final m =
          SelectionMask.rectangle(40, 40, const Rect.fromLTWH(0, 10, 18, 30))
            ..combineWith(
              SelectionMask.rectangle(
                40,
                40,
                const Rect.fromLTWH(22, 10, 18, 30),
              ),
              SelectionCombine.add,
            );
      m.closeGaps(3);
      expect(m.alphaAt(20, 25), 255);
      expect(m.alphaAt(0, 39), 255);
      expect(m.bounds, const Rect.fromLTWH(0, 10, 40, 30));
    });

    test('an object cut by the canvas reaches the last pixel', () {
      final m = SelectionMask.rectangle(
        40,
        40,
        const Rect.fromLTWH(20, 20, 19, 19),
      )..extendToBorder();
      expect(m.bounds, const Rect.fromLTWH(20, 20, 20, 20));
    });
  });

  group('filters', () {
    img.Image noisy() {
      final m = img.Image(width: 64, height: 64, numChannels: 4);
      for (final p in m) {
        final v = (p.x < 32 ? 60 : 180) + ((p.x * 7 + p.y * 13) % 5 - 2) * 6;
        p.setRgba(v, v, v, 255);
      }
      return m;
    }

    double spread(img.Image m, int x0) {
      final v = [
        for (var y = 20; y < 40; y++)
          for (var x = x0; x < x0 + 12; x++) pixelAt(m, x, y).r.toDouble(),
      ];
      final mean = v.reduce((a, b) => a + b) / v.length;
      return v.map((e) => (e - mean).abs()).reduce((a, b) => a + b) / v.length;
    }

    test('denoise flattens grain and keeps the edge', () {
      final src = noisy();
      final out = applyFilter(
        src,
        const FilterSettings(kind: FilterKind.denoise),
      );
      expect(spread(out, 8), lessThan(spread(src, 8) / 2));
      expect(pixelAt(out, 28, 30).r, lessThan(85));
      expect(pixelAt(out, 35, 30).r, greaterThan(155));
    });

    test('a blurred background takes no colour from the object', () {
      final src = img.Image(width: 64, height: 64, numChannels: 4);
      img.fill(src, color: img.ColorRgba8(100, 100, 100, 255));
      img.fillRect(
        src,
        x1: 32,
        y1: 0,
        x2: 63,
        y2: 63,
        color: img.ColorRgba8(255, 0, 0, 255),
      );
      final out = applyFilter(
        src,
        const FilterSettings(kind: FilterKind.blur, radius: 12),
        selection: SelectionMask.rectangle(
          64,
          64,
          const Rect.fromLTWH(0, 0, 32, 64),
        ),
      );
      final beside = pixelAt(out, 30, 30), object = pixelAt(out, 33, 30);
      expect((beside.r - 100).abs() + (beside.g - 100).abs(), lessThan(4));
      expect(object, (r: 255, g: 0, b: 0, a: 255));
    });

    test('sharpen raises the contrast of an edge', () {
      final src = img.Image(width: 64, height: 64, numChannels: 4);
      for (final p in src) {
        final v = p.x < 32 ? 100 : 150;
        p.setRgba(v, v, v, 255);
      }
      final out = applyFilter(
        src,
        const FilterSettings(kind: FilterKind.sharpen, radius: 3, amount: 1),
      );
      expect(pixelAt(out, 31, 30).r, lessThan(95));
      expect(pixelAt(out, 32, 30).r, greaterThan(155));
      expect(pixelAt(out, 5, 30).r, 100);
    });
  });
}
