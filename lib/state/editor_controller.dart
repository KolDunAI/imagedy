import 'dart:async';
import 'dart:math' as math;
import 'dart:ui'
    show
        Canvas,
        Color,
        FontStyle,
        FontWeight,
        ImageByteFormat,
        Offset,
        ParagraphBuilder,
        ParagraphConstraints,
        ParagraphStyle,
        PictureRecorder,
        Rect,
        TextStyle;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:pasteboard/pasteboard.dart';

import '../ai/edge_refiner.dart';
import '../ai/image_generator.dart';
import '../ai/lama_inpainter.dart';
import '../ai/mobile_sam_segmenter.dart';
import '../ai/sam2_segmenter.dart';
import '../engine/adjustments.dart';
import '../engine/background.dart';
import '../engine/blend.dart';
import '../engine/paint_ops.dart';
import '../engine/filters.dart';
import '../engine/retouch.dart';
import '../engine/selection.dart';
import 'brush_prefs.dart';
import '../engine/transform_ops.dart';
import '../model/document.dart';

/// Tool types: the quick-tools dock shows the tools of the active tool's
/// group (plus "cancel tool"); with no tool it shows the last used tool of
/// every group.
enum ToolGroup {
  move('Move', ToolType.move),
  select('Select', ToolType.rectSelect),
  brush('Brush', ToolType.brush),
  fill('Fill', ToolType.fill),
  text('Text', ToolType.text);

  const ToolGroup(this.label, this.defaultTool);
  final String label;
  final ToolType defaultTool;

  List<ToolType> get tools => [
    for (final t in ToolType.values)
      if (t.group == this) t,
  ];
}

enum ToolType {
  /// No tool: one-finger / left-button drag pans the view.
  none,
  move,

  /// Scale, rotate, distort, perspective: a frame with handles.
  transform,
  crop,
  brush,
  eraser,

  /// Copies pixels from a sampled place (retouching).
  cloneStamp,
  gradient,
  fill,
  aiFill,
  eyedropper,
  rectSelect,
  ellipseSelect,
  lassoSelect,
  polygonLasso,
  magneticLasso,
  wandSelect,
  aiSelect,

  /// Smart select: draws a basic shape (lasso / ellipse / rectangle) then
  /// automatically refines its edges using the chosen AI model.
  autoRefineSelect,
  text;

  ToolGroup? get group => switch (this) {
    ToolType.none => null,
    ToolType.move || ToolType.transform || ToolType.crop => ToolGroup.move,
    ToolType.brush ||
    ToolType.eraser ||
    ToolType.cloneStamp ||
    ToolType.eyedropper => ToolGroup.brush,
    ToolType.fill || ToolType.gradient || ToolType.aiFill => ToolGroup.fill,
    ToolType.text => ToolGroup.text,
    _ => ToolGroup.select,
  };

  String get label => switch (this) {
    ToolType.none => 'No tool',
    ToolType.move => 'Move / Pan',
    ToolType.transform => 'Transform',
    ToolType.crop => 'Crop',
    ToolType.brush => 'Brush',
    ToolType.eraser => 'Eraser',
    ToolType.cloneStamp => 'Clone stamp',
    ToolType.gradient => 'Gradient',
    ToolType.fill => 'Fill (bucket)',
    ToolType.aiFill => 'AI fill (selection)',
    ToolType.eyedropper => 'Color picker',
    ToolType.rectSelect => 'Rectangle select',
    ToolType.ellipseSelect => 'Ellipse select',
    ToolType.lassoSelect => 'Lasso',
    ToolType.polygonLasso => 'Polygonal lasso',
    ToolType.magneticLasso => 'Magnetic lasso',
    ToolType.wandSelect => 'Magic wand',
    ToolType.aiSelect => 'AI select (tap object)',
    ToolType.autoRefineSelect => 'Smart select',
    ToolType.text => 'Text',
  };

  /// One-letter keyboard shortcut (B/G/T/...), null when none.
  String? get shortcut => switch (this) {
    ToolType.move => 'V',
    ToolType.crop => 'C',
    ToolType.brush => 'B',
    ToolType.eraser => 'E',
    ToolType.gradient => 'G',
    ToolType.fill => 'K',
    ToolType.eyedropper => 'I',
    ToolType.rectSelect => 'M',
    ToolType.text => 'T',
    ToolType.wandSelect => 'W',
    _ => null,
  };

  bool get isLasso =>
      this == ToolType.lassoSelect ||
      this == ToolType.polygonLasso ||
      this == ToolType.magneticLasso;

  /// Tools that create selections (they get the boolean-mode buttons).
  bool get isSelection =>
      isLasso ||
      this == ToolType.rectSelect ||
      this == ToolType.ellipseSelect ||
      this == ToolType.wandSelect ||
      this == ToolType.aiSelect ||
      this == ToolType.autoRefineSelect;
}

/// Where a gradient preset stop takes its colour from.
enum StopSource { fixed, primary, secondary, primaryClear, secondaryClear }

/// One stop of a [GradientPreset]. Dynamic sources resolve against the
/// current primary/secondary colours every time the gradient is used, so
/// the default presets follow colour changes and swaps.
class PresetStop {
  const PresetStop(this.pos, this.source, [this.argb = 0]);
  const PresetStop.fixed(this.pos, this.argb) : source = StopSource.fixed;
  final double pos;
  final StopSource source;
  final int argb;

  int resolve(int primary, int secondary) => switch (source) {
    StopSource.fixed => argb,
    StopSource.primary => primary,
    StopSource.secondary => secondary,
    StopSource.primaryClear => primary & 0x00FFFFFF,
    StopSource.secondaryClear => secondary & 0x00FFFFFF,
  };
}

/// Named gradient preset (any number of stops).
class GradientPreset {
  const GradientPreset(this.name, this.stops);
  final String name;
  final List<PresetStop> stops;

  /// Uses the primary/secondary colours (shown first, "default" presets).
  bool get isDynamic => stops.any((s) => s.source != StopSource.fixed);

  List<GradientStop> resolve(int primary, int secondary) => [
    for (final s in stops) (pos: s.pos, argb: s.resolve(primary, secondary)),
  ];
}

/// Что сейчас рисуем: сами пиксели слоя или его маску.
enum EditTarget { pixels, mask }

/// Which engine produces the AI fill of a selection.
enum FillEngine {
  none, // quick built-in fill (no network)
  lama, // LaMa — continues existing texture (good for fabric, grass, …)
}

/// Which AI model to use for selection / edge refinement.
enum SelectionModel {
  mobileSam, // быстрая встроенная MobileSAM (28+16 МБ, бандлится)
  sam2, // точная SAM 2 Hiera Base+ (~130 МБ скачивание)
  none, // без модели — встроенный умный отбор (region growing)
}

/// Central editor state (design guide: plain ChangeNotifier held above
/// the tree so it survives rotation/resize). Owns the document, tools
/// settings, selection, view transform and a snapshot-based undo stack.
/// How [EditorController.changeSelectionEdge] moves the edge.
enum SelectionChange { grow, shrink, feather, closeGaps }

/// Place of a moved layer relative to another one (see
/// [EditorController.moveLayers]); into = at the top of a group.
enum LayerPlace { above, below, into }

class EditorController extends ChangeNotifier {
  EditorController({PhotoDocument? initial}) {
    doc = initial ?? PhotoDocument.demo();
    activeLayerId = doc.layers.last.id;
    // Warm the AI model in the background; failure falls back silently
    // to the pure-Dart smart select.
    _segmenter.init().then((ok) {
      aiReady = ok;
      aiStatus = ok
          ? 'MobileSAM ready'
          : 'MobileSAM unavailable — smart select active';
      notifyListeners();
      _initCompleter.complete(ok);
    });
    // SAM 2 initialises in parallel; user can switch to it for better accuracy.
    _sam2.init().then((ok) {
      sam2Ready = ok;
      sam2Status = ok ? 'SAM 2 ready' : 'SAM 2 unavailable — MobileSAM active';
      notifyListeners();
    });
  }

  late PhotoDocument doc;
  String activeLayerId = '';

  ToolType tool = ToolType.none;

  /// Last used tool of every group (the idle dock shows these).
  final Map<ToolGroup, ToolType> lastOfGroup = {
    for (final g in ToolGroup.values) g: g.defaultTool,
  };

  /// Tool for [g]: the last one used.
  ToolType lastTool(ToolGroup g) => lastOfGroup[g] ?? g.defaultTool;

  /// Put the tool away: the dock shows one tool of every group again.
  void cancelTool() => setTool(ToolType.none);
  SelectionMask? selection;
  SelectionCombine selectionCombine = SelectionCombine.replace;

  // --- Tool settings -------------------------------------------------------
  static const int defaultPrimary = 0xFF000000;
  static const int defaultSecondary = 0xFFFFFFFF;

  /// Primary (foreground) colour: brush, fill, text, gradient start.
  int foregroundArgb = defaultPrimary;

  /// Secondary (background) colour: gradient end, swap target.
  int backgroundArgb = defaultSecondary;
  double brushSize = 24; // diameter px in document coords
  double brushOpacity = 1;
  double brushHardness = 0.8;
  BlendMode brushBlend = BlendMode.normal;

  GradientKind gradientKind = GradientKind.linear;
  BlendMode gradientBlend = BlendMode.normal;
  double gradientOpacity = 1;

  /// Index into [gradientPresets] of the gradient the tool paints.
  int gradientPresetIndex = 0;

  /// Paint the preset in reverse (end colour at the drag start).
  bool gradientReversed = false;

  /// Gradient presets. The first ones are built from the two selected
  /// colours, the rest are fixed palettes.
  static const List<GradientPreset> gradientPresets = [
    GradientPreset('Primary → Secondary', [
      PresetStop(0, StopSource.primary),
      PresetStop(1, StopSource.secondary),
    ]),
    GradientPreset('Primary → Transparent', [
      PresetStop(0, StopSource.primary),
      PresetStop(1, StopSource.primaryClear),
    ]),
    GradientPreset('Secondary → Transparent', [
      PresetStop(0, StopSource.secondary),
      PresetStop(1, StopSource.secondaryClear),
    ]),
    GradientPreset('Primary → Secondary → Primary', [
      PresetStop(0, StopSource.primary),
      PresetStop(0.5, StopSource.secondary),
      PresetStop(1, StopSource.primary),
    ]),
    GradientPreset('Black → White', [
      PresetStop.fixed(0, 0xFF000000),
      PresetStop.fixed(1, 0xFFFFFFFF),
    ]),
    GradientPreset('Sunset', [
      PresetStop.fixed(0, 0xFF2B1055),
      PresetStop.fixed(0.45, 0xFFD53369),
      PresetStop.fixed(1, 0xFFFFC371),
    ]),
    GradientPreset('Ocean', [
      PresetStop.fixed(0, 0xFF0B3866),
      PresetStop.fixed(0.5, 0xFF1D8CB5),
      PresetStop.fixed(1, 0xFF9BE7F5),
    ]),
    GradientPreset('Forest', [
      PresetStop.fixed(0, 0xFF0F2A1D),
      PresetStop.fixed(0.55, 0xFF2E7D32),
      PresetStop.fixed(1, 0xFFC5E17A),
    ]),
    GradientPreset('Fire', [
      PresetStop.fixed(0, 0xFF5B0E0E),
      PresetStop.fixed(0.4, 0xFFE53935),
      PresetStop.fixed(0.75, 0xFFFF9800),
      PresetStop.fixed(1, 0xFFFFEB3B),
    ]),
    GradientPreset('Lavender', [
      PresetStop.fixed(0, 0xFF4A2C82),
      PresetStop.fixed(1, 0xFFE3C9F5),
    ]),
    GradientPreset('Chrome', [
      PresetStop.fixed(0, 0xFF2F3337),
      PresetStop.fixed(0.3, 0xFFE8ECEF),
      PresetStop.fixed(0.5, 0xFF7A8288),
      PresetStop.fixed(0.7, 0xFFF5F7F8),
      PresetStop.fixed(1, 0xFF3B4045),
    ]),
    GradientPreset('Rainbow', [
      PresetStop.fixed(0, 0xFFFF1744),
      PresetStop.fixed(0.2, 0xFFFF9100),
      PresetStop.fixed(0.4, 0xFFFFEA00),
      PresetStop.fixed(0.6, 0xFF00E676),
      PresetStop.fixed(0.8, 0xFF2979FF),
      PresetStop.fixed(1, 0xFFD500F9),
    ]),
  ];

  GradientPreset get gradientPreset => gradientPresets[gradientPresetIndex];

  /// Stops of [preset] resolved with the current colours (+ reverse).
  List<GradientStop> stopsFor(GradientPreset preset, {bool? reversed}) {
    final stops = preset.resolve(foregroundArgb, backgroundArgb);
    if (!(reversed ?? gradientReversed)) return stops;
    return [for (final s in stops.reversed) (pos: 1 - s.pos, argb: s.argb)];
  }

  /// Stops the gradient tool paints with.
  List<GradientStop> get gradientStops => stopsFor(gradientPreset);

  void setGradientPreset(int index) {
    gradientPresetIndex = index.clamp(0, gradientPresets.length - 1);
    notifyListeners();
  }

  void setGradientReversed(bool v) {
    gradientReversed = v;
    notifyListeners();
  }

  double wandTolerance = 48; // 0..200 colour distance
  double smartTolerance = 64;
  int featherRadius = 0; // px applied to new selections

  /// Magnetic lasso: search radius for edges ("width") and distance
  /// between automatic anchors ("frequency"), both in document pixels.
  int magneticWidth = 10;
  int magneticFrequency = 40;

  /// Last used lasso variant: the dock's lasso button shows and selects it.
  ToolType lastLasso = ToolType.lassoSelect;

  /// Selection tool the merged "Select" dock button activates (the last
  /// selection tool used).
  ToolType lastSelectionTool = ToolType.rectSelect;

  /// Base shape for [ToolType.autoRefineSelect]: the shape the user draws
  /// before the AI refines its edges.
  ///
  /// lasso — freehand loop, ellipse — oval, rectangle — box.
  ToolType autoRefineShape = ToolType.ellipseSelect;

  void setAutoRefineShape(ToolType v) {
    autoRefineShape = v;
    notifyListeners();
  }

  // --- View transform ------------------------------------------------------
  double viewScale = 1;
  Offset viewOffset = Offset.zero;

