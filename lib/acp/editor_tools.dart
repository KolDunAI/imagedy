import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;

import 'package:image/image.dart' as img;

import '../ai/image_generator.dart';
import '../engine/background.dart';
import '../engine/adjustments.dart';
import '../engine/blend.dart';
import '../engine/color_grade.dart';
import '../engine/filters.dart';
import '../engine/selection.dart';
import '../engine/transform_ops.dart' show quadIsConvex;
import '../model/document.dart';
import '../state/editor_controller.dart';
import 'mcp_server.dart';

const _instructions = '''
You are editing the picture that is open in Multiedy, a layered image editor.
All coordinates are document pixels, origin top left, y down.
Start with get_document, then view_canvas. After each visible change look again with view_canvas and fix what looks wrong; use its region argument to check details such as edges.
Typical retouching: select (select_object, select_shape, select_by_color), improve with modify_selection (refine_edges fits hair), then ai_fill to remove an object, apply_filter for blur or noise, or add_layer with an adjustment. A selection limits filters, fills and painting; a new adjustment layer gets a mask from it.
Prefer non-destructive work: adjustment layers and masks instead of changing pixels. Make few, precise steps. undo takes back the last step.''';

/// The editor's operations as MCP tools for an ACP agent. They go through
/// [EditorController] like the buttons do, so undo and the interface work the
/// same for the user and the agent.
///
/// [current] is asked at every call, so one server can outlive an editor and
/// serve the next one; it returns null while no picture is open.
McpToolServer buildEditorToolServer(
  EditorController? Function() current, {
  String version = '1.0.0',
  String instructions = _instructions,
  List<McpTool> extraTools = const [],
}) => McpToolServer(
  name: 'multiedy',
  version: version,
  instructions: instructions,
  tools: [...extraTools, ..._EditorTools(current).all],
);

const editorInstructions = _instructions;

Map<String, dynamic> _enum(List<String> values, [String? description]) => {
  'type': 'string',
  'enum': values,
  'description': ?description,
};
Map<String, dynamic> _num(String description, [num? min, num? max]) => {
  'type': 'number',
  'description': description,
  'minimum': ?min,
  'maximum': ?max,
};
Map<String, dynamic> _object(
  String description,
  Map<String, dynamic> properties,
) => {
  'type': 'object',
  'description': description,
  'properties': properties,
  'additionalProperties': false,
};
Map<String, dynamic> _str(String description) => {
  'type': 'string',
  'description': description,
};
Map<String, dynamic> _bool(String description) => {
  'type': 'boolean',
  'description': description,
};
Map<String, dynamic> _points(String description) => {
  'type': 'array',
  'description': description,
  'minItems': 1,
  'items': {
    'type': 'array',
    'items': {'type': 'number'},
    'minItems': 2,
    'maxItems': 2,
  },
};

class _EditorTools {
  _EditorTools(this._current);
  final EditorController? Function() _current;

  EditorController get c =>
      _current() ??
      (throw const McpToolError(
        'No picture is open. Open one with open_project, open_image or '
        'new_document.',
      ));

  static const _modes = ['replace', 'add', 'subtract', 'intersect'];
  static final _modeSchema = _enum(
    _modes,
    'How to combine with the current selection (default replace)',
  );
  static final _layerSchema = _str('Layer id (default: the active layer)');

  // ---- argument helpers ----

  double _d(Map<String, dynamic> a, String key, [double? fallback]) {
    final v = a[key];
    if (v == null && fallback != null) return fallback;
    if (v is! num || !v.isFinite)
      throw McpToolError('"$key" must be a number.');
    return v.toDouble();
  }

  /// Entries of a nested argument {name: {…}}, by the enum the names come from.
  Map<T, Map<String, dynamic>> _parts<T extends Enum>(
    Map<String, dynamic> a,
    String key,
    List<T> values,
  ) {
    final v = a[key];
    if (v == null) return const {};
    if (v is! Map) throw McpToolError('"$key" must be an object.');
    return {
      for (final e in v.entries)
        _oneOf(values, e.key, key): e.value is Map
            ? Map<String, dynamic>.from(e.value as Map)
            : throw McpToolError('"$key.${e.key}" must be an object.'),
    };
  }

  T _oneOf<T extends Enum>(List<T> values, Object? name, String key) {
    for (final v in values) {
      if (v.name == name) return v;
    }
    throw McpToolError(
      '"$key" must be one of: ${values.map((v) => v.name).join(', ')}.',
    );
  }

  List<Offset> _pointList(Object? raw, String key, {int min = 1}) {
    if (raw is! List || raw.length < min) {
      throw McpToolError('"$key" needs at least $min [x, y] points.');
    }
    return [
      for (final p in raw)
        if (p is List && p.length == 2 && p[0] is num && p[1] is num)
          Offset((p[0] as num).toDouble(), (p[1] as num).toDouble())
        else
          throw McpToolError('"$key" must be a list of [x, y] numbers.'),
    ];
  }

  int _color(Object? raw, String key) {
    final m = RegExp(r'^#?([0-9a-fA-F]{6})$').firstMatch('$raw');
    if (m == null) throw McpToolError('"$key" must be a colour like #1A2B3C.');
    return 0xFF000000 | int.parse(m.group(1)!, radix: 16);
  }

  SelectionCombine _mode(Map<String, dynamic> a) =>
      _oneOf(SelectionCombine.values, a['mode'] ?? 'replace', 'mode');

  PhotoLayer _layer(Map<String, dynamic> a, [String key = 'layer_id']) {
    final id = a[key];
    final layer = id == null ? c.activeLayer : c.doc.layerById('$id');
    if (layer == null) {
      throw McpToolError(
        id == null
            ? 'No layer is active.'
            : 'No layer "$id". Call get_document.',
      );
    }
    return layer;
  }

  /// A layer whose pixels may be changed; makes it active.
  PhotoLayer _pixelLayer(Map<String, dynamic> a) {
    final layer = _layer(a);
    if (layer.locked) throw McpToolError('Layer "${layer.name}" is locked.');
    if (layer.kind != LayerKind.raster) {
      throw McpToolError(
        'Layer "${layer.name}" is a ${layer.kind.name} layer and has no '
        'editable pixels. Pass the layer_id of a raster layer.',
      );
    }
    _activate(layer);
    return layer;
  }

  void _activate(PhotoLayer layer) {
    if (c.activeLayerId != layer.id) c.setActiveLayer(layer.id);
    if (c.isEditingMask) c.setEditTarget(EditTarget.pixels);
  }

  void _needSelection() {
    if (!c.hasSelection) {
      throw const McpToolError('Nothing is selected. Make a selection first.');
    }
  }

  void _notBusy() {
    if (c.fillBusy || c.refineBusy || c.aiBusy || c.filterBusy) {
      throw const McpToolError(
        'The editor is still working on the previous step. Try again.',
      );
    }
    // A frame the user left open would swallow the change.
    if (c.transformActive) c.commitTransform();
  }

  // ---- results ----

  Map<String, dynamic>? _selectionInfo() {
    if (!c.hasSelection) return null;
    final s = c.selection!;
    final b = s.bounds!;
    var sum = 0;
    for (final v in s.alpha) {
      sum += v;
    }
    return {
      'x': b.left.round(),
      'y': b.top.round(),
      'width': b.width.round(),
      'height': b.height.round(),
      'percent_of_canvas': double.parse(
        (sum / 255 * 100 / s.alpha.length).toStringAsFixed(2),
      ),
    };
  }

  McpToolResult _selectionResult([Map<String, dynamic> extra = const {}]) =>
      McpToolResult.json({'selection': _selectionInfo(), ...extra});

  Map<String, dynamic> _layerJson(PhotoLayer l) => {
    'id': l.id,
    'name': l.name,
    'kind': l.kind.name,
    if (l.id == c.activeLayerId) 'active': true,
    if (!l.visible) 'visible': false,
    if (l.locked) 'locked': true,
    'opacity': double.parse(l.opacity.toStringAsFixed(3)),
    'blend': l.isGroup && l.passThrough ? 'passThrough' : l.blend.name,
    if (l.clippedToPrevious) 'clipped_to_below': true,
    if (l.mask != null) 'mask': l.maskEnabled ? 'on' : 'off',
    if (l.mask != null && !l.maskLinked) 'mask_linked': false,
    if (l.text != null) 'text': l.text!.text,
    if (l.adjustment != null) 'adjustment': _adjustmentJson(l.adjustment!),
    if (l.children != null)
      'children_bottom_to_top': [for (final k in l.children!) _layerJson(k)],
  };

  Map<String, dynamic> _adjustmentJson(AdjustmentSettings adjustment) {
    final t = adjustment.tone, l = adjustment.levels;
    return {
      'temperature': t.temperature,
      'tint': t.tint,
      'exposure': t.exposure,
      'brightness': t.brightness,
      'contrast': t.contrast,
      'highlights': t.highlights,
      'shadows': t.shadows,
      'saturation': t.saturation,
      'hue': t.hue,
      'black_point': l.inBlack,
      'white_point': l.inWhite,
      'gamma': l.gamma,
      if (!adjustment.colors.isIdentity)
        'colors': {
          for (final b in ColorBand.values)
            if (!adjustment.colors[b].isIdentity)
              b.name: {
                'hue': adjustment.colors[b].hue,
                'saturation': adjustment.colors[b].saturation,
                'brightness': adjustment.colors[b].brightness,
                'contrast': adjustment.colors[b].contrast,
              },
        },
      if (!adjustment.grading.isIdentity)
        'grading': {
          for (final r in ToneRange.values)
            if (!adjustment.grading[r].isIdentity)
              r.name: {
                'hue': adjustment.grading[r].hue,
                'saturation': adjustment.grading[r].saturation,
                'brightness': adjustment.grading[r].brightness,
              },
        },
    };
  }

  McpToolResult _layerResult(PhotoLayer? l) =>
      McpToolResult.json({'layer': l == null ? null : _layerJson(l)});

  // ---- tools ----