  /// Point of the document under a point of the window; set by the canvas.
  Offset Function(Offset global)? globalToDoc;

  // --- AI ------------------------------------------------------------------
  final MobileSamSegmenter _segmenter = MobileSamSegmenter();
  final Sam2Segmenter _sam2 = Sam2Segmenter();
  bool aiReady = false;
  bool aiBusy = false;
  String aiStatus = 'Loading MobileSAM…';

  /// Выбранная модель для выделения и уточнения краев.
  SelectionModel selectionModel = SelectionModel.mobileSam;
  bool sam2Ready = false;

  /// SAM 2 components are currently being downloaded; gates the download
  /// button so it cannot be started twice.
  bool sam2Downloading = false;
  String sam2Status = 'SAM 2 not downloaded';
  String? refineLastEngine;

  /// Switch the selection model. Disposes the session of the model we
  /// leave, so only one ONNX session stays loaded at a time.
  void setSelectionModel(SelectionModel v) {
    selectionModel = v;
    if (v != SelectionModel.mobileSam) _segmenter.dispose();
    if (v != SelectionModel.sam2) _sam2.dispose();
    notifyListeners();
  }

  /// Download the SAM 2 Hiera Base+ components (encoder + decoder) once;
  /// afterwards they work offline. [onProgress] reports 0..1 across both files.
  Future<bool> downloadSam2Models({
    required void Function(double) onProgress,
  }) => Sam2Segmenter.download(onProgress: onProgress);

  /// (Re)initialise the SAM 2 session after its models were downloaded.
  /// Updates [sam2Ready]/[sam2Status] and returns whether SAM 2 is now ready.
  Future<bool> ensureSam2Ready() async {
    if (sam2Ready) return true;
    final ok = await _sam2.init();
    sam2Ready = ok;
    sam2Status = ok
        ? 'SAM 2 ready'
        : 'SAM 2 unavailable — ${_sam2.initError ?? 'see the log'}';
    notifyListeners();
    return ok;
  }

  final _InitCompleter _initCompleter = _InitCompleter();

  _InitCompleter get _completer => _initCompleter;

  // --- History / revisions -------------------------------------------------
  /// History entries. An entry with `doc == null` records only a selection
  /// change: the document at that point equals the one of the next state.
  final List<_HistoryEntry> _undoStack = [];
  final List<_HistoryEntry> _redoStack = [];
  static const _maxHistory = 15;

  /// Where the layers are: grows with every move / transform / crop and is
  /// restored by undo. An AI fill that ends later uses it to follow its
  /// layer (see [_movesSince]).
  _Geom _geom = _Geom(null);

  /// Bumped whenever the document pixels/structure change — drives the
  /// composite cache in the canvas widget.
  int revision = 0;
  int selectionVersion = 0;

  /// Текущая цель кисти/заливки: пиксели активного слоя или его маска.
  EditTarget editTarget = EditTarget.pixels;

  bool get isEditingMask =>
      editTarget == EditTarget.mask && activeLayer?.mask != null;

  // --- Transform session (move and transform tools) ----------------------
  TransformMode transformMode = TransformMode.free;

  void setTransformMode(TransformMode v) {
    transformMode = v;
    notifyListeners();
  }

  /// Free transform: corners keep the proportions.
  bool transformKeepRatio = true;

  void setTransformKeepRatio(bool v) {
    transformKeepRatio = v;
    notifyListeners();
  }

  _TransformSession? _session;
  bool get transformActive => _session != null;

  /// Плавающие пиксели: вырезаны из слоя на время трансформации,
  /// живут в [floatingImage] в координатах [floatingSrcRect] документа
  /// и рисуются превью-оверлеем холста по [transformQuad].
  /// Null when only the mask is transformed.
  img.Image? get floatingImage => _session?.floating;

  /// The frame before the transform; it is mapped onto [transformQuad].
  Rect get floatingSrcRect => _session?.frame ?? Rect.zero;
  List<Offset> transformQuad = const [];
  int floatingVersion = 0;

  /// While a handle is dragged the layer is empty and the canvas draws the
  /// pixels itself; otherwise the layer shows the result.
  bool get transformLifted => _session?.lifted ?? false;

  /// The layer's mask follows the frame / is all that follows it.
  bool get transformMovesMask => _session?.mask != null;
  bool get transformMaskOnly => _session != null && _session!.floating == null;

  /// The mask as it was before the transform.
  GrayPlane? get transformMask => _session?.mask;

  /// The layer as it was before the transform.
  PhotoLayer? get transformSource => _session?.source;

  String? get _floatingLayerId => _session?.source.id;
  bool get _floatingWhole => _session?.whole ?? false;

  /// What the transform tool last tried to start on (see [_keepFrame]).
  Object? _transformTried;

  bool get canUndo => _undoStack.isNotEmpty || transformChanged;
  bool get canRedo => _redoStack.isNotEmpty;
  bool get hasSelection => selection != null && !selection!.isEmpty;

  PhotoLayer? get activeLayer => doc.layerById(activeLayerId);

  /// Index of the active layer within its container (top-level list or the
  /// group it belongs to).
  int get activeIndex {
    final pos = doc.positionOf(activeLayerId);
    return pos?.$2 ?? -1;
  }

  /// The container (list) the active layer lives in.
  List<PhotoLayer> get activeLayerContainer {
    final pos = doc.positionOf(activeLayerId);
    return pos?.$1 ?? doc.layers;
  }

  void _touch() {
    revision++;
    contentRevision++;
    notifyListeners();
  }

  /// Snapshot the document *before* a destructive change.
  void pushHistory() {
    commitTransform();
    _adjustEditKey = null;
    _addUndo(_HistoryEntry(doc.cloneDeep(), selection?.clone(), _geom));
  }

  /// Snapshot only the selection *before* it changes, so undo / redo step
  /// through selection edits too.
  void pushSelectionHistory() {
    commitTransform();
    _adjustEditKey = null;
    _addUndo(_HistoryEntry(null, selection?.clone(), _geom));
  }

  void _addUndo(_HistoryEntry e) {
    _undoStack.add(e);
    if (_undoStack.length > _maxHistory) _undoStack.removeAt(0);
    _redoStack.clear();
  }

  void _restore(_HistoryEntry e, List<_HistoryEntry> other) {
    _adjustEditKey = null;
    other.add(
      _HistoryEntry(
        e.doc == null ? null : doc.cloneDeep(),
        selection?.clone(),
        _geom,
      ),
    );
    if (e.doc != null) {
      doc = e.doc!;
      _geom = e.geom;
      if (doc.layerById(activeLayerId) == null) {
        activeLayerId = doc.layers.last.id;
      }
    }
    final sel = e.selection;
    selection =
        sel != null && sel.width == doc.width && sel.height == doc.height
        ? sel.clone()
        : null;
    selectionVersion++;
    _touch();
  }

  void undo() {
    if (transformActive) {
      final changed = transformChanged;
      cancelTransform();
      if (changed) {
        notifyListeners(); // the transform tool frames the layer again
        return;
      }
    }
    if (_undoStack.isEmpty) return;
    _restore(_undoStack.removeLast(), _redoStack);
  }

  void redo() {
    if (transformChanged) return;
    cancelTransform();
    if (_redoStack.isEmpty) return;
    _restore(_redoStack.removeLast(), _undoStack);
  }

  // --- Document ------------------------------------------------------------
  void setDocument(PhotoDocument next) {
    pushHistory();
    doc = next;
    _geom = _Geom(null);
    activeLayerId = doc.layers.last.id;
    clearSelection(notify: false, record: false);
    _touch();
  }

  void setTool(ToolType t) {
    if (t != tool) commitTransform();
    if (tool == ToolType.crop && t != ToolType.crop) cropRect = null;
    tool = t;
    if (t == ToolType.crop) startCrop();
    // LaMa takes a while to load: start as soon as the AI fill is picked
    if (t == ToolType.aiFill) warmUpAiFill();
    if (t.isLasso) lastLasso = t;
    if (t.isSelection) lastSelectionTool = t;
    final g = t.group;
    if (g != null) lastOfGroup[g] = t;
    notifyListeners();
  }

  /// Extra selected layers (multi-selection), besides the active one.
  /// Cleared by a plain [setActiveLayer].
  final Set<String> selectedLayerIds = {};

  /// All selected layers' ids: the active one plus the extra ones.
  Set<String> get selectedIds => {
    activeLayerId,
    ...selectedLayerIds.where((id) => doc.layerById(id) != null),
  };

  bool isLayerSelected(String id) => selectedIds.contains(id);

  /// Ctrl+click / long press: add or remove [id] from the selection; the
  /// layer becomes active when added.
  void toggleLayerSelected(String id) {
    if (doc.layerById(id) == null) return;
    commitTransform();
    final ids = selectedIds;
    if (ids.contains(id)) {
      if (ids.length == 1) return; // keep at least one
      ids.remove(id);
      if (activeLayerId == id) activeLayerId = ids.first;
      selectedLayerIds
        ..clear()
        ..addAll(ids.where((x) => x != activeLayerId));
    } else {
      selectedLayerIds.add(activeLayerId);
      activeLayerId = id;
      selectedLayerIds.remove(id);
    }
    notifyListeners();
  }

  /// Shift+click: select every layer from the active one to [id] in the
  /// order the layer list shows them ([order], top first).
  void selectLayerRange(String id, List<String> order) {
    final a = order.indexOf(activeLayerId), b = order.indexOf(id);
    if (b < 0) return;
    commitTransform();
    if (a < 0) {
      setActiveLayer(id);
      return;
    }
    final lo = math.min(a, b), hi = math.max(a, b);
    final keep = selectedLayerIds.toSet();
    selectedLayerIds
      ..clear()
      ..addAll(keep)
      ..addAll(order.sublist(lo, hi + 1));
    activeLayerId = id;
    selectedLayerIds.remove(id);
    notifyListeners();
  }

  void clearLayerSelection() {
    if (selectedLayerIds.isEmpty) return;
    selectedLayerIds.clear();
    notifyListeners();
  }

  /// Selected layers, top-level-most only (a selected group already
  /// carries its selected children).
  List<PhotoLayer> get _selectedRoots {
    final ids = selectedIds;
    return [
      for (final l in doc.allLayers)
        if (ids.contains(l.id) && !_hasSelectedAncestor(l.id, ids)) l,
    ];
  }

  bool _hasSelectedAncestor(String id, Set<String> ids) {
    var p = doc.parentOf(id);
    while (p != null) {
      if (ids.contains(p.id)) return true;
      p = doc.parentOf(p.id);
    }
    return false;
  }

  /// Delete all selected layers (keeps at least one pixel layer).
  bool get canDeleteSelected {
    final gone = {
      for (final l in _selectedRoots) ...l.selfAndDescendants.map((x) => x.id),
    };
    return doc.allLayers.any((l) => !gone.contains(l.id) && l.hasPixels);
  }

  void deleteSelectedLayers() {
    if (selectedLayerIds.isEmpty) return deleteActiveLayer();
    if (!canDeleteSelected) return;
    pushHistory();
    PhotoLayer? survivor;
    for (final l in _selectedRoots) {
      final pos = doc.positionOf(l.id);
      if (pos == null) continue;
      pos.$1.removeAt(pos.$2);
    }
    survivor = doc.allLayers.lastWhere(
      (l) => l.hasPixels,
      orElse: () => doc.layers.last,
    );
    activeLayerId = survivor.id;
    selectedLayerIds.clear();
    _touch();
  }

  void duplicateSelectedLayers() {
    if (selectedLayerIds.isEmpty) return duplicateActiveLayer();
    pushHistory();
    final copies = <String>[];
    for (final l in _selectedRoots) {
      final pos = doc.positionOf(l.id);
      if (pos == null) continue;
      final copy = l.duplicate()..name = '${l.name} copy';
      pos.$1.insert(pos.$2 + 1, copy);
      copies.add(copy.id);
    }
    activeLayerId = copies.last;
    selectedLayerIds
      ..clear()
      ..addAll(copies.take(copies.length - 1));
    _touch();
  }

  /// Put all selected layers into one new group, at the place of the
  /// topmost of them (Ctrl+G with several layers selected).
  PhotoLayer? groupSelectedLayers() {
    if (selectedLayerIds.isEmpty) return groupActiveLayer();
    final roots = _selectedRoots; // bottom-to-top document order
    if (roots.isEmpty) return null;
    pushHistory();
    final top = roots.last;
    final topPos = doc.positionOf(top.id)!;
    final group = PhotoLayer.group(
      width: doc.width,
      height: doc.height,
      name: 'Group ${_layerCount + 1}',
    );
    topPos.$1.insert(topPos.$2 + 1, group);
    for (final l in roots) {
      final pos = doc.positionOf(l.id)!;
      pos.$1.removeAt(pos.$2);
      group.children!.add(l..clippedToPrevious = false);
    }
    activeLayerId = group.id;
    selectedLayerIds.clear();
    _touch();
    return group;
  }

  void setActiveLayer(String id) {
    if (doc.layerById(id) == null) return;
    if (id != activeLayerId) commitTransform();
    selectedLayerIds.clear();
    activeLayerId = id;
    if (doc.layerById(id)?.mask == null) editTarget = EditTarget.pixels;
    notifyListeners();
  }

  /// Where a new layer goes: inside the active group (at its top), or
  /// directly above the active layer in its container.
  (List<PhotoLayer>, int) _insertionPoint() {
    final active = activeLayer;
    if (active != null && active.isGroup) {
      return (active.children!, active.children!.length);
    }
    final pos = doc.positionOf(activeLayerId);
    if (pos == null) return (doc.layers, doc.layers.length);
    return (pos.$1, pos.$2 + 1);
  }

  void _insertLayer(PhotoLayer layer) {
    final (container, idx) = _insertionPoint();
    container.insert(idx, layer);
    activeLayerId = layer.id;
  }

  int get _layerCount => doc.allLayers.length;

  PhotoLayer addBlankLayer() {
    pushHistory();
    final layer = PhotoLayer(
      id: newLayerId(),
      name: 'Layer ${_layerCount + 1}',
      image: img.Image(width: doc.width, height: doc.height, numChannels: 4),
    );
    _insertLayer(layer);
    _touch();
    return layer;
  }