  List<McpTool> get all => [
    McpTool(
      name: 'get_document',
      title: 'Read document',
      description:
          'Canvas size, all layers (bottom to top) with their ids and '
          'settings, and the current selection.',
      readOnly: true,
      run: (_) async => McpToolResult.json({
        'title': c.doc.title,
        'width': c.doc.width,
        'height': c.doc.height,
        'layers_bottom_to_top': [for (final l in c.doc.layers) _layerJson(l)],
        'selection': _selectionInfo(),
        'can_undo': c.canUndo,
        'can_redo': c.canRedo,
      }),
    ),
    McpTool(
      name: 'view_canvas',
      title: 'Look at the picture',
      description:
          'Returns the picture as the user sees it, or one region of it '
          'enlarged. The text part says how image pixels map to document '
          'coordinates. show_selection tints everything that is NOT selected '
          'red.',
      readOnly: true,
      properties: {
        'x': _num('Left edge of the region'),
        'y': _num('Top edge of the region'),
        'width': _num('Region width', 1),
        'height': _num('Region height', 1),
        'max_size': _num('Longest side of the returned image', 64, 1600),
        'show_selection': _bool('Show the selection as an overlay'),
        'layer_id': _str('Show only this layer instead of the whole picture'),
      },
      run: _viewCanvas,
    ),
    McpTool(
      name: 'select_object',
      title: 'Select object',
      description:
          'AI selection of the object under each point. Points of one call '
          'are added together, so put one on every part of the object.',
      properties: {
        'points': _points('[x, y] points on the object'),
        'mode': _modeSchema,
      },
      required: ['points'],
      run: _selectObject,
    ),
    McpTool(
      name: 'select_shape',
      title: 'Select area',
      description: 'Selects a rectangle, an ellipse or a polygon.',
      properties: {
        'shape': _enum(['rectangle', 'ellipse', 'polygon']),
        'x': _num('Left (rectangle, ellipse)'),
        'y': _num('Top (rectangle, ellipse)'),
        'width': _num('Width (rectangle, ellipse)', 1),
        'height': _num('Height (rectangle, ellipse)', 1),
        'points': _points('Corners (polygon)'),
        'feather': _num('Softness of the edge in pixels', 0, 200),
        'mode': _modeSchema,
      },
      required: ['shape'],
      run: _selectShape,
    ),
    McpTool(
      name: 'select_by_color',
      title: 'Select by colour',
      description:
          'Magic wand on the active layer: the connected area around the '
          'point with a similar colour.',
      properties: {
        'x': _num('Point x'),
        'y': _num('Point y'),
        'tolerance': _num('Allowed colour distance (default 48)', 0, 200),
        'mode': _modeSchema,
      },
      required: ['x', 'y'],
      run: _selectByColor,
    ),
    McpTool(
      name: 'modify_selection',
      title: 'Change selection',
      description:
          'all, none, invert; grow, shrink and feather by amount pixels; '
          'close_gaps fills holes and seams up to twice the amount wide, '
          'useful after selecting several objects; '
          'refine_edges fits the edge to the object (hair, soft edges) with '
          'amount as the width of the uncertain band; from_layer selects what '
          'the active layer shows (its mask or transparency).',
      properties: {
        'action': _enum([
          'all',
          'none',
          'invert',
          'grow',
          'shrink',
          'feather',
          'close_gaps',
          'refine_edges',
          'from_layer',
        ]),
        'amount': _num('Pixels', 0, 400),
      },
      required: ['action'],
      run: _modifySelection,
    ),
    McpTool(
      name: 'ai_fill',
      title: 'Remove and fill',
      description:
          'Removes what is selected and paints in the surroundings. Select '
          'the whole object with a margin of a few pixels, including its '
          'shadow or reflection. Takes up to a minute.',
      properties: {'layer_id': _layerSchema},
      run: _aiFill,
    ),
    McpTool(
      name: 'apply_filter',
      title: 'Apply filter',
      description:
          'blur (radius), sharpen (radius, amount) or denoise (amount for '
          'grain, color_amount for colour specks) on a raster layer, only '
          'inside the selection if there is one. A blurred background does '
          'not pick up colours of the unselected object.',
      properties: {
        'filter': _enum([for (final k in FilterKind.values) k.name]),
        'radius': _num('Pixels, for blur and sharpen', 0.5, 200),
        'amount': _num('Strength for sharpen and denoise', 0, 1),
        'color_amount': _num('Colour noise strength for denoise', 0, 1),
        'layer_id': _layerSchema,
      },
      required: ['filter'],
      run: _applyFilter,
    ),
    McpTool(
      name: 'add_layer',
      title: 'Add layer',
      description:
          'Adds a layer above the active one and makes it active. adjustment: '
          'colour correction of everything below, masked by the current '
          'selection; set its values with set_adjustment. from_selection: '
          'copy of the selected pixels of the active layer.',
      properties: {
        'kind': _enum(['empty', 'group', 'adjustment', 'from_selection']),
        'name': _str('Layer name'),
      },
      required: ['kind'],
      run: _addLayer,
    ),
    McpTool(
      name: 'set_adjustment',
      title: 'Set colour correction',
      description:
          'Changes values of an adjustment layer; omitted ones stay. Neutral '
          'is 0, except saturation 1 (0 in grading), gamma 1, white_point '
          '255.',
      properties: {
        'layer_id': _layerSchema,
        'temperature': _num('-1 cool .. 1 warm', -1, 1),
        'tint': _num('-1 magenta .. 1 green', -1, 1),
        'exposure': _num('Stops', -2, 2),
        'brightness': _num('', -1, 1),
        'contrast': _num('', -1, 1),
        'highlights': _num('Light areas: -1 darker .. 1 brighter', -1, 1),
        'shadows': _num('Dark areas: -1 darker .. 1 brighter', -1, 1),
        'colors': _object('Corrections of single colours of the picture', {
          for (final b in ColorBand.values)
            b.name: _object(b.label, {
              'hue': _num('Shift in degrees', -180, 180),
              'saturation': _num('0 grey, 1 unchanged, 2 double', 0, 2),
              'brightness': _num('', -1, 1),
              'contrast': _num('', -1, 1),
            }),
        }),
        'grading': _object('Tint and brightness by tonal range', {
          for (final r in ToneRange.values)
            r.name: _object(r.label, {
              'hue': _num('Colour of the tint in degrees', 0, 360),
              'saturation': _num('Strength of the tint', 0, 1),
              'brightness': _num('', -1, 1),
            }),
        }),
        'saturation': _num('0 grey, 1 unchanged, 2 double', 0, 2),
        'hue': _num('Degrees', -180, 180),
        'black_point': _num('Input level that becomes black', 0, 250),
        'white_point': _num('Input level that becomes white', 5, 255),
        'gamma': _num('Midtones, above 1 is brighter', 0.1, 3),
      },
      run: _setAdjustment,
    ),
    McpTool(
      name: 'set_layer',
      title: 'Change layer settings',
      description: 'Changes settings of a layer; omitted ones stay.',
      properties: {
        'layer_id': _layerSchema,
        'active': _bool('Make it the active layer'),
        'name': _str('New name'),
        'visible': _bool('Show the layer'),
        'locked': _bool('Protect from changes'),
        'opacity': _num('0..1', 0, 1),
        'blend': _enum([for (final b in BlendMode.values) b.name]),
        'clipped_to_below': _bool('Show only where the layer below has pixels'),
        'mask_enabled': _bool('Use the layer mask'),
        'mask_linked': _bool(
          'The mask moves and transforms with the pixels (default)',
        ),
      },
      run: _setLayer,
    ),
    McpTool(
      name: 'layer_action',
      title: 'Layer action',
      description:
          'Structure and mask commands for one layer. mask_from_selection '
          'keeps the selected area visible.',
      properties: {
        'layer_id': _layerSchema,
        'action': _enum([
          'duplicate',
          'delete',
          'move_up',
          'move_down',
          'merge_down',
          'mask_from_selection',
          'mask_invert',
          'mask_remove',
        ]),
      },
      required: ['action'],
      run: _layerAction,
    ),
    McpTool(
      name: 'paint',
      title: 'Paint',
      description:
          'Brush stroke through the points on the active layer or, with '
          'target mask, on its mask (white shows, black hides).',
      properties: {
        'points': _points('Path of the brush'),
        'size': _num('Diameter in pixels', 1, 2000),
        'color': _str('Colour like #FF8800'),
        'hardness': _num('0 soft .. 1 hard', 0, 1),
        'opacity': _num('0..1', 0, 1),
        'erase': _bool('Erase instead of painting'),
        'target': _enum(['pixels', 'mask']),
        'layer_id': _layerSchema,
      },
      required: ['points', 'size'],
      run: _paint,
    ),
    McpTool(
      name: 'clone_stamp',
      title: 'Clone stamp',
      description:
          'Paints pixels copied from around the source point along the '
          'points: the first point gets the source place, the rest keeps the '
          'same distance. Good for small spots and repeating texture. On a '
          'Texture layer of frequency_separation it copies skin or fabric '
          'detail without changing the colours.',
      properties: {
        'source': {
          'type': 'array',
          'description': '[x, y] to copy from',
          'items': {'type': 'number'},
          'minItems': 2,
          'maxItems': 2,
        },
        'points': _points('Path of the brush'),
        'size': _num('Diameter in pixels', 1, 2000),
        'hardness': _num('0 soft .. 1 hard (default 0.5)', 0, 1),
        'opacity': _num('0..1', 0, 1),
        'all_layers': _bool('Copy what is visible, not only this layer'),
        'layer_id': _layerSchema,
      },
      required: ['source', 'points', 'size'],
      run: _cloneStamp,
    ),
    McpTool(
      name: 'frequency_separation',
      title: 'Frequency separation',
      description:
          'Splits a raster layer into a group with "Tone" (blurred colours '
          'and light) and "Texture" (fine detail) that look the same '
          'together. Even out blotches on Tone with blur or painting inside a '
          'selection; repair detail on Texture with clone_stamp. The original '
          'stays below, hidden.',
      properties: {
        'radius': _num('Detail finer than this goes to Texture', 0.5, 100),
        'layer_id': _layerSchema,
      },
      required: ['radius'],
      run: _separate,
    ),
    McpTool(
      name: 'generate_image',
      title: 'Generate image',
      description:
          'Makes a picture from a text prompt with a model on this device and '
          'puts it on a new layer: into the selection if there is one, else '
          'fitted into the canvas. For a new picture call new_document first. '
          'Write the prompt in English, the model knows no other language. '
          'fast: one step, 512x512. quality: SD-Turbo, follows the shape of '
          'the area, for computers with about 9 GB of free memory. Takes from seconds to a few minutes.',
      properties: {
        'prompt': _str('What to show, in English'),
        'model': _enum([for (final m in GeneratorModel.values) m.name]),
        'seed': _num('The same seed gives the same picture'),
        'steps': _num('1 to 8, only for quality (default 4)', 1, 8),
        'download': _bool(
          'Download the model if it is missing (fast: '
          '${GeneratorModel.fast.megabytes} MB, quality: '
          '${GeneratorModel.quality.megabytes} MB). Ask the user first. It can '
          'take several calls until the model is there.',
        ),
      },
      required: ['prompt'],
      run: _generate,
    ),
    McpTool(
      name: 'replace_background',
      title: 'Replace background',
      description:
          'Cuts out what is selected on a raster layer (or what its mask '
          'shows) and puts a new background behind it, on separate layers. '
          'Select the subject and use modify_selection refine_edges first. '
          'layer: takes the picture of background_layer_id (see add_image), '
          'scaled to cover the canvas. blurred_photo: the photo itself, '
          'without the subject and blurred. The original stays below, hidden.',
      properties: {
        'kind': _enum(['color', 'layer', 'blurred_photo', 'transparent']),
        'color': _str('Colour like #FFFFFF, for kind color'),
        'background_layer_id': _str('Raster layer, for kind layer'),
        'blur': _num('Blur radius of the background', 0, 100),
        'match_light': _num(
          '0..1: light and warmth of the subject follow the background '
          '(default 0.5 for kind layer, else 0)',
          0,
          1,
        ),
        'clean_edges': _bool(
          'Take the old background out of hair and soft edges (default true)',
        ),
        'layer_id': _layerSchema,
      },
      required: ['kind'],
      run: _replaceBackground,
    ),
    McpTool(
      name: 'fill',
      title: 'Fill with colour',
      description:
          'Fills the selection, or the whole layer without a selection, with '
          'a colour. With delete true removes the selected pixels instead.',
      properties: {
        'color': _str('Colour like #FF8800'),
        'opacity': _num('0..1', 0, 1),
        'delete': _bool('Delete the selected pixels'),
        'layer_id': _layerSchema,
      },
      run: _fill,
    ),
    McpTool(
      name: 'transform',
      title: 'Move, scale, rotate, distort',
      description:
          'Transforms the selected pixels, or the whole layer without a '
          'selection, around their centre. The mask goes along when it is '
          'linked (set_layer mask_linked). With corners the content is '
          'stretched between four points instead (perspective).',
      properties: {
        'layer_id': _layerSchema,
        'dx': _num('Move right by pixels'),
        'dy': _num('Move down by pixels'),
        'scale_x': _num('1 = unchanged, negative mirrors', -20, 20),
        'scale_y': _num('1 = unchanged, negative mirrors', -20, 20),
        'rotate': _num('Degrees clockwise', -360, 360),
        'corners': _points(
          'New places of the top left, top right, bottom right and bottom '
          'left corner of the content; replaces the other values',
        ),
        'target': _enum(['pixels', 'mask']),
      },
      run: _transform,
    ),
    McpTool(
      name: 'add_text',
      title: 'Add text',
      description: 'Adds a text layer. x, y is the top left corner.',
      properties: {
        'text': _str('The text'),
        'x': _num('Left'),
        'y': _num('Top'),
        'size': _num('Font size in pixels', 4, 2000),
        'color': _str('Colour like #FFFFFF'),
        'bold': _bool('Bold'),
        'italic': _bool('Italic'),
      },
      required: ['text', 'x', 'y', 'size'],
      run: _addText,
    ),
    McpTool(
      name: 'crop',
      title: 'Crop canvas',
      description:
          'Crops the canvas to a rectangle, or extends it when the rectangle '
          'reaches past the edge. Removed parts stay in the layers.',
      properties: {
        'x': _num('Left'),
        'y': _num('Top'),
        'width': _num('Width', 1, 8192),
        'height': _num('Height', 1, 8192),
      },
      required: ['x', 'y', 'width', 'height'],
      run: _crop,
    ),
    McpTool(
      name: 'undo',
      title: 'Undo',
      description: 'Takes back the last steps, or repeats them with redo.',
      properties: {
        'steps': _num('Number of steps (default 1)', 1, 15),
        'redo': _bool('Redo instead of undo'),
      },
      run: _undo,
    ),
  ];