  /// New empty group above the active layer (or inside the active group).
  PhotoLayer addGroup() {
    pushHistory();
    final group = PhotoLayer.group(
      width: doc.width,
      height: doc.height,
      name: 'Group ${doc.allLayers.where((l) => l.isGroup).length + 1}',
    );
    _insertLayer(group);
    _touch();
    return group;
  }

  /// Wrap the active layer into a new group in its place (Ctrl+G).
  PhotoLayer? groupActiveLayer() {
    final pos = doc.positionOf(activeLayerId);
    if (pos == null) return null;
    final (container, idx) = pos;
    pushHistory();
    final layer = container[idx];
    final group = PhotoLayer.group(
      width: doc.width,
      height: doc.height,
      name: 'Group ${doc.allLayers.where((l) => l.isGroup).length + 1}',
      children: [layer],
    );
    // The clip relationship belongs to the group now.
    group.clippedToPrevious = layer.clippedToPrevious;
    layer.clippedToPrevious = false;
    container[idx] = group;
    activeLayerId = group.id;
    _touch();
    return group;
  }

  /// Dissolve the active group: its children take its place (Ctrl+Shift+G).
  void ungroupActive() {
    final group = activeLayer;
    final pos = doc.positionOf(activeLayerId);
    if (group == null || !group.isGroup || pos == null) return;
    pushHistory();
    final (container, idx) = pos;
    final children = group.children!;
    container
      ..removeAt(idx)
      ..insertAll(idx, children);
    activeLayerId = children.isNotEmpty
        ? children.last.id
        : (container.isNotEmpty
              ? container[(idx - 1).clamp(0, container.length - 1)].id
              : doc.layers.last.id);
    if (container.isEmpty) _ensureLayer();
    _touch();
  }

  /// New identity adjustment layer above the active layer: it recolours
  /// everything below it until it is edited in the layer properties.
  /// [maskFromSelection]: the correction acts only where the selection is.
  PhotoLayer addAdjustmentLayer({bool maskFromSelection = false}) {
    pushHistory();
    final layer = PhotoLayer.adjustmentLayer(
      name:
          'Adjustment ${doc.allLayers.where((l) => l.isAdjustment).length + 1}',
    );
    if (maskFromSelection && hasSelection) {
      layer.mask = _maskFromSelection(selection!);
    }
    _insertLayer(layer);
    _touch();
    return layer;
  }

  String? _adjustEditKey;

  /// Change adjustment settings of [layer] live. One undo step per editing
  /// session: history is pushed on the first change and again only after
  /// another undoable action happened in between.
  void editAdjustment(
    PhotoLayer layer,
    void Function(AdjustmentSettings s) fn,
  ) {
    final s = layer.adjustment;
    if (s == null) return;
    if (_adjustEditKey != layer.id) {
      pushHistory();
      _adjustEditKey = layer.id;
    }
    fn(s);
    revision++;
    if (layer.id != _adjusting) contentRevision++;
    if (_liveEdit && layer.id == _adjusting) {
      _values.value++;
    } else {
      notifyListeners();
    }
  }

  /// New values of the [adjusting] layer while one is dragged. Only the
  /// canvas and the open settings show them, so the rest of the editor is not
  /// rebuilt; the controller itself notifies when the drag ends.
  Listenable get adjustValues => _values;
  final _values = ValueNotifier<int>(0);

  /// Like [revision], but does not count new values of the [adjusting]
  /// layer: everything else is as it was while this stays.
  int contentRevision = 0;

  /// Id of the adjustment layer whose settings are open: the canvas gets
  /// ready to show its changes at once.
  String? get adjusting => _adjusting;
  String? _adjusting;

  set adjusting(String? id) {
    if (_disposed || _adjusting == id) return;
    _adjusting = id;
    notifyListeners();
  }

  /// A slider or curve is being dragged: the canvas may show a quicker,
  /// smaller picture until it is released.
  bool get liveEdit => _liveEdit;
  bool _liveEdit = false;

  void setLiveEdit(bool on) {
    if (_disposed || _liveEdit == on) return;
    _liveEdit = on;
    notifyListeners();
  }

  /// Reset an adjustment layer to identity (undoable).
  void resetAdjustment(PhotoLayer layer) {
    if (layer.adjustment == null) return;
    pushHistory();
    layer.adjustment = AdjustmentSettings();
    _touch();
  }

  void _ensureLayer() {
    if (doc.layers.isNotEmpty) return;
    final layer = PhotoLayer(
      id: newLayerId(),
      name: 'Layer 1',
      image: img.Image(width: doc.width, height: doc.height, numChannels: 4),
    );
    _insertLayer(layer);
  }

  PhotoLayer addImageLayer(img.Image image, String name) {
    pushHistory();
    // Layers are full-canvas: paste the image top-left scaled to fit
    // inside the canvas when larger.
    final fitted = capSize(image, math.max(doc.width, doc.height));
    final canvas = img.Image(
      width: doc.width,
      height: doc.height,
      numChannels: 4,
    );
    var src = fitted;
    if (src.width > doc.width || src.height > doc.height) {
      src = img.copyResize(
        src,
        width: math.min(src.width, doc.width),
        height: math.min(src.height, doc.height),
        interpolation: img.Interpolation.average,
      );
    }
    for (var y = 0; y < src.height; y++) {
      for (var x = 0; x < src.width; x++) {
        final p = pixelAt(src, x, y);
        setPx(canvas, x, y, p);
      }
    }
    final layer = PhotoLayer(id: newLayerId(), name: name, image: canvas);
    _insertLayer(layer);
    _touch();
    return layer;
  }

  /// [picture] on a new layer, scaled to the canvas and centred: all of it
  /// visible, or with [cover] filling the canvas.
  PhotoLayer addPictureLayer(
    img.Image picture,
    String name, {
    bool cover = false,
  }) {
    final w = doc.width, h = doc.height;
    final img.Image canvas;
    if (cover) {
      canvas = coverCanvas(picture, w, h);
    } else {
      final scale = math.min(w / picture.width, h / picture.height);
      final fitted = img.copyResize(
        picture,
        width: (picture.width * scale).round().clamp(1, w),
        height: (picture.height * scale).round().clamp(1, h),
        interpolation: scale < 1
            ? img.Interpolation.average
            : img.Interpolation.linear,
      );
      canvas = img.compositeImage(
        img.Image(width: w, height: h, numChannels: 4),
        fitted,
        dstX: (w - fitted.width) ~/ 2,
        dstY: (h - fitted.height) ~/ 2,
      );
    }
    pushHistory();
    final layer = PhotoLayer(id: newLayerId(), name: name, image: canvas);
    _insertLayer(layer);
    _touch();
    return layer;
  }

  /// Test hook: replaces the text-to-image networks.
  Future<img.Image> Function(String prompt, int width, int height)?
  generateOverride;

  /// Progress of [generateLayer], null when it is not running.
  double? generateProgress;

  /// Makes a picture for [prompt] on a new layer: inside the selection, or
  /// fitted into the canvas. Null when it could not be placed because the
  /// canvas or the selection changed meanwhile. The model must be downloaded.
  Future<PhotoLayer?> generateLayer(
    String prompt, {
    GeneratorModel model = GeneratorModel.fast,
    int? seed,
    int? steps,
  }) async {
    if (filterBusy || fillBusy || refineBusy) return null;
    if (transformActive) commitTransform();
    final area = selection?.bounds;
    final hole = area == null ? null : selection!.clone();
    final w = doc.width, h = doc.height;
    final (gw, gh) = model.sizeFor(
      area?.width.round() ?? w,
      area?.height.round() ?? h,
    );
    filterBusy = true;
    generateProgress = 0;
    notifyListeners();
    try {
      final make = generateOverride;
      if (make == null) {
        // one big model in memory at a time
        _refiner.dispose();
        _inpainter.dispose();
      }
      final picture = make != null
          ? await make(prompt, gw, gh)
          : await generateImage(
              model,
              prompt,
              seed: seed ?? math.Random().nextInt(1 << 31),
              width: gw,
              height: gh,
              steps: steps,
              onProgress: (v) {
                generateProgress = v;
                notifyListeners();
              },
            );
      while (transformActive && !_disposed) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      if (_disposed || doc.width != w || doc.height != h) return null;
      final name = prompt.length > 40 ? '${prompt.substring(0, 40)}…' : prompt;
      if (hole == null) return addPictureLayer(picture, name);
      final layer = PhotoLayer(
        id: newLayerId(),
        name: name,
        image: pictureInSelection(picture, hole),
      );
      pushHistory();
      _insertLayer(layer);
      _touch();
      return layer;
    } finally {
      filterBusy = false;
      generateProgress = null;
      notifyListeners();
    }
  }

  /// Декодирует [bytes] и кладёт изображением на НОВЫЙ слой поверх:
  /// кап 2048px по длинной стороне, вписывание с сохранением пропорций
  /// в холст документа, центрирование. Возвращает false, если не декодировалось.
  Future<bool> importImageBytes(Uint8List bytes, String name) async {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return false;
    final src = capSize(decoded, 2048);
    // Если импортируемое изображение больше холста — растим холст под него,
    // чтобы ничего не уменьшить и не обрезать; старое содержимое остаётся на месте.
    pushHistory();
    if (src.width > doc.width || src.height > doc.height) {
      doc = cropDocument(
        doc,
        Rect.fromLTWH(0, 0, src.width.toDouble(), src.height.toDouble()),
        deletePixels: false,
      );
      _geom = _Geom(null);
      selection = null;
      selectionVersion++;
    }
    final fitted = img.copyResize(
      src,
      width: doc.width,
      height: doc.height,
      maintainAspect: true,
      interpolation: img.Interpolation.average,
    );
    final canvas = img.Image(
      width: doc.width,
      height: doc.height,
      numChannels: 4,
    );
    img.compositeImage(
      canvas,
      fitted,
      dstX: (doc.width - fitted.width) ~/ 2,
      dstY: (doc.height - fitted.height) ~/ 2,
    );
    final layer = PhotoLayer(
      id: newLayerId(),
      name: name.isEmpty ? 'Imported image' : name,
      image: canvas,
    );
    _insertLayer(layer);
    _touch();
    return true;
  }

  /// Импорт из галереи устройства (системный фото-пикер).
  Future<bool> importFromGallery() async {
    try {
      final file = await ImagePicker().pickImage(source: ImageSource.gallery);
      if (file == null) return false;
      final bytes = await file.readAsBytes();
      final base = file.name.isNotEmpty ? file.name : 'Gallery image';
      final dot = base.lastIndexOf('.');
      return await importImageBytes(
        bytes,
        dot > 0 ? base.substring(0, dot) : base,
      );
    } catch (_) {
      return false;
    }
  }

  /// Вставка изображения из буфера обмена новым слоем (Ctrl+V / кнопка).
  Future<bool> pasteImageFromClipboard() async {
    try {
      final bytes = await Pasteboard.image;
      if (bytes == null || bytes.isEmpty) return false;
      return await importImageBytes(bytes, 'Pasted image');
    } catch (_) {
      return false;
    }
  }

  /// Рендер текста в растр холста (Flutter Paragraph). Живёт здесь,
  /// чтобы панель слоёв могла перекрашивать текст без диалога.
  Future<img.Image> renderTextImage(TextLayerData data) async {
    final style = TextStyle(
      color: Color(data.argb),
      fontSize: data.fontSize,
      fontWeight: data.bold ? FontWeight.bold : FontWeight.normal,
      fontStyle: data.italic ? FontStyle.italic : FontStyle.normal,
    );
    final builder =
        ParagraphBuilder(
            ParagraphStyle(
              fontSize: data.fontSize,
              fontWeight: data.bold ? FontWeight.bold : FontWeight.normal,
              fontStyle: data.italic ? FontStyle.italic : FontStyle.normal,
            ),
          )
          ..pushStyle(style)
          ..addText(data.text);
    final width = math.max(10.0, doc.width - data.x);
    final paragraph = builder.build()
      ..layout(ParagraphConstraints(width: width));
    final recorder = PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawParagraph(paragraph, Offset(data.x, data.y));
    final picture = recorder.endRecording();
    final uiImage = await picture.toImage(doc.width, doc.height);
    final byteData = await uiImage.toByteData(format: ImageByteFormat.rawRgba);
    final bytes = byteData!.buffer.asUint8List();
    return img.Image.fromBytes(
      width: doc.width,
      height: doc.height,
      bytes: bytes.buffer,
      numChannels: 4,
    );
  }

  /// Перекрасить существующий текстовый слой (один шаг истории).
  Future<void> updateTextLayerColor(PhotoLayer layer, int argb) async {
    final data = layer.text;
    if (data == null || layer.kind != LayerKind.text) return;
    pushHistory();
    data.argb = argb;
    layer.image = await renderTextImage(data);
    layer.version++;
    _touch();
  }

  /// Растрировать текстовый слой: запечь текущий рендер в пиксели,
  /// слой становится обычным растровым (текст больше не редактируется).
  void rasterizeTextLayer(PhotoLayer layer) {
    if (layer.kind != LayerKind.text) return;
    pushHistory();
    layer.kind = LayerKind.raster;
    layer.text = null;
    layer.version++;
    _touch();
  }

  void duplicateActiveLayer() {
    final pos = doc.positionOf(activeLayerId);
    if (pos == null) return;
    pushHistory();
    final (container, idx) = pos;
    final copy = container[idx].duplicate();
    copy.name = '${container[idx].name} copy';
    container.insert(idx + 1, copy);
    activeLayerId = copy.id;
    _touch();
  }

  /// Can the active layer be deleted (the document keeps ≥ 1 pixel layer).
  bool get canDeleteActive {
    final layer = activeLayer;
    return layer != null && canDeleteLayer(layer);
  }

  /// Something with pixels stays when [layer] alone is deleted.
  bool canDeleteLayer(PhotoLayer layer) {
    final ids = layer.selfAndDescendants.map((l) => l.id).toSet();
    return doc.allLayers.any((l) => !ids.contains(l.id) && l.hasPixels);
  }

  void deleteActiveLayer() {
    final pos = doc.positionOf(activeLayerId);
    if (pos == null || !canDeleteActive) return;
    final (container, idx) = pos;
    pushHistory();
    container.removeAt(idx);
    if (container.isNotEmpty) {
      activeLayerId = container[(idx - 1).clamp(0, container.length - 1)].id;
    } else {
      // Emptied a group: select the group itself.
      final parent = doc.allLayers.firstWhere(
        (l) => identical(l.children, container),
        orElse: () => doc.layers.last,
      );
      activeLayerId = parent.id;
    }
    _touch();
  }

  /// Move the active layer one step up (+1) or down (−1) in the stack,
  /// Photoshop-style: stepping onto a group enters it, stepping past the
  /// top/bottom of a group leaves it.
  /// Is there a place for [layer] one step up (1) or down (-1)?
  bool canMoveLayer(PhotoLayer layer, int direction) {
    final pos = doc.positionOf(layer.id);
    if (pos == null) return false;
    return doc.parentOf(layer.id) != null ||
        (direction > 0 ? pos.$2 < pos.$1.length - 1 : pos.$2 > 0);
  }

  void moveActiveLayer(int direction) {
    final pos = doc.positionOf(activeLayerId);
    if (pos == null || direction == 0) return;
    final (container, idx) = pos;
    final layer = container[idx];
    final up = direction > 0;
    final parent = doc.parentOf(layer.id);
    final atEdge = up ? idx == container.length - 1 : idx == 0;
    if (atEdge) {
      if (parent == null) return; // already at the very top/bottom
      final ppos = doc.positionOf(parent.id)!;
      pushHistory();
      container.removeAt(idx);
      ppos.$1.insert(up ? ppos.$2 + 1 : ppos.$2, layer);
      _touch();
      return;
    }
    pushHistory();
    final neighbourIdx = up ? idx + 1 : idx - 1;
    final neighbour = container[neighbourIdx];
    container.removeAt(idx);
    if (neighbour.isGroup) {
      // Enter the group at the side we came from.
      if (up) {
        neighbour.children!.insert(0, layer);
      } else {
        neighbour.children!.add(layer);
      }
    } else {
      container.insert(neighbourIdx, layer);
    }
    _touch();
  }

  /// Put the layers [ids] (kept in their order) at a [place] relative to
  /// [anchorId]; without an anchor: at the very top ([LayerPlace.above]) or
  /// bottom of the stack. False when nothing changes.
  bool moveLayers(Set<String> ids, LayerPlace place, String? anchorId) {
    final moved = [
      for (final l in doc.allLayers)
        if (ids.contains(l.id) && !_hasSelectedAncestor(l.id, ids)) l,
    ];
    if (moved.isEmpty) return false;
    final movedIds = {for (final l in moved) l.id};
    // a group cannot go into itself
    if (anchorId != null &&
        (movedIds.contains(anchorId) ||
            _hasSelectedAncestor(anchorId, movedIds))) {
      return false;
    }
    final List<PhotoLayer> target;
    PhotoLayer? anchor;
    if (anchorId == null) {
      target = doc.layers;
    } else {
      final pos = doc.positionOf(anchorId);
      if (pos == null) return false;
      anchor = pos.$1[pos.$2];
      if (place == LayerPlace.into) {
        if (!anchor.isGroup) return false;
        target = anchor.children!;
        anchor = null;
      } else {
        target = pos.$1;
      }
    }
    final next = target.where((l) => !movedIds.contains(l.id)).toList();
    final at = anchor == null
        ? (place == LayerPlace.below ? 0 : next.length)
        : next.indexOf(anchor) + (place == LayerPlace.above ? 1 : 0);
    next.insertAll(at, moved);
    if (listEquals(next, target)) return false;
    pushHistory();
    for (final l in moved) {
      final pos = doc.positionOf(l.id)!;
      pos.$1.removeAt(pos.$2);
    }
    target
      ..clear()
      ..addAll(next);
    _touch();
    return true;
  }

  bool get canMergeActiveDown => canMergeLayerDown(activeLayerId);

  bool canMergeLayerDown(String id) {
    final pos = doc.positionOf(id);
    return pos != null && canMergeDownIn(pos.$1, pos.$2);
  }

  void mergeActiveDown() {
    final pos = doc.positionOf(activeLayerId);
    if (pos == null) return;
    final (container, idx) = pos;
    if (!canMergeDownIn(container, idx)) return;
    pushHistory();
    mergeLayerDownIn(container, idx);
    activeLayerId = container[idx - 1].id;
    _touch();
  }

  /// Flatten the active group into one raster layer.
  void rasterizeActiveGroup() {
    final pos = doc.positionOf(activeLayerId);
    final layer = activeLayer;
    if (pos == null || layer == null || !layer.isGroup) return;
    pushHistory();
    pos.$1[pos.$2] = rasterizeGroup(layer, doc.width, doc.height);
    _touch();
  }

  void flattenAll() {
    if (doc.allLayers.length <= 1) return;
    pushHistory();
    final flat = compositeDocument(doc);
    doc.layers
      ..clear()
      ..add(PhotoLayer(id: newLayerId(), name: 'Flattened', image: flat));
    activeLayerId = doc.layers.single.id;
    _touch();
  }

  void renameLayer(String id, String name) {
    final l = doc.layerById(id);
    if (l == null || name.trim().isEmpty) return;
    l.name = name.trim();
    notifyListeners();
  }

  /// Touch when only layer property fields (opacity/blend/effects/eye…)
  /// changed without a pixel edit.
  void notifyLayerPropertyChanged() => _touch();

  /// What only the canvas shows: pan, zoom and the transform frame during a
  /// drag. Listeners of the controller rebuild the whole editor, so these
  /// changes, which come with every move of the finger, go here instead.
  Listenable get view => _view;
  final _view = ValueNotifier<int>(0);

  /// Notify view-only changes (pan/zoom) without bumping [revision], so
  /// the cached composite image is reused.
  void pingView() => _view.value++;

  /// Public repaint ping for tool-setting changes made by panels.
  void poke() => notifyListeners();

  /// Create a text layer (or replace the raster of [existing]) from
  /// already-rendered [image]. Rendering is done by the UI layer with
  /// Flutter text, then handed here.
  PhotoLayer addTextLayer(
    TextLayerData data,
    img.Image image, {
    PhotoLayer? existing,
  }) {
    pushHistory();
    if (existing != null && doc.layerById(existing.id) != null) {
      existing
        ..text = data
        ..image = image
        ..kind = LayerKind.text;
      existing.version++;
      activeLayerId = existing.id;
      _touch();
      return existing;
    }
    final layer = PhotoLayer(
      id: newLayerId(),
      name: data.text.split('\n').first.length > 18
          ? '${data.text.split('\n').first.substring(0, 18)}…'
          : data.text.split('\n').first,
      image: image,
      kind: LayerKind.text,
      text: data,
    );
    if (layer.name.isEmpty) layer.name = 'Text';
    _insertLayer(layer);
    _touch();
    return layer;
  }

  // --- Layer masks ---------------------------------------------------------

  void setEditTarget(EditTarget t) {
    if (t == EditTarget.mask && activeLayer?.mask == null) return;
    if (t != editTarget) commitTransform();
    editTarget = t;
    notifyListeners();
  }

  /// Редактировать маску слоя (делает слой активным).
  void editMaskOf(PhotoLayer layer) {
    if (layer.mask == null) return;
    commitTransform();
    activeLayerId = layer.id;
    editTarget = EditTarget.mask;
    notifyListeners();
  }

  /// Tie the mask to the pixels (they move and transform together) or
  /// release it: then the move and transform tools take the one that is
  /// picked, see [editTarget].
  void setMaskLinked(PhotoLayer layer, bool on) {
    if (layer.maskLinked == on) return;
    commitTransform();
    layer.maskLinked = on;
    notifyLayerPropertyChanged();
  }

  /// Добавить маску слою: белую (всё видно) или из текущего выделения.
  img.Image _maskFromSelection(SelectionMask sel) {
    final m = img.Image(width: doc.width, height: doc.height, numChannels: 4);
    for (var y = 0; y < doc.height; y++) {
      for (var x = 0; x < doc.width; x++) {
        final v = sel.alphaAt(x, y);
        setPx(m, x, y, (r: v, g: v, b: v, a: 255));
      }
    }
    return m;
  }

  void addLayerMask(PhotoLayer layer, {bool fromSelection = false}) {
    if (layer.locked) return;
    pushHistory();
    final img.Image m;
    if (fromSelection && selection != null && !selection!.isEmpty) {
      m = _maskFromSelection(selection!);
    } else {
      m = img.Image(width: doc.width, height: doc.height, numChannels: 4);
      img.fill(m, color: img.ColorRgba8(255, 255, 255, 255));
    }
    layer.mask = m;
    layer.maskEnabled = true;
    layer.maskLinked = true;
    layer.maskDensity = 1.0;
    activeLayerId = layer.id;
    editTarget = EditTarget.mask;
    layer.version++;
    _touch();
  }

  void removeLayerMask(PhotoLayer layer) {
    if (layer.mask == null) return;
    pushHistory();
    layer.mask = null;
    if (editTarget == EditTarget.mask) editTarget = EditTarget.pixels;
    layer.version++;
    _touch();
  }

  void invertLayerMask(PhotoLayer layer) {
    final m = layer.mask;
    if (m == null) return;
    pushHistory();
    final full = layer.fullMask()!;
    layer.setFullMask(
      GrayPlane(
        Uint8List.fromList([for (final v in full.px) 255 - v]),
        full.x,
        full.y,
        full.w,
        full.h,
        255 - full.outside,
      ),
      doc.width,
      doc.height,
    );
    layer.maskEnabled = true;
    layer.version++;
    _touch();
  }