  Future<McpToolResult> _viewCanvas(Map<String, dynamic> a) async {
    final doc = c.doc;
    final hasRegion = ['x', 'y', 'width', 'height'].any(a.containsKey);
    var region = Rect.fromLTWH(
      0,
      0,
      doc.width.toDouble(),
      doc.height.toDouble(),
    );
    if (hasRegion) {
      region = Rect.fromLTWH(
        _d(a, 'x', 0),
        _d(a, 'y', 0),
        _d(a, 'width'),
        _d(a, 'height'),
      ).intersect(region);
      if (region.width < 1 || region.height < 1) {
        throw McpToolError(
          'The region is outside the ${doc.width}×${doc.height} canvas.',
        );
      }
    }
    final x = region.left.floor(), y = region.top.floor();
    final w = math.max(1, region.right.ceil() - x);
    final h = math.max(1, region.bottom.ceil() - y);
    final maxSize = _d(a, 'max_size', 1024).round().clamp(64, 1600);
    final img.Image source;
    if (a['layer_id'] != null) {
      final layer = _layer(a);
      if (!layer.hasPixels) {
        throw McpToolError('Layer "${layer.name}" has no pixels of its own.');
      }
      source = layer.image;
    } else {
      source = c.edgeSource;
    }
    final overlay = a['show_selection'] == true && c.hasSelection
        ? c.selection
        : null;
    final (bytes, outW, outH) = await _encode(
      source,
      overlay,
      x,
      y,
      w,
      h,
      maxSize,
    );
    return McpToolResult([
      {'type': 'image', 'mimeType': 'image/jpeg', 'data': base64Encode(bytes)},
      {
        'type': 'text',
        'text':
            'Image $outW×$outH shows document area x=$x y=$y width=$w '
            'height=$h. document_x = $x + image_x * '
            '${(w / outW).toStringAsFixed(4)}, document_y = $y + image_y * '
            '${(h / outH).toStringAsFixed(4)}.',
      },
    ]);
  }