  /// Инвертировать цвета активного растрового слоя (RGB → 255−RGB,
  // альфа не меняется). Один шаг отмены.
  void invertActiveImage() {
    final layer = activeLayer;
    if (layer == null || !layer.hasPixels || layer.locked) return;
    pushHistory();
    final bytes = Uint8List.fromList(
      layer.image.getBytes(order: img.ChannelOrder.rgba),
    );
    for (var i = 0; i < bytes.length; i += 4) {
      bytes[i] = 255 - bytes[i];
      bytes[i + 1] = 255 - bytes[i + 1];
      bytes[i + 2] = 255 - bytes[i + 2];
    }
    layer.image = img.Image.fromBytes(
      width: layer.image.width,
      height: layer.image.height,
      bytes: bytes.buffer,
      bytesOffset: bytes.offsetInBytes,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
    layer.version++;
    _touch();
  }

  /// Инвертировать маску активного слоя (шаг отмены).
  void invertActiveMask() {
    final layer = activeLayer;
    if (layer == null || layer.mask == null) return;
    invertLayerMask(layer);
  }

  void setMaskEnabled(PhotoLayer layer, bool on) {
    layer.maskEnabled = on;
    notifyLayerPropertyChanged();
  }

  void setMaskDensity(PhotoLayer layer, double v) {
    layer.maskDensity = v.clamp(0.0, 1.0);
    notifyLayerPropertyChanged();
  }

  /// Whether [layer] can be a clipping mask: it needs a layer or group
  /// directly below it in the same container.
  bool canClip(PhotoLayer layer) {
    final pos = doc.positionOf(layer.id);
    return pos != null && pos.$2 > 0;
  }

  /// The layer/group [layer] is clipped to (first unclipped item below),
  /// or null when it is not an effective clipping mask.
  PhotoLayer? clipBaseOf(PhotoLayer layer) {
    if (!layer.clippedToPrevious) return null;
    final pos = doc.positionOf(layer.id);
    if (pos == null) return null;
    final (container, idx) = pos;
    for (var i = idx - 1; i >= 0; i--) {
      if (!container[i].clippedToPrevious) return container[i];
    }
    return null;
  }

  /// Is [layer] the base of a clip group (an item directly above it is
  /// clipped)?
  bool isClipBase(PhotoLayer layer) {
    if (layer.clippedToPrevious) return false;
    final pos = doc.positionOf(layer.id);
    if (pos == null) return false;
    final (container, idx) = pos;
    return idx + 1 < container.length && container[idx + 1].clippedToPrevious;
  }

  void setLayerClipped(PhotoLayer layer, bool v) {
    if (layer.clippedToPrevious == v) return;
    if (v && !canClip(layer)) return;
    pushHistory();
    layer.clippedToPrevious = v;
    _touch();
  }

  /// Create / release clipping mask for the active layer (Ctrl+Alt+G).
  void toggleActiveClip() {
    final layer = activeLayer;
    if (layer == null) return;
    setLayerClipped(layer, !layer.clippedToPrevious);
  }

  // --- Crop ----------------------------------------------------------------

  /// Crop frame in document coordinates while the crop tool is active.
  /// It may reach past the canvas: applying it extends the canvas there.
  Rect? cropRect;

  /// Aspect ratio of the crop frame (width / height); null = free.
  double? cropAspect;

  /// Delete the pixels outside the frame (otherwise layers keep them
  /// off-canvas and a later crop or move can bring them back).
  bool cropDeletePixels = true;

  /// Fill the new, empty canvas area with the AI fill after cropping.
  bool cropFillEmpty = false;

  /// Bounds of the filled pixels of all visible layers, off-canvas
  /// pixels included (crop edges snap to them).
  Rect? cropContentBounds;

  void startCrop() {
    cropRect = Rect.fromLTWH(0, 0, doc.width.toDouble(), doc.height.toDouble());
    cropContentBounds = _contentBounds();
    if (cropAspect != null) cropRect = fitAspect(cropRect!, cropAspect!);
    notifyListeners();
  }

  Rect? _contentBounds() {
    Rect? out;
    for (final l in doc.allLayers) {
      if (!l.visible || !l.hasPixels) continue;
      final (full, fx, fy) = l.fullPixels();
      final b = alphaBounds(full);
      if (b == null) continue;
      final r = b.shift(Offset(fx.toDouble(), fy.toDouble()));
      out = out == null ? r : out.expandToInclude(r);
    }
    return out;
  }

  void setCropRect(Rect r) {
    cropRect = r;
    notifyListeners();
  }

  /// Largest rect of [aspect] centred in [r].
  static Rect fitAspect(Rect r, double aspect) {
    var w = r.width, h = r.height;
    if (w / h > aspect) {
      w = h * aspect;
    } else {
      h = w / aspect;
    }
    return Rect.fromCenter(center: r.center, width: w, height: h);
  }

  void setCropAspect(double? aspect) {
    cropAspect = aspect;
    final r = cropRect;
    if (r != null && aspect != null) cropRect = fitAspect(r, aspect);
    notifyListeners();
  }

  /// Swap the orientation of the aspect ratio (4:3 <-> 3:4).
  void flipCropAspect() {
    final a = cropAspect;
    final r = cropRect;
    if (a != null) cropAspect = 1 / a;
    if (r != null) {
      cropRect = Rect.fromCenter(
        center: r.center,
        width: r.height,
        height: r.width,
      );
    }
    notifyListeners();
  }

  void setCropDeletePixels(bool v) {
    cropDeletePixels = v;
    notifyListeners();
  }

  void setCropFillEmpty(bool v) {
    if (v) warmUpAiFill();
    cropFillEmpty = v;
    notifyListeners();
  }

  /// Frame the filled pixels (snap the crop to the content).
  void cropToContent() {
    final b = cropContentBounds;
    if (b == null) return;
    cropRect = cropAspect == null ? b : _coverAspect(b, cropAspect!);
    notifyListeners();
  }

  static Rect _coverAspect(Rect r, double aspect) {
    var w = r.width, h = r.height;
    if (w / h > aspect) {
      h = w / aspect;
    } else {
      w = h * aspect;
    }
    return Rect.fromCenter(center: r.center, width: w, height: h);
  }

  /// Reset the frame to the whole canvas.
  void resetCrop() => startCrop();

  /// Apply the crop frame: crop or extend the canvas.
  Future<void> applyCrop() async {
    final r0 = cropRect;
    if (r0 == null || fillBusy) return; // the fill needs this canvas
    final r = Rect.fromLTRB(
      r0.left.roundToDouble(),
      r0.top.roundToDouble(),
      r0.right.roundToDouble(),
      r0.bottom.roundToDouble(),
    );
    if (r.width < 1 || r.height < 1) return;
    if (r == Rect.fromLTWH(0, 0, doc.width.toDouble(), doc.height.toDouble())) {
      return;
    }
    if (transformActive) commitTransform();
    pushHistory();
    final oldW = doc.width, oldH = doc.height;
    doc = cropDocument(doc, r, deletePixels: cropDeletePixels);
    _geom = _Geom(null);
    stampSource = stampDelta = null;
    selection = null;
    selectionVersion++;
    startCrop();
    _touch();
    if (cropFillEmpty) {
      // the area that was outside the old canvas is new and empty
      final hole = SelectionMask(doc.width, doc.height);
      var any = false;
      for (var y = 0; y < doc.height; y++) {
        final oy = y + r.top.toInt();
        for (var x = 0; x < doc.width; x++) {
          final ox = x + r.left.toInt();
          if (ox < 0 || oy < 0 || ox >= oldW || oy >= oldH) {
            hole.alpha[y * doc.width + x] = 255;
            any = true;
          }
        }
      }
      final target = _lowestRasterLayer();
      if (any && target != null) {
        await _aiFillLayer(target, hole, useComposite: false, record: false);
      }
    }
  }

  /// Crop or extend the canvas to [r] without the crop tool. Pixels outside
  /// stay in the layers unless [deletePixels].
  Future<void> cropTo(Rect r, {bool deletePixels = false}) async {
    final old = (cropDeletePixels, cropFillEmpty);
    cropDeletePixels = deletePixels;
    cropFillEmpty = false;
    cropRect = r;
    try {
      await applyCrop();
    } finally {
      cropDeletePixels = old.$1;
      cropFillEmpty = old.$2;
      if (tool != ToolType.crop) cropRect = null;
      notifyListeners();
    }
  }

  // --- Filters --------------------------------------------------------------

  bool filterBusy = false;

  /// Blur, denoise or sharpen the active layer, inside the selection when
  /// there is one. Returns false when nothing was changed: no pixel layer,
  /// or the picture was edited while the filter ran.
  Future<bool> applyFilterToActive(FilterSettings settings) async {
    final layer = activeLayer;
    if (layer == null || layer.locked || layer.kind != LayerKind.raster) {
      return false;
    }
    if (filterBusy || fillBusy || refineBusy) return false;
    if (transformActive) commitTransform();
    filterBusy = true;
    notifyListeners();
    try {
      final before = revision;
      final result = await applyFilterInBackground(
        layer.image,
        settings,
        selection: hasSelection ? selection : null,
      );
      if (_disposed || revision != before || transformActive) return false;
      pushHistory();
      layer.image = result;
      layer.version++;
      _touch();
      return true;
    } finally {
      filterBusy = false;
      notifyListeners();
    }
  }

  PhotoLayer? _lowestRasterLayer() {
    for (final l in doc.allLayers) {
      if (l.kind == LayerKind.raster && !l.locked) return l;
    }
    return null;
  }

  // --- Transform (move tool: pixels, not camera) ---------------------------

  /// The transform tool frames the active layer by itself: whenever the
  /// layer, the selection or the picture changed and nothing is framed.
  void _keepFrame() {
    if (_holdFrame || fillBusy || filterBusy || refineBusy) return;
    if (_session != null && _frameOutdated) _clearTransform();
    if (tool != ToolType.transform || transformActive) return;
    final state = (doc, activeLayerId, revision, selectionVersion, editTarget);
    if (state == _transformTried) return;
    _transformTried = state;
    _startTransform(null);
  }

  /// A frame nobody dragged yet, around a layer that was changed since.
  bool get _frameOutdated {
    final s = _session!;
    if (s.lifted || transformChanged) return false;
    final layer = doc.layerById(s.source.id);
    return layer == null ||
        !identical(doc, s.doc) ||
        layer.id != activeLayerId ||
        layer.version != s.source.version ||
        layer.maskLinked != s.source.maskLinked ||
        s.selectionVersion != selectionVersion;
  }

  /// Set while a transform ends inside another change: the new frame must
  /// wait for that change.
  bool _holdFrame = false;

  /// Why the active layer cannot be transformed; null = it can.
  String? get transformRefusal {
    final layer = activeLayer;
    if (layer == null) return 'Pick a layer first';
    if (layer.locked) return 'The layer is locked';
    if (_transformsMaskOnly(layer)) return null;
    if (layer.isGroup) return 'Pick a layer inside the group';
    if (layer.isAdjustment) return 'Add a mask to move or transform it';
    if (layer.kind == LayerKind.text && hasSelection) {
      return 'Rasterize the text or deselect first';
    }
    return null;
  }

  /// An adjustment has nothing else to move; elsewhere the mask goes alone
  /// when it is not linked and is the one picked.
  bool _transformsMaskOnly(PhotoLayer layer) =>
      layer.mask != null &&
      (layer.isAdjustment ||
          (isEditingMask && (!layer.maskLinked || !layer.hasPixels)));

  /// Начать трансформацию: вырезать пиксели (выделения или всего слоя)
  /// в плавающий буфер. Снапшот для истории делается на коммите.
  /// With a selection [grabDoc] must be inside it.
  bool beginTransform(Offset grabDoc) {
    if (transformActive) {
      if (transformLifted || transformChanged) return false;
      _session = null; // only framed by the transform tool so far
    }
    if (!_startTransform(grabDoc)) return false;
    liftTransform();
    return true;
  }

  bool _startTransform(Offset? grab) {
    final layer = activeLayer;
    if (layer == null || transformRefusal != null) return false;
    final maskOnly = _transformsMaskOnly(layer);
    final sel = !maskOnly && hasSelection ? selection! : null;
    if (sel != null &&
        grab != null &&
        sel.alphaAt(grab.dx.floor(), grab.dy.floor()) == 0) {
      return false;
    }
    img.Image? floating;
    (img.Image, int, int)? rest;
    GrayPlane? mask;
    final Rect frame;
    if (maskOnly) {
      mask = layer.fullMask()!;
      final b = mask.bounds;
      if (b == null) return false; // the same everywhere: nothing to move
      frame = b;
    } else {
      // The whole layer, off-canvas pixels included, so moving it never
      // loses what is past the edge.
      final (full, fx, fy) = layer.fullPixels();
      var part = full;
      var px = fx, py = fy;
      if (sel != null) {
        final b = sel.bounds!;
        px = b.left.floor();
        py = b.top.floor();
        part = img.Image(
          width: b.right.ceil() - px,
          height: b.bottom.ceil() - py,
          numChannels: 4,
        );
        final left = img.Image.from(full);
        for (var y = 0; y < part.height; y++) {
          for (var x = 0; x < part.width; x++) {
            final m = sel.alphaAt(px + x, py + y);
            if (m == 0) continue;
            final p = pixelAt(layer.image, px + x, py + y);
            if (p.a == 0) continue;
            final a = (p.a * m / 255).round();
            setPx(part, x, y, (r: p.r, g: p.g, b: p.b, a: a));
            setPx(left, px + x - fx, py + y - fy, (
              r: p.r,
              g: p.g,
              b: p.b,
              a: p.a - a,
            ));
          }
        }
        rest = (left, fx, fy);
      }
      final b = alphaBounds(part);
      if (b == null) return false;
      frame = b.shift(Offset(px.toDouble(), py.toDouble()));
      floating = cropWindow(
        part,
        px,
        py,
        frame.left.toInt(),
        frame.top.toInt(),
        frame.width.toInt(),
        frame.height.toInt(),
      );
      if (layer.maskLinked) mask = layer.fullMask();
    }
    // snapshot before the pixels are lifted (undo restores this)
    final before = doc.cloneDeep();
    _session = _TransformSession(
      doc: doc,
      selectionVersion: selectionVersion,
      before: before,
      source: before.layerById(layer.id)!,
      selection: selection?.clone(),
      whole: sel == null,
      frame: frame,
      floating: floating,
      rest: rest,
      mask: mask,
    );
    transformQuad = _session!.startQuad;
    floatingVersion++;
    return true;
  }

  /// A drag begins: take the pixels out of the layer.
  void liftTransform() {
    final s = _session;
    final layer = doc.layerById(_floatingLayerId ?? '');
    if (s == null || s.lifted || layer == null) return;
    s.lifted = true;
    if (layer.hasPixels) _setRest(layer, s);
    _touch();
  }

  void _setRest(PhotoLayer layer, _TransformSession s) {
    final (rest, x, y) =
        s.rest ??
        (img.Image(width: doc.width, height: doc.height, numChannels: 4), 0, 0);
    layer.setFullPixels(rest, x, y, doc.width, doc.height);
  }

  void setTransformQuad(List<Offset> q) {
    if (!transformActive || q.length != 4) return;
    final was = transformChanged;
    transformQuad = q;
    if (was == transformChanged) {
      pingView();
    } else {
      notifyListeners();
    }
  }

  /// A drag ends: put the pixels into the layer where the frame is now.
  /// They are always taken from the original, so any number of drags costs
  /// no quality.
  void settleTransform() {
    final s = _session;
    final layer = doc.layerById(_floatingLayerId ?? '');
    if (s == null || layer == null || !s.lifted) return;
    s.lifted = false;
    if (!transformChanged) {
      _putBack(layer, s.source);
      _touch();
      return;
    }
    final floating = s.floating;
    if (layer.hasPixels) {
      if (floating == null) {
        final (full, x, y) = s.source.fullPixels();
        layer.setFullPixels(full, x, y, doc.width, doc.height);
      } else {
        _setRest(layer, s);
        _warpIntoLayer(layer, floating, s.frame, transformQuad);
      }
    }
    final mask = s.mask;
    if (mask != null) {
      var next = warpGray(mask, s.frame, transformQuad, doc.width, doc.height);
      final sel = s.selection;
      if (!s.whole && sel != null) {
        // only the selected part of the mask went along
        final moved = _warpSelection(sel);
        final here = mask.window(0, 0, doc.width, doc.height);
        for (var i = 0; i < here.px.length; i++) {
          final a = moved.px[i];
          if (a == 0) continue;
          here.px[i] =
              ((next.at(i % doc.width, i ~/ doc.width) * a +
                          here.px[i] * (255 - a)) /
                      255)
                  .round();
        }
        final kept = mask.window(mask.x, mask.y, mask.w, mask.h);
        for (var y = 0; y < doc.height; y++) {
          final at = (y - kept.y) * kept.w - kept.x;
          kept.px.setRange(at, at + doc.width, here.px, y * doc.width);
        }
        next = kept;
      }
      layer.setFullMask(next, doc.width, doc.height);
    }
    layer.version++;
    _touch();
  }

  /// The selection carried along with the frame, canvas-sized.
  GrayPlane _warpSelection(SelectionMask sel) => warpGray(
    GrayPlane(sel.alpha, 0, 0, sel.width, sel.height, 0),
    floatingSrcRect,
    transformQuad,
    doc.width,
    doc.height,
  ).window(0, 0, doc.width, doc.height);

  void _putBack(PhotoLayer layer, PhotoLayer source) {
    final copy = source.cloneDeep();
    layer
      ..image = copy.image
      ..extent = copy.extent
      ..extentX = copy.extentX
      ..extentY = copy.extentY
      ..mask = copy.mask
      ..maskExtent = copy.maskExtent
      ..maskExtentX = copy.maskExtentX
      ..maskExtentY = copy.maskExtentY
      ..maskOutside = copy.maskOutside
      ..version += 1;
  }

  /// The "Apply" button: done with the transform tool.
  void applyTransform() {
    commitTransform();
    setTool(ToolType.move);
  }

  /// The "Cancel" button: the layer stays as it was.
  void dismissTransform() {
    cancelTransform();
    setTool(ToolType.move);
  }

  /// Rotate, mirror or reset the frame of the transform tool.
  void changeTransform(List<Offset> Function(List<Offset> quad) change) {
    final s = _session;
    if (s == null) return;
    s.lifted = true;
    transformQuad = change(transformQuad);
    settleTransform();
  }

  void resetTransform() {
    final s = _session;
    if (s != null) changeTransform((_) => s.startQuad);
  }

  bool get transformChanged {
    final s = _session;
    if (s == null) return false;
    final start = s.startQuad;
    for (var i = 0; i < 4; i++) {
      if ((transformQuad[i] - start[i]).distance > 0.01) return true;
    }
    return false;
  }

  void _clearTransform() {
    _session = null;
    transformQuad = const [];
    _transformTried = null;
  }

  /// Применить трансформацию: один шаг отмены на всю сессию.
  void commitTransform() {
    if (_session == null) return;
    _holdFrame = true;
    try {
      _commitTransform(_session!);
    } finally {
      _holdFrame = false;
    }
  }

  void _commitTransform(_TransformSession s) {
    settleTransform();
    final layer = doc.layerById(s.source.id);
    if (layer == null || !transformChanged) {
      _clearTransform();
      notifyListeners();
      return;
    }
    _adjustEditKey = null;
    _addUndo(_HistoryEntry(s.before, s.selection, _geom));
    SelectionMask? voids;
    if (s.floating != null) {
      if (s.whole) {
        _geom = _Geom(_geom, layer.id, s.frame, transformQuad);
      } else {
        final moved = _warpSelection(s.selection!);
        final next = SelectionMask(doc.width, doc.height, moved.px);
        selection = next.isEmpty ? null : next;
        selectionVersion++;
      }
      if (layer.kind == LayerKind.text) _transformText(layer, s);
      if (fillVoidsAfterTransform && layer.kind == LayerKind.raster) {
        voids = _voids(s.source.image, layer.image);
      }
    }
    _clearTransform();
    _touch();
    if (voids != null) {
      _aiFillLayer(layer, voids, useComposite: false, record: false);
    }
  }

  /// Moved or evenly scaled text stays text, anything else becomes pixels.
  void _transformText(PhotoLayer layer, _TransformSession s) {
    final data = layer.text;
    if (data == null) return;
    final q = transformQuad, r = s.frame;
    final scale = (q[1].dx - q[0].dx) / r.width;
    final even =
        scale > 0 &&
        [
          for (final (i, p) in s.startQuad.indexed)
            (q[i] - q[0] - (p - r.topLeft) * scale).distance,
        ].every((d) => d < 0.5);
    if (!even) {
      layer
        ..kind = LayerKind.raster
        ..text = null;
      return;
    }
    final at = q[0] + (Offset(data.x, data.y) - r.topLeft) * scale;
    data
      ..x = at.dx
      ..y = at.dy;
    if ((scale - 1).abs() < 1e-3) return;
    data.fontSize *= scale;
    _sharpenText(layer, quadBounds(q));
  }

  /// Draw scaled text again at its new size, unless it would wrap
  /// differently there.
  Future<void> _sharpenText(PhotoLayer layer, Rect expected) async {
    final image = layer.image;
    final data = layer.text!.clone();
    final img.Image drawn;
    try {
      drawn = await renderTextImage(data);
    } catch (_) {
      return; // the scaled pixels stay
    }
    final b = alphaBounds(drawn);
    if (_disposed ||
        b == null ||
        !identical(layer.image, image) ||
        !identical(doc.layerById(layer.id), layer) ||
        layer.extent != null) {
      return;
    }
    final tol = 2 + 0.03 * math.max(expected.width, expected.height);
    if ((b.topLeft - expected.topLeft).distance > tol ||
        (b.bottomRight - expected.bottomRight).distance > tol) {
      return;
    }
    // while it is framed the frame holds the old pixels
    if (_floatingLayerId == layer.id) {
      if (transformChanged || transformLifted) return;
      _clearTransform();
    }
    layer.image = drawn;
    layer.version++;
    _touch();
  }

  /// Pixels that had content before a move and are empty after it.
  SelectionMask? _voids(img.Image before, img.Image after) {
    if (before.width != after.width || before.height != after.height) {
      return null;
    }
    final b = before.getBytes(order: img.ChannelOrder.rgba);
    final a = after.getBytes(order: img.ChannelOrder.rgba);
    final m = SelectionMask(after.width, after.height);
    var any = false;
    for (var i = 0; i < m.alpha.length; i++) {
      final lost = b[i * 4 + 3] - a[i * 4 + 3];
      if (b[i * 4 + 3] > 0 && lost > 0) {
        m.alpha[i] = (lost * 255 ~/ b[i * 4 + 3]).clamp(0, 255);
        any = true;
      }
    }
    return any ? m : null;
  }

  /// Warp [floating] into the layer's full pixel buffer (canvas plus
  /// off-canvas area), growing it so nothing past the canvas edge is lost.
  void _warpIntoLayer(
    PhotoLayer layer,
    img.Image floating,
    Rect srcRect,
    List<Offset> quad,
  ) {
    final (full, fx, fy) = layer.fullPixels();
    var x0 = fx, y0 = fy, x1 = fx + full.width, y1 = fy + full.height;
    // keep the off-canvas area bounded (a few canvases around the doc)
    final limX = doc.width * 3, limY = doc.height * 3;
    for (final p in quad) {
      x0 = math.min(x0, p.dx.floor().clamp(-limX, limX));
      y0 = math.min(y0, p.dy.floor().clamp(-limY, limY));
      x1 = math.max(x1, p.dx.ceil().clamp(-limX, limX + doc.width));
      y1 = math.max(y1, p.dy.ceil().clamp(-limY, limY + doc.height));
    }
    final dst = cropWindow(full, fx, fy, x0, y0, x1 - x0, y1 - y0);
    final off = Offset(-x0.toDouble(), -y0.toDouble());
    warpPerspectiveInto(dst, floating, srcRect.shift(off), [
      for (final p in quad) p + off,
    ]);
    layer.setFullPixels(dst, x0, y0, doc.width, doc.height);
  }

  /// Отменить трансформацию: вернуть слой как был,
  /// историю не трогаем (снапшот так и не попал в стек).
  void cancelTransform() {
    final s = _session;
    if (s == null) return;
    final layer = doc.layerById(s.source.id);
    final touched = s.lifted || transformChanged;
    if (layer != null && touched) _putBack(layer, s.source);
    _clearTransform();
    _holdFrame = true;
    touched ? _touch() : notifyListeners();
    _holdFrame = false;
  }

  // --- Selection -----------------------------------------------------------
  void setSelection(
    SelectionMask? mask, {
    bool applyFeather = true,
    SelectionCombine? mode,
    bool record = true,
  }) {
    final combine = mode ?? selectionCombine;
    if (record) pushSelectionHistory();
    if (mask == null) {
      selection = null;
    } else {
      var next = mask;
      if (applyFeather && featherRadius > 0) {
        next = mask.clone()..feather(featherRadius);
      }
      if (combine == SelectionCombine.replace || selection == null) {
        if (combine == SelectionCombine.subtract ||
            combine == SelectionCombine.intersect) {
          // Nothing to subtract from / intersect with.
          selection = selection == null ? null : next;
          selectionVersion++;
          notifyListeners();
          return;
        }
        selection = next;
      } else {
        selection = selection!.clone()..combineWith(next, combine);
      }
      if (selection != null && selection!.isEmpty) selection = null;
    }
    selectionVersion++;
    notifyListeners();
  }

  /// Set how the next selection made with a selection tool combines with the
  /// existing one (replace / add / subtract / intersect / xor). Only
  /// meaningful when a selection tool is active.
  void setSelectionCombine(SelectionCombine mode) {
    selectionCombine = mode;
    notifyListeners();
  }

  // --- Two-colour system ---------------------------------------------------
  void setPrimaryColor(int argb) {
    foregroundArgb = argb;
    notifyListeners();
  }

  void setSecondaryColor(int argb) {
    backgroundArgb = argb;
    notifyListeners();
  }

  /// Swap primary and secondary colours (X).
  void swapColors() {
    final tmp = foregroundArgb;
    foregroundArgb = backgroundArgb;
    backgroundArgb = tmp;
    notifyListeners();
  }

  /// Reset to the default black primary / white secondary (D).
  void resetColors() {
    foregroundArgb = defaultPrimary;
    backgroundArgb = defaultSecondary;
    notifyListeners();
  }

  bool get colorsAreDefault =>
      foregroundArgb == defaultPrimary && backgroundArgb == defaultSecondary;

  void clearSelection({bool notify = true, bool record = true}) {
    if (record && selection != null) pushSelectionHistory();
    commitTransform();
    selection = null;
    selectionVersion++;
    if (notify) notifyListeners();
  }

  void changeSelectionEdge(SelectionChange change, int pixels) {
    if (!hasSelection || pixels < 1) return;
    final next = selection!.clone();
    switch (change) {
      case SelectionChange.grow:
        next.dilate(pixels);
      case SelectionChange.shrink:
        next.erode(pixels);
      case SelectionChange.feather:
        next.feather(pixels);
      case SelectionChange.closeGaps:
        next.closeGaps(pixels);
    }
    setSelection(next, applyFeather: false, mode: SelectionCombine.replace);
  }

  void invertSelection() {
    pushSelectionHistory();
    if (selection == null) {
      selection = SelectionMask.filled(doc.width, doc.height);
    } else {
      selection!.invert();
    }
    selectionVersion++;
    notifyListeners();
  }

  /// Select all.
  void selectAll() => setSelection(
    SelectionMask.filled(doc.width, doc.height),
    applyFeather: false,
  );

  void cutSelectionToNewLayer() {
    final layer = activeLayer;
    final sel = selection;
    if (layer == null || sel == null || layer.locked) return;
    if (!layer.hasPixels) return;
    pushHistory();
    final created = extractSelectionToNewLayer(doc, layer, sel, cut: true);
    activeLayerId = created.id;
    _touch();
  }

  void copySelectionToNewLayer() {
    final layer = activeLayer;
    final sel = selection;
    if (layer == null || sel == null) return;
    if (!layer.hasPixels) return;
    pushHistory();
    final created = extractSelectionToNewLayer(doc, layer, sel);
    activeLayerId = created.id;
    _touch();
  }

  void deleteSelection() {
    final layer = activeLayer;
    final sel = selection;
    if (layer == null || sel == null || layer.locked) return;
    if (!isEditingMask && !layer.hasPixels) return;
    pushHistory();
    if (isEditingMask) {
      // На маске «удалить выделение» = спрятать его (увести к чёрному).
      final m = layer.mask!;
      for (var y = 0; y < m.height; y++) {
        for (var x = 0; x < m.width; x++) {
          final a = sel.alphaAt(x, y);
          if (a == 0) continue;
          final p = pixelAt(m, x, y);
          final lum = (p.r + p.g + p.b) / 3;
          final nv = (lum * (255 - a) / 255).round().clamp(0, 255);
          setPx(m, x, y, (r: nv, g: nv, b: nv, a: 255));
        }
      }
      layer.version++;
      _touch();
      return;
    }
    deleteSelectionPixels(layer, sel);
    _touch();
  }

  void fillSelectionWithForeground() {
    final layer = activeLayer;
    if (layer == null || layer.locked) return;
    if (!isEditingMask && !layer.hasPixels) return;
    pushHistory();
    if (isEditingMask) {
      // Заливка маски серым по яркости переднего плана.
      final gray = _maskGray(foregroundArgb).r;
      final m = layer.mask!;
      final sel = selection;
      for (var y = 0; y < m.height; y++) {
        for (var x = 0; x < m.width; x++) {
          final t =
              brushOpacity * (sel == null ? 1.0 : sel.alphaAt(x, y) / 255);
          if (t <= 0) continue;
          final p = pixelAt(m, x, y);
          final lum = (p.r + p.g + p.b) / 3;
          final nv = (lum + (gray - lum) * t).round().clamp(0, 255);
          setPx(m, x, y, (r: nv, g: nv, b: nv, a: 255));
        }
      }
      layer.version++;
      _touch();
      return;
    }
    final color = rgbaFromArgb(foregroundArgb);
    if (selection != null && hasSelection) {
      fillSelection(
        layer,
        selection!,
        color,
        opacity: brushOpacity,
        blend: brushBlend,
      );
    } else {
      fillLayer(layer, color, opacity: brushOpacity);
    }
    _touch();
  }

  // --- Painting commits (called by the canvas on pointer-up) ---------------
  void commitBrushStroke(
    List<Offset> points,
    List<double> pressures, {
    required bool erase,
    List<double>? widths,
  }) {
    final layer = activeLayer;
    if (layer == null || layer.locked || points.isEmpty) return;
    if (!isEditingMask && !layer.hasPixels) return;
    pushHistory();
    if (isEditingMask) {
      // Маска: кисть рисует оттенком серого переднего плана (белый = показать,
      // чёрный = спрятать, промежуточные — полупрозрачная маска), ластик — белым.
      drawStroke(
        layer.mask!,
        points,
        pressures: pressures,
        widths: widths,
        dynamics: brushDynamics,
        radius: brushSize / 2,
        hardness: brushHardness,
        color: erase
            ? (r: 255, g: 255, b: 255, a: 255)
            : _maskGray(foregroundArgb),
        opacity: brushOpacity,
        blend: BlendMode.normal,
        erase: false,
        mask: selection,
      );
    } else {
      drawStroke(
        layer.image,
        points,
        pressures: pressures,
        widths: widths,
        dynamics: brushDynamics,
        radius: brushSize / 2,
        hardness: brushHardness,
        color: rgbaFromArgb(foregroundArgb),
        opacity: brushOpacity,
        blend: brushBlend,
        erase: erase,
        mask: selection,
      );
    }
    layer.version++;
    _touch();
  }

  BrushDynamics get brushDynamics => BrushDynamics(
    size: BrushPrefs.instance.pressureSize,
    opacity: BrushPrefs.instance.pressureOpacity,
  );

  /// Change [BrushPrefs] and keep them.
  void setBrushPrefs(void Function(BrushPrefs prefs) change) {
    change(BrushPrefs.instance);
    BrushPrefs.instance.save();
    notifyListeners();
  }

  // --- Clone stamp ----------------------------------------------------------

  /// Where the sample was taken; null = the next tap takes it.
  Offset? stampSource;

  /// Painted place − sampled place, kept between strokes when
  /// [stampAligned]. Null until the first stroke after taking a sample.
  Offset? stampDelta;

  /// The next tap takes a new sample.
  bool stampPicking = false;

  /// The sample moves along with the brush from stroke to stroke; off: every
  /// stroke starts again at the sampled place.
  bool stampAligned = true;

  /// Copy what is visible instead of the active layer's own pixels.
  bool stampAllLayers = false;

  bool get stampNeedsSample => stampPicking || stampSource == null;

  void setStampSource(Offset? p) {
    stampSource = p;
    stampDelta = null;
    stampPicking = false;
    notifyListeners();
  }

  void setStampPicking(bool v) {
    stampPicking = v;
    notifyListeners();
  }

  void setStampAligned(bool v) {
    stampAligned = v;
    if (!v) stampDelta = null;
    notifyListeners();
  }

  void setStampAllLayers(bool v) {
    stampAllLayers = v;
    notifyListeners();
  }

  /// Painted − sampled place for a stroke that starts at [p].
  Offset? stampDeltaAt(Offset p) {
    final from = stampSource;
    if (from == null) return null;
    return (stampAligned ? stampDelta : null) ?? p - from;
  }

  /// Stamp along [points]. False when nothing could be painted.
  bool commitCloneStroke(
    List<Offset> points,
    List<double> pressures, {
    List<double>? widths,
  }) {
    final layer = activeLayer;
    if (layer == null || layer.locked || points.isEmpty) return false;
    if (isEditingMask || layer.kind != LayerKind.raster) return false;
    final delta = stampDeltaAt(points.first);
    if (delta == null) return false;
    final source = stampAllLayers
        ? compositeDocument(doc)
        : img.Image.from(layer.image);
    pushHistory();
    cloneStroke(
      layer.image,
      source,
      points,
      delta: delta,
      radius: brushSize / 2,
      hardness: brushHardness,
      opacity: brushOpacity,
      pressures: pressures,
      widths: widths,
      dynamics: brushDynamics,
      mask: hasSelection ? selection : null,
    );
    if (stampAligned) stampDelta = delta;
    layer.version++;
    _touch();
    return true;
  }

  // --- Frequency separation -------------------------------------------------

  /// Split the active layer into a group with "Tone" (colours and light) and
  /// "Texture" (fine detail) to retouch them apart. The original stays below,
  /// hidden. Returns the group, or null when there is nothing to split or the
  /// picture was edited meanwhile.
  Future<PhotoLayer?> separateActiveLayer(double radius) async {
    final layer = activeLayer;
    if (layer == null || layer.locked || layer.kind != LayerKind.raster) {
      return null;
    }
    if (filterBusy || fillBusy || refineBusy) return null;
    if (transformActive) commitTransform();
    filterBusy = true;
    notifyListeners();
    try {
      final before = revision;
      final (tone, texture) = await separateFrequenciesInBackground(
        layer.image,
        radius,
      );
      final pos = doc.positionOf(layer.id);
      if (_disposed || revision != before || transformActive || pos == null) {
        return null;
      }
      pushHistory();
      final toneLayer = PhotoLayer(id: newLayerId(), name: 'Tone', image: tone);
      final textureLayer = PhotoLayer(
        id: newLayerId(),
        name: 'Texture',
        image: texture,
        blend: BlendMode.linearLight,
      )..clippedToPrevious = true;
      final group =
          PhotoLayer.group(
              width: doc.width,
              height: doc.height,
              name: 'Retouch: ${layer.name}',
              children: [toneLayer, textureLayer],
            )
            ..opacity = layer.opacity
            ..blend = layer.blend
            ..passThrough = false
            ..clippedToPrevious = layer.clippedToPrevious
            ..mask = layer.mask == null ? null : img.Image.from(layer.mask!)
            ..maskEnabled = layer.maskEnabled
            ..maskDensity = layer.maskDensity;
      layer.visible = false;
      pos.$1.insert(pos.$2 + 1, group);
      activeLayerId = toneLayer.id;
      editTarget = EditTarget.pixels;
      _touch();
      return group;
    } finally {
      filterBusy = false;
      notifyListeners();
    }
  }

  // --- Replace the background ----------------------------------------------

  /// What the active layer shows of the subject: the selection when there is
  /// one, else the layer's mask, else its own transparency. Null when the
  /// layer fills the canvas, so nothing says what the subject is.
  Uint8List? subjectAlpha() {
    final layer = activeLayer;
    if (layer == null || layer.kind != LayerKind.raster) return null;
    final sel = hasSelection ? selection : null;
    final mask = layer.maskEnabled ? layer.mask : null;
    final out = Uint8List(doc.width * doc.height);
    var some = false, gap = false;
    for (var i = 0, y = 0; y < doc.height; y++) {
      for (var x = 0; x < doc.width; x++, i++) {
        var v = layer.image.getPixel(x, y).a.toInt();
        if (mask != null && v > 0) {
          final m = mask.getPixel(x, y);
          final shown = 1 - (1 - (m.r + m.g + m.b) / 765) * layer.maskDensity;
          v = (v * shown).round();
        }
        if (sel != null) v = v * sel.alpha[i] ~/ 255;
        out[i] = v;
        if (v > 127) some = true;
        if (v < 128) gap = true;
      }
    }
    return some && gap ? out : null;
  }

  /// Selects what the active layer shows (its mask or transparency).
  bool selectLayerShape() {
    final old = selection;
    selection = null;
    final alpha = subjectAlpha();
    selection = old;
    if (alpha == null) return false;
    setSelection(
      SelectionMask(doc.width, doc.height, alpha),
      applyFeather: false,
      mode: SelectionCombine.replace,
    );
    return true;
  }

  /// Cuts the subject of the active layer out ([subjectAlpha]) and puts a new
  /// background behind it, each on its own layer. The original stays below,
  /// hidden. Returns the subject layer, or null when nothing was changed.
  Future<PhotoLayer?> replaceActiveBackground(
    BackgroundSettings settings, {
    img.Image? picture,
  }) async {
    final layer = activeLayer;
    if (layer == null || layer.locked || layer.kind != LayerKind.raster) {
      return null;
    }
    if (filterBusy || fillBusy || refineBusy) return null;
    if (transformActive) commitTransform();
    final alpha = subjectAlpha();
    if (alpha == null) return null;
    filterBusy = true;
    notifyListeners();
    try {
      final before = revision;
      final parts = await replaceBackgroundInBackground(
        layer.image,
        alpha,
        settings,
        picture: picture,
      );
      final pos = doc.positionOf(layer.id);
      if (_disposed || revision != before || transformActive || pos == null) {
        return null;
      }
      pushHistory();
      // The mask holds the whole cut-out, so every hidden pixel can be
      // painted back.
      final subject = PhotoLayer(
        id: newLayerId(),
        name: 'Subject',
        image: parts.subject,
        opacity: layer.opacity,
        blend: layer.blend,
        mask: _maskFromSelection(SelectionMask(doc.width, doc.height, alpha)),
      );
      final light = PhotoLayer.adjustmentLayer(name: 'Match light')
        ..clippedToPrevious = true;
      light.adjustment!.tone
        ..temperature = parts.temperature
        ..exposure = parts.exposure;
      layer.visible = false;
      pos.$1.insertAll(pos.$2 + 1, [
        if (parts.background != null)
          PhotoLayer(
            id: newLayerId(),
            name: 'New background',
            image: parts.background!,
          ),
        subject,
        if (parts.temperature != 0 || parts.exposure != 0) light,
      ]);
      selection = null;
      selectionVersion++;
      activeLayerId = subject.id;
      editTarget = EditTarget.pixels;
      _touch();
      return subject;
    } finally {
      filterBusy = false;
      notifyListeners();
    }
  }

  void commitGradient(Offset start, Offset end) {
    final layer = activeLayer;
    if (layer == null || layer.locked) return;
    if (!isEditingMask && !layer.hasPixels) return;
    pushHistory();
    applyGradient(
      isEditingMask ? layer.mask! : layer.image,
      start: start,
      end: end,
      kind: gradientKind,
      stops: gradientStops,
      blend: gradientBlend,
      opacity: gradientOpacity,
      mask: selection,
    );
    layer.version++;
    _touch();
  }

  /// Серый для маски из яркости цвета: белый переднего плана = показать,
  /// чёрный = спрятать, промежуточные цвета — полутона маски.
  Rgba _maskGray(int argb) {
    final c = rgbaFromArgb(argb);
    final g = ((c.r + c.g + c.b) / 3).round().clamp(0, 255);
    return (r: g, g: g, b: g, a: 255);
  }

  int commitFloodFill(Offset seed, {double? tolerance}) {
    final layer = activeLayer;
    if (layer == null || layer.locked) return 0;
    if (!isEditingMask && !layer.hasPixels) return 0;
    pushHistory();
    final n = floodFill(
      isEditingMask ? layer.mask! : layer.image,
      seed: seed,
      color: isEditingMask
          ? _maskGray(foregroundArgb)
          : rgbaFromArgb(foregroundArgb),
      tolerance: tolerance ?? wandTolerance,
      blend: isEditingMask ? BlendMode.normal : brushBlend,
      opacity: brushOpacity,
      mask: selection,
    );
    layer.version++;
    _touch();
    return n;
  }

  /// Eyedropper: sample the *flattened* composite at a document point.
  Rgba? sampleColor(Offset docPoint) {
    final x = docPoint.dx.floor(), y = docPoint.dy.floor();
    if (x < 0 || y < 0 || x >= doc.width || y >= doc.height) return null;
    return pixelAt(edgeSource, x, y);
  }

  /// Picking / AI selection ------------------------------------------------
  SelectionMask? wandAt(Offset point) {
    final layer = activeLayer;
    if (layer == null) return null;
    final src = _selectionSource(layer);
    return magicWand(src, point, wandTolerance);
  }

  Future<SelectionMask?> aiAt(Offset point) async {
    final layer = activeLayer;
    if (layer == null) return null;
    final src = _selectionSource(layer);
    aiBusy = true;
    notifyListeners();
    SelectionMask? result;
    String used = '';
    if (selectionModel == SelectionModel.sam2 && sam2Ready) {
      result = await _sam2.segment(src, point);
      if (result != null) used = 'SAM 2';
    } else if (selectionModel == SelectionModel.mobileSam &&
        await _waitForAi()) {
      result = await _segmenter.segment(src, point);
      if (result != null) used = 'MobileSAM';
    }
    result
      ?..dropSpecks(point.dx.floor(), point.dy.floor())
      ..extendToBorder();
    if (result == null) {
      result = smartSelect(src, point, smartTolerance);
      used = 'Smart select (fallback)';
    }
    aiBusy = false;
    aiStatus = used == 'MobileSAM'
        ? 'MobileSAM ready'
        : used == 'SAM 2'
        ? 'SAM 2 ready'
        : 'Smart select (MobileSAM unavailable)';
    notifyListeners();
    return result;
  }

  /// Refine the current selection using SAM guided by the selection itself
  /// as a mask hint. Use this after drawing a lasso/rectangle around an
  /// object: SAM finds the object inside the drawn area.
  ///
  /// SAM 2 on a phone can take minutes: [refineTimeout] caps the wait and,
  /// on timeout, falls back to MobileSAM or the built-in edge-aware filter.
  Future<bool> aiRefineSelection() async {
    final layer = activeLayer;
    final sel = selection;
    if (layer == null || sel == null || sel.isEmpty) return false;
    if (fillBusy || refineBusy) return false;
    refineBusy = true;
    refineProgress = 0;
    refineStatus = selectionModel == SelectionModel.sam2 && sam2Ready
        ? 'SAM 2 уточняет границы…'
        : 'Уточнение границ…';
    notifyListeners();
    try {
      final src = _selectionSource(layer);
      SelectionMask? refined;
      String used = '';
      Future<void> runSegment() async {
        if (selectionModel == SelectionModel.sam2 && sam2Ready) {
          final bounds = sel.bounds;
          if (bounds != null) {
            refined = await _sam2.segment(src, bounds.center, maskHint: sel);
            if (refined != null) used = 'SAM 2';
          }
        } else if (selectionModel == SelectionModel.mobileSam &&
            await _waitForAi()) {
          final bounds = sel.bounds;
          if (bounds != null) {
            refined = await _segmenter.segment(
              src,
              bounds.center,
              maskHint: sel,
            );
            if (refined != null) used = 'MobileSAM';
          }
        }
      }

      try {
        await runSegment().timeout(
          refineTimeout,
          onTimeout: () {
            refineStatus =
                'SAM 2 не уложился в ${refineTimeout.inSeconds} с — отмена';
            refineProgress = 0;
          },
        );
      } on TimeoutException {
        // fall through: refined stays null, we fall back below
      }
      refineProgress = 1;
      final result = refined?..extendToBorder();
      if (result != null && !result.isEmpty) {
        setSelection(
          result,
          applyFeather: false,
          mode: SelectionCombine.replace,
        );
        refineLastEngine = used;
        refineStatus = 'Границы уточнены ($used)';
        return true;
      }
      refineLastEngine = used.isEmpty ? 'no match' : used;
      refineStatus = used.isEmpty ? 'Совпадений не найдено' : used;
      return false;
    } finally {
      refineBusy = false;
      refineProgress = 0;
      notifyListeners();
    }
  }

  /// Selection source: active layer's pixels, falling back to the
  /// composite when the active layer is (nearly) transparent there.
  img.Image _selectionSource(PhotoLayer layer) {
    // Groups / adjustment layers have no pixels: sample what is visible.
    if (!layer.hasPixels) return compositeDocument(doc);
    return layer.image;
  }

  img.Image? _edgeSource;
  int _edgeSourceRev = -1;

  /// Flattened image the magnetic lasso snaps to (cached per revision).
  img.Image get edgeSource {
    if (_edgeSource == null || _edgeSourceRev != revision) {
      _edgeSource = compositeDocument(doc);
      _edgeSourceRev = revision;
    }
    return _edgeSource!;
  }

  Future<bool> _waitForAi() async {
    if (aiReady) return true;
    // Give initialisation a short grace period, then fall back.
    try {
      return await _completer.future.timeout(
        const Duration(seconds: 8),
        onTimeout: () => aiReady,
      );
    } catch (_) {
      return aiReady;
    }
  }

  /// Fit the whole document into a viewport of [viewport] px with padding.
  void fitView(Rect viewport) {
    if (viewport.isEmpty) return;
    final sx = viewport.width / doc.width;
    final sy = viewport.height / doc.height;
    viewScale = math.min(sx, sy).clamp(0.05, 8.0);
    viewOffset = Offset(
      viewport.left + (viewport.width - doc.width * viewScale) / 2,
      viewport.top + (viewport.height - doc.height * viewScale) / 2,
    );
    pingView();
  }

  // --- AI fill (LaMa inpainting) -------------------------------------------

  final LamaInpainter _inpainter = LamaInpainter();

  /// Test hook: replaces the model pass (null = LaMa when available).
  InpaintPass? inpaintPassOverride;

  /// Which engine produces the AI fill of a selection.
  FillEngine fillEngine = FillEngine.lama;

  /// After a move / transform, fill the hole it leaves with the AI fill.
  bool fillVoidsAfterTransform = false;

  bool fillBusy = false;
  double fillProgress = 0;

  /// The model is still being loaded (first fill): nothing is painted yet.
  bool fillLoading = false;

  /// Why the last fill gave no result (the picture changed too much while
  /// it ran); null = it was fine.
  String? fillNote;

  _FillJob? _fillJob;

  /// The area being filled right now, in the coordinates it had when the
  /// fill started; [fillAreaMatrix] maps it to where the layer is now.
  SelectionMask? get fillArea => _fillJob?.hole;

  /// Homography (row-major 3×3) for [fillArea]: follows moves of the layer
  /// made while it is being filled, a drag in progress included. Null when
  /// nothing is filled or the area no longer exists.
  List<double>? get fillAreaMatrix {
    final job = _fillJob;
    if (job == null || doc.layerById(job.layerId) == null) return null;
    final moves = _movesSince(job);
    if (moves == null) return null;
    var m = const <double>[1, 0, 0, 0, 1, 0, 0, 0, 1];
    for (final g in moves) {
      m = _mul3(homographyFromQuad(g.srcRect, g.quad), m);
    }
    if (transformActive && _floatingWhole && _floatingLayerId == job.layerId) {
      m = _mul3(homographyFromQuad(floatingSrcRect, transformQuad), m);
    }
    return m;
  }

  static List<double> _mul3(List<double> a, List<double> b) => [
    for (var r = 0; r < 3; r++)
      for (var k = 0; k < 3; k++)
        a[r * 3] * b[k] + a[r * 3 + 1] * b[3 + k] + a[r * 3 + 2] * b[6 + k],
  ];

  /// Transforms of the job's layer since the job started, oldest first;
  /// null when the geometry is not a continuation of that state (undone
  /// past it, cropped, another document).
  List<_Geom>? _movesSince(_FillJob job) {
    final out = <_Geom>[];
    _Geom? g = _geom;
    while (!identical(g, job.geom)) {
      if (g == null) return null;
      if (g.layerId == job.layerId) out.add(g);
      g = g.parent;
    }
    return out.reversed.toList();
  }

  /// What the last AI fill used ('LaMa' / 'built-in fill').
  String? aiLastEngine;

  /// Move tool: the moved frame snaps to the canvas edges and to the
  /// edges of the filled pixels of the other layers.
  bool moveSnap = true;

  void setMoveSnap(bool v) {
    moveSnap = v;
    notifyListeners();
  }

  /// Snap targets for the move tool (x edges, y edges), document coords:
  /// canvas edges and centre, and content bounds of the other visible
  /// layers.
  (List<double>, List<double>) moveSnapTargets() {
    final xs = <double>[0, doc.width / 2, doc.width.toDouble()];
    final ys = <double>[0, doc.height / 2, doc.height.toDouble()];
    for (final l in doc.allLayers) {
      if (!l.visible || !l.hasPixels || l.id == _floatingLayerId) continue;
      final (full, fx, fy) = l.fullPixels();
      final b = alphaBounds(full);
      if (b == null) continue;
      final r = b.shift(Offset(fx.toDouble(), fy.toDouble()));
      xs.addAll([r.left, r.center.dx, r.right]);
      ys.addAll([r.top, r.center.dy, r.bottom]);
    }
    return (xs, ys);
  }

  /// Load the fill network in the background (no-op in tests / without
  /// the model).
  void warmUpAiFill() {
    if (fillEngine == FillEngine.none || inpaintPassOverride != null) return;
    _refiner.dispose();
    _inpainter.init().catchError((_) => false);
  }

  void setFillVoidsAfterTransform(bool v) {
    if (v) warmUpAiFill();
    fillVoidsAfterTransform = v;
    notifyListeners();
  }

  void setFillEngine(FillEngine v) {
    fillEngine = v;
    notifyListeners();
  }

  /// Fills [hole] of [src] with the chosen engine.
  Future<img.Image> _runFill(
    img.Image src,
    SelectionMask hole,
    void Function(double) onProgress,
  ) async {
    final over = inpaintPassOverride;
    if (over != null) {
      aiLastEngine = 'LaMa';
      return inpaintImage(src, hole, pass: over, onProgress: onProgress);
    }
    // one big model in memory at a time
    _refiner.dispose();
    switch (fillEngine) {
      case FillEngine.lama:
        fillLoading = !_inpainter.ready;
        notifyListeners();
        final ok = await _inpainter.init();
        fillLoading = false;
        notifyListeners();
        if (ok && _inpainter.ready) {
          try {
            final out = await _inpainter.fill(
              src,
              hole,
              onProgress: onProgress,
            );
            aiLastEngine = 'LaMa';
            return out;
          } catch (e) {
            debugPrint('LaMa fill failed, using the built-in fill: $e');
          }
        }
      case FillEngine.none:
        break;
    }
    aiLastEngine = 'built-in fill';
    return fillInBackground(src, hole, onProgress: onProgress);
  }

  /// Fill the selection of the active layer with the AI fill. Context is
  /// the visible picture (all layers), the result goes into the layer.
  Future<bool> aiFillSelection() async {
    final layer = activeLayer;
    final sel = selection;
    if (layer == null || sel == null || sel.isEmpty) return false;
    if (fillBusy || refineBusy) return false;
    if (transformActive) commitTransform();
    if (layer.locked || layer.kind != LayerKind.raster) return false;
    return _aiFillLayer(layer, sel, useComposite: true, record: true);
  }

  Future<bool> _aiFillLayer(
    PhotoLayer layer,
    SelectionMask hole, {
    required bool useComposite,
    required bool record,
  }) async {
    if (fillBusy) return false;
    fillBusy = true;
    fillProgress = 0;
    fillNote = null;
    // the selection may be changed while the fill runs
    final job = _FillJob(
      layer.id,
      hole.clone(),
      _geom,
      img.Image.from(layer.image),
      revision,
    );
    _fillJob = job;
    notifyListeners();
    try {
      final src = useComposite ? compositeDocument(doc) : job.reference;
      final filled = await _runFill(src, job.hole, (v) {
        fillProgress = v;
        notifyListeners();
      });
      // the layer's pixels are lifted during a drag: wait for its end
      while (transformActive && !_disposed) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      if (_disposed) return false;
      return _applyFill(job, filled, record: record);
    } finally {
      fillBusy = false;
      fillLoading = false;
      _fillJob = null;
      notifyListeners();
    }
  }

  /// Put the result into the layer as it is now: moved with the layer, and
  /// without touching what was painted there while the fill ran.
  bool _applyFill(_FillJob job, img.Image filled, {required bool record}) {
    final w = job.hole.width, h = job.hole.height;
    final moves = _movesSince(job);
    final target = doc.layerById(job.layerId);
    if (moves == null ||
        target == null ||
        target.kind != LayerKind.raster ||
        doc.width != w ||
        doc.height != h) {
      fillNote = 'The filled layer is gone, the AI fill was dropped';
      return false;
    }
    // patch = the fill, its alpha = the hole
    var patch = img.Image.from(filled);
    final pb0 = patch.getBytes(order: img.ChannelOrder.rgba);
    for (var i = 0; i < w * h; i++) {
      pb0[i * 4 + 3] = job.hole.alpha[i];
    }
    var ref = job.reference;
    final full = Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
    for (final g in moves) {
      final m = homographyFromQuad(g.srcRect, g.quad);
      final quad = [
        for (final p in [
          full.topLeft,
          full.topRight,
          full.bottomRight,
          full.bottomLeft,
        ])
          applyHomography(m, p),
      ];
      img.Image warp(img.Image s) {
        final d = img.Image(width: w, height: h, numChannels: 4);
        warpPerspectiveInto(d, s, full, quad);
        return d;
      }

      patch = warp(patch);
      ref = warp(ref);
    }
    // a change made meanwhile needs its own undo step
    if (record || revision != job.revision) pushHistory();
    final fb = patch.getBytes(order: img.ChannelOrder.rgba);
    final rb = ref.getBytes(order: img.ChannelOrder.rgba);
    final ob = target.image.getBytes(order: img.ChannelOrder.rgba);
    const tol = 6; // resampling noise
    for (var i = 0; i < w * h; i++) {
      final j = i * 4;
      final m = fb[j + 3];
      if (m == 0) continue;
      final edited =
          ob[j + 3] > 0 &&
          (ob[j + 3] > rb[j + 3] + tol ||
              (ob[j] - rb[j]).abs() > tol ||
              (ob[j + 1] - rb[j + 1]).abs() > tol ||
              (ob[j + 2] - rb[j + 2]).abs() > tol);
      if (edited) continue;
      final a = m / 255;
      for (var ch = 0; ch < 3; ch++) {
        ob[j + ch] = (ob[j + ch] * (1 - a) + fb[j + ch] * a).round();
      }
      ob[j + 3] = math.max(ob[j + 3], m);
    }
    target.version++;
    _touch();
    return true;
  }

  // --- Refine edges (ViTMatte matting) -------------------------------------

  final EdgeRefiner _refiner = EdgeRefiner();

  /// Test hook: replaces the matting network pass.
  MattePass? mattePassOverride;

  /// Width of the uncertain band around the selection edge (px); 0 = auto
  /// (about 1.2% of the picture's longer side).
  double refineBand = 0;

  bool refineBusy = false;
  double refineProgress = 0;
  String refineStatus = '';

  /// Timeout for a SAM 2 / MobileSAM refine pass on-device. MobileSAM
  /// usually finishes in seconds; SAM 2 on a phone can take minutes, so we
  /// cap it and fall back gracefully rather than hanging forever.
  static const refineTimeout = Duration(seconds: 120);

  int get effectiveRefineBand => refineBand > 0
      ? refineBand.round()
      : math.max(6, (math.max(doc.width, doc.height) * 0.012).round());

  void setRefineBand(double v) {
    refineBand = v;
    notifyListeners();
  }

  /// Fit the selection to the object's boundary (hair, soft edges).
  Future<bool> refineSelectionEdgesAi() async {
    final sel = selection;
    if (sel == null || sel.isEmpty || refineBusy || fillBusy) return false;
    refineBusy = true;
    refineProgress = 0;
    refineStatus = 'Уточнение границ…';
    notifyListeners();
    try {
      MattePass? pass = mattePassOverride;
      if (pass == null && fillEngine != FillEngine.none) {
        _inpainter.dispose();
      }
      if (pass == null &&
          fillEngine != FillEngine.none &&
          await _refiner.init()) {
        pass = _refiner.runPass;
      }
      refineLastEngine = pass == null ? 'edge-aware filter' : 'ViTMatte';
      final refined =
          await refineSelectionEdges(
            compositeDocument(doc),
            sel,
            band: effectiveRefineBand,
            pass: pass,
            maxSide: EdgeRefiner.maxSide,
            maxTiles: EdgeRefiner.maxTiles,
            onProgress: (v) {
              refineProgress = v;
              notifyListeners();
            },
          ).timeout(
            refineTimeout,
            onTimeout: () {
              refineStatus =
                  'Уточнение не уложилось в ${refineTimeout.inSeconds} с — отмена';
              refineProgress = 0;
              return refineSelectionEdges(
                compositeDocument(doc),
                sel,
                band: effectiveRefineBand,
                pass: null,
                maxSide: EdgeRefiner.maxSide,
              );
            },
          );
      setSelection(
        refined,
        applyFeather: false,
        mode: SelectionCombine.replace,
      );
      refineProgress = 1;
      refineStatus = refineLastEngine == null
          ? 'Границы уточнены (встроенный фильтр)'
          : 'Границы уточнены ($refineLastEngine)';
      return true;
    } on TimeoutException {
      refineStatus =
          'Уточнение не уложилось в ${refineTimeout.inSeconds} с — отмена';
      refineProgress = 0;
      return false;
    } finally {
      refineBusy = false;
      refineProgress = 0;
      notifyListeners();
    }
  }

  bool _disposed = false;

  /// AI work may end after the editor was closed.
  @override
  void notifyListeners() {
    if (_disposed) return;
    _keepFrame();
    super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _view.dispose();
    _refiner.dispose();
    _inpainter.dispose();
    _segmenter.dispose();
    _sam2.dispose();
    super.dispose();
  }
}

/// Minimal completer (kept tiny to avoid extra imports in this file).
class _InitCompleter {
  bool _done = false;
  bool _value = false;
  final List<void Function(bool)> _waiters = [];

  Future<bool> get future => _done
      ? Future.value(_value)
      : Future(() async {
          while (!_done) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
          return _value;
        });

  void complete(bool v) {
    _done = true;
    _value = v;
    for (final w in _waiters) {
      w(v);
    }
    _waiters.clear();
  }
}

class _HistoryEntry {
  _HistoryEntry(this.doc, this.selection, this.geom);
  final PhotoDocument? doc;
  final SelectionMask? selection;
  final _Geom geom;
}

/// A layer, its selected part or its mask in the transform frame.
class _TransformSession {
  _TransformSession({
    required this.doc,
    required this.selectionVersion,
    required this.before,
    required this.source,
    required this.selection,
    required this.whole,
    required this.frame,
    required this.floating,
    required this.rest,
    required this.mask,
  });

  final PhotoDocument doc;
  final int selectionVersion;

  /// The document before it, and the layer in it.
  final PhotoDocument before;
  final PhotoLayer source;
  final SelectionMask? selection;

  /// The whole layer, not only what is selected.
  final bool whole;
  final Rect frame;

  /// The pixels in [frame]; null = the mask goes alone.
  final img.Image? floating;

  /// What stays in the layer; null = nothing.
  final (img.Image, int, int)? rest;

  /// The mask, when it goes along.
  final GrayPlane? mask;
  bool lifted = false;

  List<Offset> get startQuad => [
    frame.topLeft,
    frame.topRight,
    frame.bottomRight,
    frame.bottomLeft,
  ];
}

/// One step of the layers' geometry: [layerId] was transformed from
/// [srcRect] to [quad]. A node without a parent starts a new geometry
/// (document opened, canvas cropped).
class _Geom {
  _Geom(
    this.parent, [
    this.layerId,
    this.srcRect = Rect.zero,
    this.quad = const [],
  ]);
  final _Geom? parent;
  final String? layerId;
  final Rect srcRect;
  final List<Offset> quad;
}

/// The AI fill in progress.
class _FillJob {
  _FillJob(this.layerId, this.hole, this.geom, this.reference, this.revision);
  final String layerId;
  final SelectionMask hole;
  final _Geom geom;

  /// The layer's pixels at the start: what differs at the end was edited
  /// meanwhile and is kept.
  final img.Image reference;
  final int revision;
}