  static Future<(Uint8List, int, int)> _encode(
    img.Image source,
    SelectionMask? overlay,
    int x,
    int y,
    int w,
    int h,
    int maxSize,
  ) => Isolate.run(() {
    var view = cropWindow(source, 0, 0, x, y, w, h);
    final b = view.getBytes(order: img.ChannelOrder.rgba);
    for (var yy = 0, o = 0; yy < h; yy++) {
      for (var xx = 0; xx < w; xx++, o += 4) {
        // JPEG has no transparency: show a light checkerboard.
        final al = b[o + 3];
        if (al < 255) {
          final back = ((xx ~/ 12 + yy ~/ 12).isEven ? 235 : 205) * (255 - al);
          for (var k = 0; k < 3; k++) {
            b[o + k] = (b[o + k] * al + back) ~/ 255;
          }
          b[o + 3] = 255;
        }
        if (overlay != null) {
          final t = (255 - overlay.alphaAt(x + xx, y + yy)) * 0.55 / 255;
          b[o] = (b[o] + (255 - b[o]) * t).round();
          b[o + 1] = (b[o + 1] * (1 - t)).round();
          b[o + 2] = (b[o + 2] * (1 - t)).round();
        }
      }
    }
    view = img.Image.fromBytes(
      width: w,
      height: h,
      bytes: b.buffer,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
    final longest = math.max(w, h);
    // Small regions are enlarged so that edges can be judged.
    final scale = longest > maxSize
        ? maxSize / longest
        : math.min(4.0, maxSize / longest);
    if ((scale - 1).abs() > 0.01) {
      view = img.copyResize(
        view,
        width: math.max(1, (w * scale).round()),
        height: math.max(1, (h * scale).round()),
        interpolation: scale < 1
            ? img.Interpolation.average
            : img.Interpolation.linear,
      );
    }
    return (img.encodeJpg(view, quality: 88), view.width, view.height);
  });

  Future<McpToolResult> _selectObject(Map<String, dynamic> a) async {
    _notBusy();
    final points = _pointList(a['points'], 'points');
    final mode = _mode(a);
    for (final p in points) {
      if (p.dx < 0 || p.dy < 0 || p.dx >= c.doc.width || p.dy >= c.doc.height) {
        throw McpToolError('Point ${p.dx}, ${p.dy} is outside the canvas.');
      }
    }
    SelectionMask? all;
    for (final p in points) {
      final m = await c.aiAt(p);
      if (m == null) continue;
      if (all == null) {
        all = m.clone();
      } else {
        all.combineWith(m, SelectionCombine.add);
      }
    }
    if (all == null || all.isEmpty) {
      throw const McpToolError('No object found there. Try another point.');
    }
    c.setSelection(all, applyFeather: false, mode: mode);
    return _selectionResult({'engine': c.aiStatus});
  }

  Future<McpToolResult> _selectShape(Map<String, dynamic> a) async {
    _notBusy();
    final w = c.doc.width, h = c.doc.height;
    Rect rect() =>
        Rect.fromLTWH(_d(a, 'x'), _d(a, 'y'), _d(a, 'width'), _d(a, 'height'));
    final mask = switch (a['shape']) {
      'rectangle' => SelectionMask.rectangle(w, h, rect()),
      'ellipse' => SelectionMask.ellipse(w, h, rect()),
      'polygon' => SelectionMask.polygon(
        w,
        h,
        _pointList(a['points'], 'points', min: 3),
      ),
      _ => throw const McpToolError(
        '"shape" must be rectangle, ellipse or polygon.',
      ),
    };
    final feather = _d(a, 'feather', 0).round();
    if (feather > 0) mask.feather(feather);
    c.setSelection(mask, applyFeather: false, mode: _mode(a));
    return _selectionResult();
  }

  Future<McpToolResult> _selectByColor(Map<String, dynamic> a) async {
    _notBusy();
    final old = c.wandTolerance;
    c.wandTolerance = _d(a, 'tolerance', 48).clamp(0, 200);
    final mask = c.wandAt(Offset(_d(a, 'x'), _d(a, 'y')));
    c.wandTolerance = old;
    if (mask == null || mask.isEmpty) {
      throw const McpToolError('Nothing to select there.');
    }
    c.setSelection(mask, applyFeather: false, mode: _mode(a));
    return _selectionResult();
  }

  Future<McpToolResult> _modifySelection(Map<String, dynamic> a) async {
    _notBusy();
    final action = a['action'];
    switch (action) {
      case 'all':
        c.setSelection(
          SelectionMask.filled(c.doc.width, c.doc.height),
          applyFeather: false,
          mode: SelectionCombine.replace,
        );
      case 'none':
        c.clearSelection();
      case 'invert':
        c.invertSelection();
      case 'grow' || 'shrink' || 'feather' || 'close_gaps':
        _needSelection();
        final n = _d(a, 'amount').round();
        c.changeSelectionEdge(switch (action) {
          'grow' => SelectionChange.grow,
          'shrink' => SelectionChange.shrink,
          'close_gaps' => SelectionChange.closeGaps,
          _ => SelectionChange.feather,
        }, n);
      case 'refine_edges':
        _needSelection();
        final old = c.refineBand;
        c.refineBand = _d(a, 'amount', 0);
        final bool ok;
        try {
          ok = await c.refineSelectionEdgesAi();
        } finally {
          c.refineBand = old;
        }
        if (!ok) throw const McpToolError('The edges could not be refined.');
        return _selectionResult({'engine': c.refineLastEngine});
      case 'from_layer':
        if (!c.selectLayerShape()) {
          throw const McpToolError(
            'The active layer has no mask or transparent part.',
          );
        }
      default:
        throw McpToolError('Unknown action "$action".');
    }
    return _selectionResult();
  }

  Future<McpToolResult> _aiFill(Map<String, dynamic> a) async {
    _notBusy();
    _needSelection();
    _pixelLayer(a);
    if (!await c.aiFillSelection()) {
      throw McpToolError(c.fillNote ?? 'The fill did not work here.');
    }
    return McpToolResult.json({'done': true, 'engine': c.aiLastEngine});
  }

  Future<McpToolResult> _applyFilter(Map<String, dynamic> a) async {
    _notBusy();
    final kind = _oneOf(FilterKind.values, a['filter'], 'filter');
    final layer = _pixelLayer(a);
    if (!await c.applyFilterToActive(
      FilterSettings(
        kind: kind,
        radius: _d(a, 'radius', kind == FilterKind.sharpen ? 2 : 6),
        amount: _d(a, 'amount', 0.5).clamp(0, 1),
        colorAmount: _d(a, 'color_amount', 0.7).clamp(0, 1),
      ),
    )) {
      throw const McpToolError('The layer changed meanwhile. Try again.');
    }
    return _layerResult(layer);
  }

  Future<McpToolResult> _addLayer(Map<String, dynamic> a) async {
    _notBusy();
    final PhotoLayer layer;
    switch (a['kind']) {
      case 'empty':
        layer = c.addBlankLayer();
      case 'group':
        layer = c.addGroup();
      case 'adjustment':
        layer = c.addAdjustmentLayer(maskFromSelection: true);
        c.setEditTarget(EditTarget.pixels);
      case 'from_selection':
        _needSelection();
        _pixelLayer(const {});
        c.copySelectionToNewLayer();
        layer = c.activeLayer!;
      default:
        throw McpToolError('Unknown kind "${a['kind']}".');
    }
    if (a['name'] is String) c.renameLayer(layer.id, a['name'] as String);
    return _layerResult(layer);
  }

  Future<McpToolResult> _setAdjustment(Map<String, dynamic> a) async {
    final layer = _layer(a);
    final adjustment = layer.adjustment;
    if (adjustment == null) {
      throw McpToolError(
        '"${layer.name}" is not an adjustment layer. Create one with '
        'add_layer.',
      );
    }
    double get(String k, double old, double lo, double hi) =>
        _d(a, k, old).clamp(lo, hi);
    final t = adjustment.tone, l = adjustment.levels;
    final black = get('black_point', l.inBlack.toDouble(), 0, 250).round();
    final white = get('white_point', l.inWhite.toDouble(), 5, 255).round();
    if (white <= black) {
      throw const McpToolError('white_point must be above black_point.');
    }
    // everything is read before the first change, so an error changes nothing
    final colors = adjustment.colors.clone();
    for (final MapEntry(key: band, value: v) in _parts(
      a,
      'colors',
      ColorBand.values,
    ).entries) {
      final s = colors[band];
      s
        ..hue = _d(v, 'hue', s.hue).clamp(-180, 180)
        ..saturation = _d(v, 'saturation', s.saturation).clamp(0, 2)
        ..brightness = _d(v, 'brightness', s.brightness).clamp(-1, 1)
        ..contrast = _d(v, 'contrast', s.contrast).clamp(-1, 1);
    }
    final grading = adjustment.grading.clone();
    for (final MapEntry(key: range, value: v) in _parts(
      a,
      'grading',
      ToneRange.values,
    ).entries) {
      final s = grading[range];
      s
        ..hue = _d(v, 'hue', s.hue).clamp(0, 360)
        ..saturation = _d(v, 'saturation', s.saturation).clamp(0, 1)
        ..brightness = _d(v, 'brightness', s.brightness).clamp(-1, 1);
    }
    c.pushHistory();
    adjustment
      ..colors = colors
      ..grading = grading;
    t
      ..temperature = get('temperature', t.temperature, -1, 1)
      ..tint = get('tint', t.tint, -1, 1)
      ..exposure = get('exposure', t.exposure, -2, 2)
      ..brightness = get('brightness', t.brightness, -1, 1)
      ..contrast = get('contrast', t.contrast, -1, 1)
      ..highlights = get('highlights', t.highlights, -1, 1)
      ..shadows = get('shadows', t.shadows, -1, 1)
      ..saturation = get('saturation', t.saturation, 0, 2)
      ..hue = get('hue', t.hue, -180, 180);
    l
      ..inBlack = black
      ..inWhite = white
      ..gamma = get('gamma', l.gamma, 0.1, 3);
    c.notifyLayerPropertyChanged();
    return _layerResult(layer);
  }

  Future<McpToolResult> _setLayer(Map<String, dynamic> a) async {
    final layer = _layer(a);
    final blend = a['blend'] == null
        ? null
        : _oneOf(BlendMode.values, a['blend'], 'blend');
    final opacity = _d(a, 'opacity', layer.opacity).clamp(0.0, 1.0);
    if (a['active'] == true) _activate(layer);
    const properties = [
      'name',
      'visible',
      'locked',
      'opacity',
      'blend',
      'mask_enabled',
      'mask_linked',
    ];
    if (properties.any(a.containsKey)) {
      c.pushHistory();
      if (a['name'] is String) layer.name = a['name'] as String;
      if (a['visible'] is bool) layer.visible = a['visible'] as bool;
      if (a['locked'] is bool) layer.locked = a['locked'] as bool;
      if (a['mask_enabled'] is bool) {
        layer.maskEnabled = a['mask_enabled'] as bool;
      }
      if (a['mask_linked'] is bool) {
        layer.maskLinked = a['mask_linked'] as bool;
      }
      layer.opacity = opacity;
      if (blend != null) {
        layer.blend = blend;
        if (layer.isGroup) layer.passThrough = false;
      }
      c.notifyLayerPropertyChanged();
    }
    if (a['clipped_to_below'] is bool) {
      final v = a['clipped_to_below'] as bool;
      if (v && !c.canClip(layer)) {
        throw const McpToolError('There is no layer below to clip to.');
      }
      c.setLayerClipped(layer, v);
    }
    return _layerResult(layer);
  }

  Future<McpToolResult> _layerAction(Map<String, dynamic> a) async {
    _notBusy();
    final layer = _layer(a);
    if (layer.locked) throw McpToolError('Layer "${layer.name}" is locked.');
    _activate(layer);
    switch (a['action']) {
      case 'duplicate':
        c.duplicateActiveLayer();
      case 'delete':
        if (!c.canDeleteActive) {
          throw const McpToolError('The last layer cannot be deleted.');
        }
        c.deleteActiveLayer();
      case 'move_up':
        c.moveActiveLayer(1);
      case 'move_down':
        c.moveActiveLayer(-1);
      case 'merge_down':
        if (!c.canMergeActiveDown) {
          throw const McpToolError('This layer cannot be merged down.');
        }
        c.mergeActiveDown();
      case 'mask_from_selection':
        _needSelection();
        c.addLayerMask(layer, fromSelection: true);
        c.setEditTarget(EditTarget.pixels);
      case 'mask_invert' || 'mask_remove':
        if (layer.mask == null) {
          throw const McpToolError('The layer has no mask.');
        }
        a['action'] == 'mask_invert'
            ? c.invertLayerMask(layer)
            : c.removeLayerMask(layer);
      default:
        throw McpToolError('Unknown action "${a['action']}".');
    }
    return McpToolResult.json({
      'layers_bottom_to_top': [for (final l in c.doc.layers) _layerJson(l)],
    });
  }

  /// Runs [body] with brush settings that do not stick for the user.
  void _withBrush(Map<String, dynamic> a, void Function() body) {
    final old = (
      c.brushSize,
      c.brushHardness,
      c.brushOpacity,
      c.brushBlend,
      c.foregroundArgb,
    );
    c
      ..brushOpacity = _d(a, 'opacity', 1).clamp(0, 1)
      ..brushBlend = BlendMode.normal;
    if (a['size'] != null) c.brushSize = _d(a, 'size').clamp(1, 2000);
    if (a['hardness'] != null) c.brushHardness = _d(a, 'hardness').clamp(0, 1);
    if (a['color'] != null) c.foregroundArgb = _color(a['color'], 'color');
    try {
      body();
    } finally {
      c
        ..brushSize = old.$1
        ..brushHardness = old.$2
        ..brushOpacity = old.$3
        ..brushBlend = old.$4
        ..foregroundArgb = old.$5
        ..pingView();
    }
  }

  Future<McpToolResult> _paint(Map<String, dynamic> a) async {
    _notBusy();
    final points = _pointList(a['points'], 'points');
    final erase = a['erase'] == true;
    if (!erase && a['color'] == null) {
      throw const McpToolError('Pass "color", or "erase": true.');
    }
    final PhotoLayer layer;
    if (a['target'] == 'mask') {
      layer = _layer(a);
      if (layer.locked) throw McpToolError('Layer "${layer.name}" is locked.');
      if (layer.mask == null) {
        throw const McpToolError(
          'The layer has no mask. Use layer_action mask_from_selection.',
        );
      }
      c.editMaskOf(layer);
    } else {
      layer = _pixelLayer(a);
    }
    _withBrush(
      a,
      () => c.commitBrushStroke(
        points,
        List.filled(points.length, 1.0),
        erase: erase,
      ),
    );
    if (c.isEditingMask) c.setEditTarget(EditTarget.pixels);
    return _layerResult(layer);
  }

  Future<McpToolResult> _cloneStamp(Map<String, dynamic> a) async {
    _notBusy();
    final source = _pointList([a['source']], 'source').first;
    final points = _pointList(a['points'], 'points');
    final layer = _pixelLayer(a);
    final old = (c.stampSource, c.stampDelta, c.stampAligned, c.stampAllLayers);
    c
      ..stampSource = source
      ..stampDelta = null
      ..stampAligned = false
      ..stampAllLayers = a['all_layers'] == true;
    var done = false;
    try {
      _withBrush({
        ...a,
        'hardness': a['hardness'] ?? 0.5,
      }, () => done = c.commitCloneStroke(points, const []));
    } finally {
      c
        ..stampSource = old.$1
        ..stampDelta = old.$2
        ..stampAligned = old.$3
        ..stampAllLayers = old.$4;
    }
    if (!done) throw const McpToolError('Nothing could be stamped here.');
    return _layerResult(layer);
  }

  Future<McpToolResult> _separate(Map<String, dynamic> a) async {
    _notBusy();
    _pixelLayer(a);
    final group = await c.separateActiveLayer(_d(a, 'radius').clamp(0.5, 100));
    if (group == null) {
      throw const McpToolError('The layer changed meanwhile. Try again.');
    }
    return _layerResult(group);
  }

  Future<McpToolResult> _generate(Map<String, dynamic> a) async {
    _notBusy();
    final prompt = '${a['prompt'] ?? ''}'.trim();
    if (prompt.isEmpty) throw const McpToolError('Pass a "prompt".');
    final model = a['model'] == null
        ? GeneratorModel.fast
        : _oneOf(GeneratorModel.values, a['model'], 'model');
    if (c.generateOverride == null && !await model.downloaded()) {
      if (a['download'] != true) {
        throw McpToolError(
          'The "${model.name}" model is not on this device. Ask the user, '
          'then pass "download": true (${model.megabytes} MB).',
        );
      }
      // Longer than a client waits for an answer: it asks again.
      final ok = await model
          .download()
          .then<bool?>((ok) => ok)
          .timeout(const Duration(seconds: 40), onTimeout: () => null);
      if (ok == null) {
        return McpToolResult.json({
          'status': 'downloading',
          'percent': (model.downloadProgress.value * 100).round(),
          'next':
              'Nothing was generated yet. Call again with the same '
              'arguments to wait on.',
        });
      }
      if (!ok) {
        throw const McpToolError(
          'The download failed. Check the connection and try again.',
        );
      }
      _notBusy();
    }
    final watch = Stopwatch()..start();
    final PhotoLayer? layer;
    try {
      layer = await c.generateLayer(
        prompt,
        model: model,
        seed: (a['seed'] as num?)?.toInt(),
        steps: model.freeSize
            ? (a['steps'] as num?)?.toInt().clamp(1, 8)
            : null,
      );
    } catch (e) {
      throw McpToolError('The model failed: $e');
    }
    if (layer == null) {
      throw const McpToolError('The canvas changed meanwhile. Try again.');
    }
    return McpToolResult.json({
      'layer': _layerJson(layer),
      'model': model.name,
      'seconds': watch.elapsedMilliseconds / 1000,
    });
  }

  Future<McpToolResult> _replaceBackground(Map<String, dynamic> a) async {
    _notBusy();
    final kind = switch (a['kind']) {
      'color' => BackgroundKind.color,
      'layer' => BackgroundKind.picture,
      'blurred_photo' => BackgroundKind.blurredPhoto,
      'transparent' => BackgroundKind.transparent,
      _ => throw McpToolError('Unknown kind "${a['kind']}".'),
    };
    PhotoLayer? behind;
    if (kind == BackgroundKind.picture) {
      behind = c.doc.layerById('${a['background_layer_id']}');
      if (behind == null || behind.kind != LayerKind.raster) {
        throw const McpToolError(
          'Pass "background_layer_id" of a raster layer.',
        );
      }
    }
    _pixelLayer(a);
    if (behind != null && identical(behind, c.activeLayer)) {
      throw const McpToolError('Subject and background are the same layer.');
    }
    if (c.subjectAlpha() == null) {
      throw const McpToolError('Select the subject first.');
    }
    final subject = await c.replaceActiveBackground(
      BackgroundSettings(
        kind: kind,
        argb: a['color'] == null ? 0xFFFFFFFF : _color(a['color'], 'color'),
        blur: _d(
          a,
          'blur',
          kind == BackgroundKind.blurredPhoto ? 18 : 0,
        ).clamp(0, 100),
        cleanEdges: a['clean_edges'] != false,
        match: _d(
          a,
          'match_light',
          kind == BackgroundKind.picture ? 0.5 : 0,
        ).clamp(0, 1),
      ),
      picture: behind?.image,
    );
    if (subject == null) {
      throw const McpToolError('The layer changed meanwhile. Try again.');
    }
    return _layerResult(subject);
  }

  Future<McpToolResult> _fill(Map<String, dynamic> a) async {
    _notBusy();
    final layer = _pixelLayer(a);
    if (a['delete'] == true) {
      _needSelection();
      c.deleteSelection();
    } else {
      if (a['color'] == null) throw const McpToolError('Pass "color".');
      _withBrush(a, c.fillSelectionWithForeground);
    }
    return _layerResult(layer);
  }

  Future<McpToolResult> _transform(Map<String, dynamic> a) async {
    _notBusy();
    final dx = _d(a, 'dx', 0), dy = _d(a, 'dy', 0);
    final sx = _d(a, 'scale_x', 1), sy = _d(a, 'scale_y', 1);
    final angle = _d(a, 'rotate', 0) * math.pi / 180;
    if (sx == 0 || sy == 0) throw const McpToolError('Scale cannot be 0.');
    final corners = a['corners'] == null
        ? null
        : _pointList(a['corners'], 'corners', min: 4);
    if (corners != null && (corners.length != 4 || !quadIsConvex(corners))) {
      throw const McpToolError('"corners" must be four corners in order.');
    }
    final layer = _layer(a);
    final mask = a['target'] == 'mask';
    if (mask && (layer.mask == null || layer.maskLinked && layer.hasPixels)) {
      throw McpToolError(
        layer.mask == null
            ? 'The layer has no mask.'
            : 'The mask is linked. Use set_layer with mask_linked false first.',
      );
    }
    if (layer.locked || !layer.hasPixels && layer.mask == null) {
      throw McpToolError('Layer "${layer.name}" cannot be transformed.');
    }
    _activate(layer);
    c.setEditTarget(mask ? EditTarget.mask : EditTarget.pixels);
    final started = c.beginTransform(_grabPoint());
    if (!started) {
      c.setEditTarget(EditTarget.pixels);
      throw McpToolError(
        c.transformRefusal ??
            'Nothing to transform: the layer has no pixels in the selection, '
                'or its mask is the same everywhere.',
      );
    }
    final frame = c.floatingSrcRect;
    final centre = frame.center;
    final cosA = math.cos(angle), sinA = math.sin(angle);
    c.setTransformQuad(
      corners ??
          [
            for (final p in c.transformQuad)
              () {
                final v = p - centre;
                final x = v.dx * sx, y = v.dy * sy;
                return centre +
                    Offset(x * cosA - y * sinA + dx, x * sinA + y * cosA + dy);
              }(),
          ],
    );
    c.commitTransform();
    c.setEditTarget(EditTarget.pixels);
    return _layerResult(layer);
  }

  /// A transform starts with a grab, which must hit the selection.
  Offset _grabPoint() {
    if (!c.hasSelection) return Offset.zero;
    final s = c.selection!;
    var best = 0, at = 0;
    for (var i = 0; i < s.alpha.length; i++) {
      if (s.alpha[i] > best) {
        best = s.alpha[i];
        at = i;
        if (best == 255) break;
      }
    }
    return Offset((at % c.doc.width) + 0.5, (at ~/ c.doc.width) + 0.5);
  }

  Future<McpToolResult> _addText(Map<String, dynamic> a) async {
    _notBusy();
    final data = TextLayerData(
      text: '${a['text']}',
      x: _d(a, 'x'),
      y: _d(a, 'y'),
      fontSize: _d(a, 'size').clamp(4, 2000),
      argb: a['color'] == null ? 0xFFFFFFFF : _color(a['color'], 'color'),
      bold: a['bold'] == true,
      italic: a['italic'] == true,
    );
    if (data.text.trim().isEmpty) throw const McpToolError('Text is empty.');
    final image = await c.renderTextImage(data);
    return _layerResult(c.addTextLayer(data, image));
  }

  Future<McpToolResult> _crop(Map<String, dynamic> a) async {
    _notBusy();
    final rect = Rect.fromLTWH(
      _d(a, 'x'),
      _d(a, 'y'),
      _d(a, 'width').clamp(1, 8192),
      _d(a, 'height').clamp(1, 8192),
    );
    await c.cropTo(rect);
    return McpToolResult.json({'width': c.doc.width, 'height': c.doc.height});
  }

  Future<McpToolResult> _undo(Map<String, dynamic> a) async {
    _notBusy();
    final redo = a['redo'] == true;
    final steps = _d(a, 'steps', 1).round().clamp(1, 15);
    var done = 0;
    while (done < steps && (redo ? c.canRedo : c.canUndo)) {
      redo ? c.redo() : c.undo();
      done++;
    }
    if (done == 0) {
      throw McpToolError(redo ? 'Nothing to redo.' : 'Nothing to undo.');
    }
    return McpToolResult.json({
      'steps': done,
      'layers_bottom_to_top': [for (final l in c.doc.layers) _layerJson(l)],
      'selection': _selectionInfo(),
    });
  }
}
