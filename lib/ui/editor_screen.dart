import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import '../engine/filters.dart';
import 'background_dialog.dart';
import 'generate_dialog.dart';
import 'filter_dialog.dart';
import '../acp/mcp_server.dart' show McpToolError;
import '../control/app_control.dart';
import 'agent_panel.dart';
import 'control_dialog.dart';
import '../engine/blend.dart';
import '../engine/compositor.dart' show rgbaBytes;
import '../engine/magnetic_lasso.dart';
import '../engine/paint_ops.dart' show BrushDynamics;
import '../engine/selection.dart';
import '../engine/transform_ops.dart';
import '../model/document.dart';
import '../state/brush_prefs.dart';
import '../state/editor_controller.dart';

import 'package:glass_ui/glass_ui.dart';

import '../ai/edge_refiner.dart';
import '../ai/lama_inpainter.dart';
import '../ai/model_store.dart';
import '../io/open_image.dart';
import '../io/save_file.dart';

import 'ai_fill_overlay.dart';
import 'color_swatches.dart';
import 'composite_feed.dart';
import 'checkerboard.dart';
import 'controls.dart';
import 'layer_dock.dart';
import 'layer_style_dialog.dart';
import 'tool_options.dart';
import '../state/toolbar_prefs.dart';
import 'tools_menu.dart';
import 'app_icons.dart';

/// Main editor shell following the design guides: the canvas is the
/// main content and fills the available space first; header, tool dock
/// and panels float around it. Layout is decided from `LayoutBuilder`
/// constraints (WidthClass), never device type. Pointer handling
/// accepts touch, mouse and stylus (with palm rejection while the pen
/// is active) per design guide §5.6/§7.
class EditorScreen extends StatefulWidget {
  const EditorScreen({
    super.key,
    required this.onCycleTheme,
    required this.themeModeLabel,
    this.initialDocument,
    this.projectId = '',
    this.onSave,
    this.onClose,
  });

  final VoidCallback onCycleTheme;
  final String themeModeLabel;

  /// Document to edit (null = the demo picture).
  final PhotoDocument? initialDocument;

  /// Folder name of the project: the agent's conversations belong to it.
  final String projectId;

  /// Save the project (autosave: leaving, app going to background).
  final Future<void> Function(PhotoDocument doc)? onSave;

  /// Back to the project list (after saving).
  final VoidCallback? onClose;

  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

enum _Gesture {
  none,
  pan,
  brush,
  lasso,
  poly,
  magnetic,
  rect,
  gradient,
  transform,
  crop,
}

class _EditorScreenState extends State<EditorScreen> {
  late final EditorController c;
  final FocusNode _focusNode = FocusNode();
  final GlobalKey _canvasKey = GlobalKey();
  final ValueNotifier<int> _previewRev = ValueNotifier<int>(0);
  final ValueNotifier<int> _antsPhase = ValueNotifier<int>(0);
  Timer? _antsTimer;

  // View fitting. The canvas widget is full-screen; the document is
  // fitted into _fitRect — the area not covered by the floating
  // header/dock/panel — so nothing is hidden under the glass.
  Size _canvasSize = Size.zero;
  Rect _fitRect = Rect.zero;
  String _fittedForKey = '';

  /// Высота шапки с её внешними отступами (кнопка 48 + карточка 8 + верх 8).
  static const double _headerExtent = 64.0 + _panelGap;

  /// Free space between the floating panels at the top.
  static const double _panelGap = 8.0;

  // Composite / selection-overlay caches
  final CompositeFeed<_Overlay> _composite = CompositeFeed();
  Future<ui.Image?>? _selectionFuture;
  int _selectionVer = -1;

  /// Points of the selection outline lit in each phase (x, y, x, y…).
  List<Float32List> _antDots = _noAnts;
  static final _noAnts = [Float32List(0), Float32List(0)];

  // Pointer / gesture state
  final Map<int, Offset> _pointerLocals = {};
  final Map<int, int> _pointerKinds = {};
  int _gesturePointer = -1;
  _Gesture _gesture = _Gesture.none;

  /// Touches to leave alone: the palm next to the pen.
  final Set<int> _ignoredPointers = {};
  DateTime _penHoverAt = DateTime.fromMillisecondsSinceEpoch(0);

  static bool _isPen(PointerDeviceKind kind) =>
      kind == PointerDeviceKind.stylus ||
      kind == PointerDeviceKind.invertedStylus;

  bool get _penDown =>
      _pointerKinds.values.any((k) => _isPen(PointerDeviceKind.values[k]));

  /// The pen is on the screen or was just above it.
  bool get _penNear =>
      _penDown ||
      DateTime.now().difference(_penHoverAt) <
          const Duration(milliseconds: 500);

  List<Offset> _strokePoints = const [];
  List<double> _strokePressures = const [];
  List<double> _strokeWidths = const [];
  bool _strokeErase = false;
  DateTime _strokeStart = DateTime.fromMillisecondsSinceEpoch(0);

  /// The stamp floats above the finger during this stroke.
  bool _strokeLifted = false;
  List<Offset> _lassoPoints = const [];

  // Polygonal / magnetic lasso session: persists across pointer events
  // until it is closed (first point, double-click, Enter) or cancelled.
  List<Offset> _polyPoints = const [];
  final List<int> _polyAnchors = []; // magnetic: indices of anchor points
  List<Offset> _polyLive = const []; // segment from last point to cursor
  Offset? _polyCursor;
  ToolType? _polyTool;
  SelectionCombine? _polyMode;
  bool _polyStartedNow = false;
  DateTime _lastPolyTap = DateTime.fromMillisecondsSinceEpoch(0);
  Offset _lastPolyTapLocal = Offset.zero;
  MagneticLasso? _magnet;
  int _magnetRev = -1;
  Offset? _magLiveTarget;

  /// Combine mode for the selection being drawn, captured on press.
  SelectionCombine? _dragCombine;
  Offset? _gestureStart;
  Offset? _gestureCurrent;
  Offset _lastPanLocal = Offset.zero;
  Offset? _cursorDoc;

  // Transform (move and transform tools): drag mode 0=move, 1-4 corners,
  // 5-8 edges (top/right/bottom/left), 9=rotate handle.
  bool _spaceHeld = false;
  int _transformMode = 0;
  List<Offset> _transformStartQuad = const [];
  Offset _transformStartPointer = Offset.zero;

  // Crop drag: 0 move, 1..4 corners (tl, tr, br, bl), 5..8 edges
  // (top, right, bottom, left), 10 = drawing a new frame.
  int _cropMode = 0;
  Rect _cropStartRect = Rect.zero;
  Rect _cropPrevRect = Rect.zero;
  Offset _cropStartPointer = Offset.zero;

  /// Snap lines currently in effect (for the guide lines), doc coords.
  List<double> _snapXs = const [], _snapYs = const [];
  Future<_Overlay?>? _overlayFuture;
  int _overlayVersion = -1;

  /// Where the frame was last: the canvas goes on drawing the pixels there
  /// until the picture with the result is ready.
  List<Offset> _overlayQuad = const [];

  /// Which place the rotate handle has, see [_rotateHandle].
  int _rotatePlace = 0;

  // Pinch state
  bool _pinching = false;
  double _pinchStartDistance = 0;
  double _pinchStartScale = 1;
  Offset _pinchAnchorDoc = Offset.zero;
  Offset _pinchStartMid = Offset.zero;

  /// Pointer position for the docks' magnification.
  final ValueNotifier<Offset?> _dockPointer = ValueNotifier<Offset?>(null);
  final GlobalKey<LayerDockState> _layerDockKey = GlobalKey<LayerDockState>();

  /// Tool settings at the bottom are collapsed into a button by default.
  bool _toolSettingsOpen = false;
  bool _editingTitle = false;
  bool _agentOpen = false;

  /// The "add layer" options are pinned open, over the top of the canvas.
  bool _addPinned = false;

  @override
  void initState() {
    super.initState();
    c = EditorController(initial: widget.initialDocument);
    c.globalToDoc = _globalToDoc;
    c.addListener(_onControllerChanged);
    _toolbar.addListener(_onToolbar);
    _session = EditorSession(
      controller: c,
      projectId: widget.projectId,
      save: widget.onSave == null ? null : _autosave,
      close: widget.onClose == null ? null : _closeForAgent,
    );
    AppControl.instance.attachEditor(_session);
    _lifecycle = AppLifecycleListener(
      onPause: _autosave,
      onHide: _autosave,
      onDetach: _autosave,
      // closing the window on a computer waits for the save
      onExitRequested: () async {
        await _autosave();
        return ui.AppExitResponse.exit;
      },
      onResume: AppControl.instance.resumeAgent,
    );
    _antsTimer = Timer.periodic(const Duration(milliseconds: 450), (_) {
      // without an outline there is nothing to animate: no frames at rest
      if (_antDots[0].isNotEmpty || _antDots[1].isNotEmpty) {
        _antsPhase.value = 1 - _antsPhase.value;
      }
    });
  }

  late final AppLifecycleListener _lifecycle;

  /// What an outside agent works with while this editor is open.
  late final EditorSession _session;

  /// Something changed since the last save (any controller change counts:
  /// layer settings don't all bump the revision).
  bool _dirty = false;
  bool _saving = false;

  /// Save the project if something changed since the last save.
  Future<void> _autosave() async {
    final save = widget.onSave;
    if (save == null || _saving || !_dirty) return;
    _saving = true;
    try {
      if (c.transformActive) c.commitTransform();
      _dirty = false;
      await save(c.doc);
    } catch (e) {
      _dirty = true;
      _snack('Could not save the project: $e');
    } finally {
      _saving = false;
    }
  }

  Future<void> _close() async {
    await _autosave();
    widget.onClose?.call();
  }

  /// Like [_close], but also takes down a dialog or menu that is open above
  /// the editor.
  Future<void> _closeForAgent() async {
    await _autosave();
    if (_dirty || _saving) {
      throw const McpToolError('The project could not be saved.');
    }
    if (!mounted) return;
    final own = ModalRoute.of(context);
    Navigator.of(context).popUntil((r) => r == own);
    widget.onClose?.call();
  }

  bool _transformShown = false;

  /// The canvas free of the bars while the transform tool is on.
  Rect get _transformRect => Rect.fromLTRB(
    _fitRect.left,
    _fitRect.top + _barExtent,
    _fitRect.right,
    _fitRect.bottom,
  ).deflate(12);

  /// The transform tool starts with all its handles in reach.
  void _showTransformFrame() {
    final on = c.tool == ToolType.transform && c.transformActive;
    if (on == _transformShown) return;
    _transformShown = on;
    if (!on || _fitRect.isEmpty) return;
    final b = quadBounds(c.transformQuad);
    final room = _transformRect;
    bool seen(Offset p) => room.contains(p * c.viewScale + c.viewOffset);
    if (!seen(b.topLeft) || !seen(b.bottomRight)) c.fitView(room);
  }

  void _onControllerChanged() {
    _showTransformFrame();
    _dirty = true;
    if (_polyTool != null && c.tool != _polyTool) _cancelPoly();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    AppControl.instance.detachEditor(_session);
    _lifecycle.dispose();
    _antsTimer?.cancel();
    c.removeListener(_onControllerChanged);
    _toolbar.removeListener(_onToolbar);
    c.dispose();
    _focusNode.dispose();
    _previewRev.dispose();
    _antsPhase.dispose();
    _dockPointer.dispose();
    _composite.dispose();
    super.dispose();
  }

  void _bumpPreview() {
    _previewRev.value++;
    _polyCount.value = _polyPoints.length;
  }

  /// Points of the polygonal / magnetic lasso in progress (the dock shows
  /// "remove last point" while there are some).
  final ValueNotifier<int> _polyCount = ValueNotifier<int>(0);

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      glassSnackBar(message, duration: const Duration(seconds: 2)),
    );
  }

  // ---------------------------------------------------------------------------
  // Layout

  final ToolbarPrefs _toolbar = ToolbarPrefs.instance;
  WidthClass _widthClass = WidthClass.wide;

  /// Height of the open tools sheet of a narrow screen, with its gap.
  double _sheetExtent = 0;

  void _onToolbar() {
    if (mounted) setState(() {});
  }

  bool get _toolbarOpen => _toolbar.of(_widthClass).open && !_sheetYields;

  /// A narrow screen has room for the tools sheet or the tool settings, not
  /// for both: the one opened last is shown.
  bool get _sheetYields =>
      _widthClass == WidthClass.narrow && _toolSettingsOpen;

  void _toggleToolbar() {
    final open = !_toolbarOpen;
    if (open && _sheetYields) setState(() => _toolSettingsOpen = false);
    _toolbar.update(_widthClass, open: open);
  }

  void _toggleToolbarPin() =>
      _toolbar.update(_widthClass, pinned: !_toolbar.of(_widthClass).pinned);

  /// A panel that is not pinned closes after a pick, like a menu.
  void _toolbarPicked() {
    if (!_toolbar.of(_widthClass).pinned) {
      _toolbar.update(_widthClass, open: false);
    }
  }

  /// Height of the options bar under the menu (when it has something).
  static const double _barExtent = 60.0;
  bool _barShown = false;

  void _feedPointer(PointerEvent e) => _dockPointer.value = e.position;

  void _pointerUp(PointerEvent e) {
    // touch has no hover: the docks collapse when the finger lifts
    if (e.kind == PointerDeviceKind.touch) _dockPointer.value = null;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _onKeyEvent,
      // a Scaffold, not a bare Material: messages (_snack) need one
      child: Scaffold(
        backgroundColor: Colors.transparent,
        resizeToAvoidBottomInset: false,
        // MagneticPointerHost стоит над навигатором, в main.dart.
        body: MouseRegion(
          onExit: (_) => _dockPointer.value = null,
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerHover: _feedPointer,
            onPointerMove: _feedPointer,
            onPointerDown: _feedPointer,
            onPointerUp: _pointerUp,
            onPointerCancel: _pointerUp,
            child: LayoutBuilder(
              builder: (context, constraints) => _layout(context, constraints),
            ),
          ),
        ),
      ),
    );
  }

  Widget _layout(BuildContext context, BoxConstraints constraints) {
    final widthClass = WidthClass.of(constraints.maxWidth);
    final narrow = widthClass == WidthClass.narrow;
    final full = constraints.biggest;
    _widthClass = widthClass;
    final toolbar = _toolbar.of(widthClass);
    // the sheet of a narrow screen lies over the picture, the ribbon above it
    // and leaves the layers below it some room
    final sheetHeight = narrow
        ? math.max(
            160.0,
            math.min(
              math.min(420.0, full.height * 0.5),
              full.height - _headerExtent - _barExtent - 240,
            ),
          )
        : null;
    final toolbarOpen = _toolbarOpen;
    _sheetExtent = narrow && toolbarOpen ? sheetHeight! + _panelGap : 0;
    final ribbon = !narrow && toolbarOpen
        ? ToolsMenuBar.ribbonHeight + _panelGap
        : 0.0;
    final safe = _safeRect(full, narrow, _headerExtent + ribbon);
    final panelsTop = _headerExtent + ribbon + _sheetExtent;
    final motion = Motion.of(context, Motion.panel);
    final settingsBottom = narrow ? 8.0 + 56 + 6 : 8.0;
    // Expanded tool settings: on a narrow screen they take the lower part
    // and the layer dock ends above them (its controls stay visible).
    final settingsHeight = narrow
        ? math.min(320.0, full.height * 0.36)
        : math.min(
            400.0,
            math.max(160.0, full.height - panelsTop - settingsBottom - 16),
          );
    final bar = _contextGroups;
    _barShown = bar.isNotEmpty;
    final docksTop = panelsTop + (bar.isEmpty ? 0 : _barExtent);
    // The layers reach down to the edge, past the settings button (it is in
    // the middle), and stay above the on-screen keyboard.
    final layerDockBottom = math.max(
      narrow && _toolSettingsOpen
          ? settingsBottom + settingsHeight + 30
          : settingsBottom,
      MediaQuery.viewInsetsOf(context).bottom,
    );
    // Холст — на весь экран под UI: документ и aurora-фон видны сквозь
    // плавающие карточки. Шапка, меню, доки и настройки — поверх в Stack
    // и получают свои касания; остальное (и пустое место доков) уходит
    // холсту.
    // One snapshot of the canvas serves all the glass (LensFloor takes it).
    return LensGroup(
      floor: true,
      child: Stack(
        children: [
          Positioned.fill(child: _canvasArea(context, safe)),
          Positioned(top: 0, left: 0, right: 0, child: _header(context)),
          // все инструменты по категориям
          Positioned(
            top: _headerExtent,
            left: 8,
            right: 8,
            child: _toolbarSwitcher(
              motion,
              !toolbarOpen
                  ? null
                  : ToolsMenuBar(
                      controller: c,
                      sheetHeight: sheetHeight,
                      pinned: toolbar.pinned,
                      onTogglePin: _toggleToolbarPin,
                      onPicked: _toolbarPicked,
                      onFit: () => c.fitView(_fitRect),
                      onNewDocument: _tightHeader(full.width)
                          ? _newDocumentDialog
                          : null,
                      onLayerStyle: () {
                        final l = c.activeLayer;
                        if (l != null && l.hasPixels) {
                          showLayerStyleDialog(context, c, l);
                        }
                      },
                      onCanvasSize: _showCanvasSizeDialog,
                      onAiFill: _aiFill,
                      onFilter: _filter,
                      onSelectionEdge: _selectionEdge,
                      onSeparate: _separate,
                      onReplaceBackground: _replaceBackground,
                      onGenerate: _generate,
                    ),
            ),
          ),
          // options of the tool / selection: own bar under the menu
          if (bar.isNotEmpty)
            AnimatedPositioned(
              key: const ValueKey('contextBar'),
              duration: motion,
              curve: Motion.panelIn,
              top: panelsTop,
              left: 8,
              right: 8,
              child: Align(
                alignment: Alignment.topLeft,
                child: _contextBar(context, bar),
              ),
            ),
          // быстрые инструменты: слева (узкое окно — полоса снизу)
          if (narrow)
            Positioned(left: 8, right: 8, bottom: 8, child: _toolStrip(context))
          else
            AnimatedPositioned(
              key: const ValueKey('toolDock'),
              duration: motion,
              curve: Motion.panelIn,
              left: 0,
              top: docksTop,
              bottom: settingsBottom + 56,
              child: _toolDock(context),
            ),
          // слои: док у правого края
          AnimatedPositioned(
            key: const ValueKey('layerDock'),
            duration: motion,
            curve: Motion.panelIn,
            right: 0,
            top: docksTop,
            bottom: layerDockBottom,
            child: LayerDock(
              key: _layerDockKey,
              controller: c,
              pointer: _dockPointer,
              grow: LayerDock.growFor(full.width),
              showLabels: full.width >= 700,
              // narrow: the end of the open controls can be scrolled out from
              // under the settings button
              endPadding: narrow && !_toolSettingsOpen ? 70 : 14,
              onAddPinned: (v) => setState(() => _addPinned = v),
              onEditTextLayer: (layer) => _textDialogAt(
                Offset(layer.text?.x ?? 0, layer.text?.y ?? 0),
                existing: layer,
              ),
            ),
          ),
          // настройки инструмента: снизу, по умолчанию свёрнуты в кнопку
          Positioned(
            left: narrow ? 8 : 80,
            right: narrow ? 8 : LayerDock.base + 28,
            bottom: settingsBottom,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: _toolSettings(context, height: settingsHeight),
            ),
          ),
          // chat with an agent: the picture stays visible beside / above it
          if (_agentOpen)
            Positioned(
              left: narrow ? 8 : null,
              right: narrow ? 8 : LayerDock.base + 28,
              top: narrow ? null : docksTop,
              // above the on-screen keyboard
              bottom: 8 + MediaQuery.viewInsetsOf(context).bottom,
              width: narrow ? null : 380,
              height: narrow ? full.height * 0.5 : null,
              // over the docks: sees them through its own glass
              child: LensGroup(
                child: EditorAgentPanel(
                  chat: AppControl.instance.agent,
                  onClose: () => setState(() => _agentOpen = false),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Shows and hides the tools panel: it slides out from under the header.
  Widget _toolbarSwitcher(Duration motion, Widget? panel) => AnimatedSwitcher(
    duration: motion,
    switchInCurve: Motion.panelIn,
    switchOutCurve: Motion.panelOut,
    transitionBuilder: (child, a) => SlideTransition(
      position: Tween(
        begin: const Offset(0, -0.12),
        end: Offset.zero,
      ).animate(a),
      child: ToolsPanelMotion(animation: a, child: child),
    ),
    child: panel ?? const SizedBox(width: double.infinity),
  );

  /// Too narrow for all header buttons: "New document" is in the tools sheet.
  static bool _tightHeader(double width) => width < 420;

  /// Прямоугольник холста, не закрытый плавающими панелями: документ
  /// вписывается сюда при fit/refit.
  Rect _safeRect(Size full, bool narrow, double panelsTop) {
    final top = panelsTop + 8;
    // Доки: внешний отступ 10 + колонка 48 + зазор.
    const side = 10.0 + LayerDock.base + 16;
    final left = narrow ? 8.0 : side;
    const rightInset = side;
    // Снизу: кнопка настроек (и полоса инструментов на узком экране).
    final bottomInset = narrow ? 8.0 + 56 + 6 + 56 + 8 : 8.0 + 56 + 8;
    return Rect.fromLTRB(
      left,
      top,
      math.max(left + 1, full.width - rightInset),
      math.max(top + 1, full.height - bottomInset),
    );
  }

  Widget _header(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
      child: GlassCard(
        radius: Dims.headerRadius,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: LayoutBuilder(
          builder: (context, box) {
            // Compression ladder (design guide §5.2): button labels drop
            // first when the header runs out of room.
            final compact = box.maxWidth < 740;
            final toolbar = _toolbar.of(_widthClass);
            final toolsOpen = _toolbarOpen;
            return Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (widget.onClose != null) ...[
                  GlassButton(
                    key: const ValueKey('backToProjects'),
                    icon: AppIcons.projects,
                    tooltip: 'Projects (saves)',
                    small: true,
                    flat: true,
                    onPressed: _close,
                  ),
                  const SizedBox(width: 4),
                ] else ...[
                  Icon(AppIcons.layers, color: p.accent, size: 22),
                  const SizedBox(width: 8),
                ],
                GlassButton(
                  key: const ValueKey('toolbarToggle'),
                  icon: toolsOpen ? AppIcons.up : AppIcons.tools,
                  tooltip: toolsOpen ? 'Hide the tools' : 'Tools',
                  label: compact ? null : 'Tools',
                  small: true,
                  flat: true,
                  active: toolsOpen,
                  onPressed: _toggleToolbar,
                ),
                // the sheet has its own pin
                if (toolsOpen && _widthClass != WidthClass.narrow)
                  ToolbarPinButton(
                    pinned: toolbar.pinned,
                    flat: true,
                    onPressed: _toggleToolbarPin,
                  ),
                const SizedBox(width: 8),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: AdaptiveInk(
                      builder: (context, ink) => EditableName(
                        text: c.doc.title,
                        editing: _editingTitle,
                        onStartEdit: () => setState(() => _editingTitle = true),
                        onSubmit: (v) {
                          setState(() {
                            _editingTitle = false;
                            if (v.trim().isNotEmpty) {
                              c.doc.title = v.trim();
                              _dirty = true;
                            }
                          });
                        },
                        onCancel: () => setState(() => _editingTitle = false),
                        style: TextStyle(
                          color: ink.text,
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                if (!_tightHeader(MediaQuery.sizeOf(context).width)) ...[
                  GlassButton(
                    icon: AppIcons.newDocument,
                    tooltip: 'New document',
                    label: compact ? null : 'New',
                    small: true,
                    flat: true,
                    onPressed: _newDocumentDialog,
                  ),
                  const SizedBox(width: 6),
                ],
                GlassButton(
                  icon: AppIcons.openImage,
                  tooltip: 'Open image',
                  label: compact ? null : 'Open',
                  small: true,
                  flat: true,
                  onPressed: _openImage,
                ),
                const SizedBox(width: 6),
                GlassButton(
                  key: _exportKey,
                  icon: AppIcons.share,
                  tooltip: 'Save / share PNG',
                  label: compact ? null : 'Save / Share',
                  small: true,
                  flat: true,
                  primary: true,
                  glow: true,
                  onPressed: _exportPng,
                ),
                const SizedBox(width: 6),
                ControlButton(
                  small: true,
                  onChat: () => setState(() => _agentOpen = true),
                ),
                const SizedBox(width: 6),
                GlassButton(
                  icon: AppIcons.theme,
                  tooltip: 'Theme: ${widget.themeModeLabel}',
                  small: true,
                  flat: true,
                  onPressed: widget.onCycleTheme,
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// Selection boolean modes (shown with the selection tools).
  static const _selectionModes = [
    (SelectionCombine.replace, AppIcons.selectionNew, 'New selection'),
    (SelectionCombine.add, AppIcons.selectionAdd, 'Add to selection'),
    (
      SelectionCombine.subtract,
      AppIcons.selectionSubtract,
      'Subtract from selection',
    ),
    (
      SelectionCombine.intersect,
      AppIcons.selectionIntersect,
      'Intersect with selection',
    ),
    (SelectionCombine.xor, AppIcons.selectionXor, 'Exclude overlap (XOR)'),
  ];

  StretchDockItem _dockButton(
    String id,
    IconData icon,
    String tip,
    String label,
    VoidCallback? run, {
    bool active = false,
    bool danger = false,
    bool open = false,
    bool stretch = true,
    bool small = false,
  }) => StretchDockItem(
    id: id,
    enabled: run != null,
    open: open,
    stretch: stretch,
    builder: (context, t) {
      final base = small ? Dims.roundButtonSmall : Dims.roundButton;
      final w = base + 150 * t;
      return GlassButton(
        icon: icon,
        tooltip: tip,
        width: t > 0 ? w : null,
        label: w >= 120 ? label : null,
        expand: w >= 120,
        active: active,
        danger: danger,
        small: small,
        // tools and modes can be pinned; plain actions keep their size
        pinnable: stretch,
        onPressed: run,
      );
    },
  );

  StretchDockItem _toolItem(ToolType t, {bool idle = false}) => _dockButton(
    'tool.${t.name}',
    toolIcon(t),
    idle ? '${t.group!.label}: ${toolTooltip(t)}' : toolTooltip(t),
    t.label,
    () => c.setTool(t),
    active: c.tool == t,
    open: c.tool == t,
  );

  /// Pinned on top: red Deselect (while there is a selection), undo, redo.
  List<StretchDockItem> get _dockHeader => [
    _dockButton(
      'undo',
      AppIcons.undo,
      'Undo',
      'Undo',
      c.canUndo ? c.undo : null,
      stretch: false,
    ),
    _dockButton(
      'redo',
      AppIcons.redo,
      'Redo',
      'Redo',
      c.canRedo ? c.redo : null,
      stretch: false,
    ),
  ];

  /// Options of the current tool and the selection, in the bar under the
  /// top menu: boolean modes, Deselect, crop ratios, move snapping…
  List<List<StretchDockItem>> get _contextGroups {
    final g = c.tool.group;
    final sel = c.hasSelection;
    return [
      if (sel || g == ToolGroup.select)
        [
          if (sel)
            _dockButton(
              'deselect',
              AppIcons.deselect,
              'Deselect',
              'Deselect',
              c.clearSelection,
              danger: true,
              small: true,
              stretch: false,
            ),
        ],
      if (c.tool == ToolType.crop) ..._cropDockGroups(),
      if (c.tool == ToolType.move)
        [
          _dockButton(
            'moveSnap',
            AppIcons.snap,
            c.moveSnap ? 'Snap to edges: on' : 'Snap to edges: off',
            'Snap to edges',
            () => c.setMoveSnap(!c.moveSnap),
            active: c.moveSnap,
            small: true,
            stretch: false,
          ),
          _dockButton(
            'fillVoids',
            AppIcons.aiFillHole,
            c.fillVoidsAfterTransform
                ? 'AI fill of the hole left behind: on'
                : 'AI fill of the hole left behind: off',
            'AI fill hole',
            () => c.setFillVoidsAfterTransform(!c.fillVoidsAfterTransform),
            active: c.fillVoidsAfterTransform,
            small: true,
            stretch: false,
          ),
        ],
      if (c.tool == ToolType.transform) ..._transformDockGroups(),
      if (c.tool == ToolType.move || c.tool == ToolType.transform)
        _maskLinkGroup(),
      if (c.tool == ToolType.cloneStamp)
        [
          _dockButton(
            'stampSample',
            AppIcons.stampSample,
            c.stampNeedsSample
                ? 'Tap the place to copy from'
                : 'Take a new sample',
            'Take sample',
            () => c.setStampPicking(!c.stampPicking),
            active: c.stampNeedsSample,
            stretch: false,
          ),
          _dockButton(
            'stampAligned',
            AppIcons.stampAligned,
            c.stampAligned
                ? 'Sample follows the brush: on'
                : 'Every stroke starts at the sample',
            'Aligned',
            () => c.setStampAligned(!c.stampAligned),
            active: c.stampAligned,
            small: true,
            stretch: false,
          ),
          _dockButton(
            'stampAllLayers',
            AppIcons.layersAll,
            c.stampAllLayers ? 'Copy from all layers' : 'Copy from this layer',
            'All layers',
            () => c.setStampAllLayers(!c.stampAllLayers),
            active: c.stampAllLayers,
            small: true,
            stretch: false,
          ),
        ],
      if (c.tool == ToolType.aiFill)
        [
          _dockButton(
            'aiFillRun',
            AppIcons.aiFillSelection,
            'Fill selection with AI',
            'Fill selection',
            c.hasSelection && !c.fillBusy && !c.refineBusy ? _aiFill : null,
            small: true,
            stretch: false,
          ),
        ],
      if (g == ToolGroup.select || sel) ...[
        if (g == ToolGroup.select)
          [
            for (final (mode, icon, tip) in _selectionModes)
              _dockButton(
                'mode.${mode.name}',
                icon,
                tip,
                tip,
                () => c.setSelectionCombine(mode),
                active: c.selectionCombine == mode,
                small: true,
              ),
          ],
        [
          _dockButton(
            'selectAll',
            AppIcons.selectAll,
            'Select all',
            'Select all',
            c.selectAll,
            small: true,
            stretch: false,
          ),
          _dockButton(
            'invertSelection',
            AppIcons.selectInvert,
            'Invert selection',
            'Invert',
            c.invertSelection,
            small: true,
            stretch: false,
          ),
          _dockButton(
            'selectionEdge',
            AppIcons.selectEdge,
            'Grow, shrink, soften edge',
            'Edge',
            c.hasSelection ? _selectionEdge : null,
            small: true,
            stretch: false,
          ),
        ],
        [
          _dockButton(
            'refineEdges',
            AppIcons.refineEdges,
            'Refine edges with AI (hair, soft edges)',
            'Refine edges',
            c.hasSelection && !c.refineBusy && !c.fillBusy
                ? _refineEdges
                : null,
            small: true,
            stretch: false,
          ),
          _dockButton(
            'copyToLayer',
            AppIcons.selectionToLayer,
            'Copy selection to a new layer and move it',
            'Copy to new layer',
            c.hasSelection ? () => _selectionToLayer(cut: false) : null,
            small: true,
            stretch: false,
          ),
          _dockButton(
            'cutToLayer',
            AppIcons.cutToLayer,
            'Cut selection to a new layer and move it',
            'Cut to new layer',
            c.hasSelection ? () => _selectionToLayer(cut: true) : null,
            small: true,
            stretch: false,
          ),
        ],
      ],
    ].map(_usable).where((g) => g.isNotEmpty).toList();
  }

  /// What cannot be used now is not shown.
  static List<StretchDockItem> _usable(List<StretchDockItem> items) => [
    for (final it in items)
      if (it.enabled) it,
  ];

  /// Quick tools. No tool: the last used tool of every type. A tool
  /// picked: all tools of its type, "cancel tool", and the type's
  /// settings (selection: boolean modes, select all, invert).
  List<List<StretchDockItem>> get _dockGroups {
    final g = c.tool.group;
    if (g == null) {
      return [
        [
          for (final grp in ToolGroup.values)
            _toolItem(c.lastTool(grp), idle: true),
        ],
      ];
    }
    return [
      [for (final t in g.tools) _toolItem(t)],
      [
        _dockButton(
          'cancelTool',
          AppIcons.close,
          'Put the tool away',
          'Cancel tool',
          c.cancelTool,
          stretch: false,
        ),
      ],
      if (c.tool == ToolType.polygonLasso || c.tool == ToolType.magneticLasso)
        [
          _dockButton(
            'polyUndoPoint',
            AppIcons.removePoint,
            'Remove the last point',
            'Remove last point',
            _polyPoints.isEmpty ? null : _polyBackspace,
            small: true,
            stretch: false,
          ),
          _dockButton(
            'polyCancel',
            AppIcons.dropPoints,
            'Drop all points',
            'Drop all points',
            _polyPoints.isEmpty ? null : _cancelPoly,
            small: true,
            stretch: false,
          ),
        ],
    ];
  }

  List<List<StretchDockItem>> _transformDockGroups() {
    StretchDockItem button(
      String id,
      IconData icon,
      String label,
      VoidCallback run, {
      bool active = false,
    }) => _dockButton(
      'transform.$id',
      icon,
      label,
      label,
      c.transformActive ? run : null,
      active: active,
      small: true,
      stretch: false,
    );
    return [
      [
        button('apply', AppIcons.check, 'Apply transform', _applyTransform),
        button(
          'cancel',
          AppIcons.close,
          'Cancel transform',
          c.dismissTransform,
        ),
      ],
      [
        for (final (mode, icon, label) in transformModes)
          button(
            mode.name,
            icon,
            mode == TransformMode.free ? 'Free transform' : label,
            () => c.setTransformMode(mode),
            active: c.transformMode == mode,
          ),
      ],
      [
        if (c.transformMode == TransformMode.free)
          button(
            'keepRatio',
            AppIcons.keepRatio,
            c.transformKeepRatio
                ? 'Keep proportions: on'
                : 'Keep proportions: off',
            () => c.setTransformKeepRatio(!c.transformKeepRatio),
            active: c.transformKeepRatio,
          ),
        button(
          'left',
          AppIcons.rotateLeft,
          'Rotate 90° left',
          () => c.changeTransform((q) => quadRotated(q, -math.pi / 2)),
        ),
        button(
          'right',
          AppIcons.rotateRight,
          'Rotate 90° right',
          () => c.changeTransform((q) => quadRotated(q, math.pi / 2)),
        ),
        button(
          'flipH',
          AppIcons.flipH,
          'Flip left to right',
          () => c.changeTransform((q) => quadFlipped(q, horizontal: true)),
        ),
        button(
          'flipV',
          AppIcons.flipV,
          'Flip upside down',
          () => c.changeTransform((q) => quadFlipped(q, horizontal: false)),
        ),
        button('reset', AppIcons.reset, 'Reset the frame', c.resetTransform),
      ],
    ];
  }

  /// The mask of the active layer: with the image or on its own.
  List<StretchDockItem> _maskLinkGroup() {
    final layer = c.activeLayer;
    if (layer == null || layer.mask == null || !layer.hasPixels) return [];
    StretchDockItem target(EditTarget t, IconData icon, String label) =>
        _dockButton(
          'maskTarget.${t.name}',
          icon,
          label,
          label,
          () => c.setEditTarget(t),
          active: c.isEditingMask == (t == EditTarget.mask),
          small: true,
          stretch: false,
        );
    return [
      _dockButton(
        'maskLink',
        layer.maskLinked ? AppIcons.link : AppIcons.linkOff,
        layer.maskLinked
            ? 'Mask moves with the image'
            : 'Mask is separate from the image',
        'Mask link',
        () => c.setMaskLinked(layer, !layer.maskLinked),
        active: layer.maskLinked,
        small: true,
        stretch: false,
      ),
      if (!layer.maskLinked) ...[
        target(EditTarget.pixels, AppIcons.image, 'Take the image only'),
        target(EditTarget.mask, AppIcons.mask, 'Take the mask only'),
      ],
    ];
  }

  void _applyTransform() {
    final layer = c.activeLayer;
    final text = layer?.kind == LayerKind.text;
    c.applyTransform();
    if (text && layer?.kind == LayerKind.raster) {
      _snack('The text became pixels, undo brings it back');
    }
  }

  // ---------------------------------------------------------------------------
  // Snapping (move and crop)

  double get _snapDist => 10 / c.viewScale;

  /// Best offset that brings one of [edges] onto one of [targets] within
  /// the snap distance (null = none); also returns the target hit.
  (double, double)? _snap1(List<double> edges, List<double> targets) {
    (double, double)? best;
    for (final e in edges) {
      for (final t in targets) {
        final d = t - e;
        if (d.abs() <= _snapDist && (best == null || d.abs() < best.$1.abs())) {
          best = (d, t);
        }
      }
    }
    return best;
  }

  /// Translation [d] of the move tool snapped so the moved pixels' edges
  /// (or centre) land on the canvas edges or other layers' content edges.
  Offset _snapMove(Offset d) {
    _snapXs = const [];
    _snapYs = const [];
    // whole pixels: moving never blurs the picture
    Offset whole(Offset o) =>
        Offset(o.dx.roundToDouble(), o.dy.roundToDouble());
    if (!c.moveSnap || HardwareKeyboard.instance.isControlPressed) {
      return whole(d);
    }
    final b = quadBounds(_transformStartQuad).shift(d);
    final (xs, ys) = _moveTargets ??= c.moveSnapTargets();
    final sx = _snap1([b.left, b.center.dx, b.right], xs);
    final sy = _snap1([b.top, b.center.dy, b.bottom], ys);
    if (sx != null) _snapXs = [sx.$2];
    if (sy != null) _snapYs = [sy.$2];
    return whole(d + Offset(sx?.$1 ?? 0, sy?.$1 ?? 0));
  }

  (List<double>, List<double>)? _moveTargets;

  List<double> get _cropTargetsX {
    final b = c.cropContentBounds;
    return [
      0,
      c.doc.width.toDouble(),
      if (b != null) ...[b.left, b.right],
    ];
  }

  List<double> get _cropTargetsY {
    final b = c.cropContentBounds;
    return [
      0,
      c.doc.height.toDouble(),
      if (b != null) ...[b.top, b.bottom],
    ];
  }

  double _snapEdge(double v, List<double> targets, List<double> hits) {
    final r = _snap1([v], targets);
    if (r == null) return v;
    hits.add(r.$2);
    return r.$2;
  }

  // ---------------------------------------------------------------------------
  // Crop

  int _cropHit(Offset doc, Rect r) {
    final t = 18 / c.viewScale;
    final corners = [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft];
    for (var i = 0; i < 4; i++) {
      if ((doc - corners[i]).distance <= t) return 1 + i;
    }
    final inY = doc.dy >= r.top - t && doc.dy <= r.bottom + t;
    final inX = doc.dx >= r.left - t && doc.dx <= r.right + t;
    if (inX && (doc.dy - r.top).abs() <= t) return 5;
    if (inY && (doc.dx - r.right).abs() <= t) return 6;
    if (inX && (doc.dy - r.bottom).abs() <= t) return 7;
    if (inY && (doc.dx - r.left).abs() <= t) return 8;
    if (r.contains(doc)) return 0;
    return 10;
  }

  void _cropDown(Offset doc) {
    final r =
        c.cropRect ??
        (Offset.zero & Size(c.doc.width.toDouble(), c.doc.height.toDouble()));
    _cropPrevRect = r;
    _cropMode = _cropHit(doc, r);
    _cropStartRect = _cropMode == 10 ? Rect.fromPoints(doc, doc) : r;
    _cropStartPointer = doc;
    _gesture = _Gesture.crop;
  }

  Rect _croppedRect(Offset doc) {
    final r = _cropStartRect;
    final d = doc - _cropStartPointer;
    final hx = <double>[], hy = <double>[];
    final snap = !HardwareKeyboard.instance.isControlPressed;
    double sx(double v) => snap ? _snapEdge(v, _cropTargetsX, hx) : v;
    double sy(double v) => snap ? _snapEdge(v, _cropTargetsY, hy) : v;
    Rect out;
    final aspect = c.cropAspect;
    if (_cropMode == 0) {
      var n = r.shift(d);
      if (snap) {
        final ox = _snap1([n.left, n.right], _cropTargetsX);
        final oy = _snap1([n.top, n.bottom], _cropTargetsY);
        if (ox != null) hx.add(ox.$2);
        if (oy != null) hy.add(oy.$2);
        n = n.shift(Offset(ox?.$1 ?? 0, oy?.$1 ?? 0));
      }
      out = n;
    } else if (_cropMode == 10) {
      final a = _cropStartPointer;
      // a tap (not a drag) keeps the current frame
      if ((doc - a).distance * c.viewScale < 6) return _cropPrevRect;
      var bx = sx(doc.dx), by = sy(doc.dy);
      if (aspect != null) {
        final w = (bx - a.dx).abs(), h = (by - a.dy).abs();
        final hh = math.max(h, w / aspect);
        bx = a.dx + (bx >= a.dx ? 1 : -1) * hh * aspect;
        by = a.dy + (by >= a.dy ? 1 : -1) * hh;
      }
      out = Rect.fromPoints(a, Offset(bx, by));
    } else {
      var l = r.left, t = r.top, rr = r.right, b = r.bottom;
      final m = _cropMode;
      final left = m == 1 || m == 4 || m == 8;
      final right = m == 2 || m == 3 || m == 6;
      final top = m == 1 || m == 2 || m == 5;
      final bottom = m == 3 || m == 4 || m == 7;
      if (left) l = sx(r.left + d.dx);
      if (right) rr = sx(r.right + d.dx);
      if (top) t = sy(r.top + d.dy);
      if (bottom) b = sy(r.bottom + d.dy);
      if (aspect != null) {
        var w = (rr - l).abs(), h = (b - t).abs();
        final corner = m <= 4;
        if (corner) {
          // the larger change wins, the other side follows the ratio
          if (w / aspect > h) {
            h = w / aspect;
          } else {
            w = h * aspect;
          }
          if (left) {
            l = rr - w;
          } else {
            rr = l + w;
          }
          if (top) {
            t = b - h;
          } else {
            b = t + h;
          }
        } else if (left || right) {
          h = w / aspect;
          final cy = r.center.dy;
          t = cy - h / 2;
          b = cy + h / 2;
        } else {
          w = h * aspect;
          final cx = r.center.dx;
          l = cx - w / 2;
          rr = cx + w / 2;
        }
      }
      out = Rect.fromLTRB(
        math.min(l, rr),
        math.min(t, b),
        math.max(l, rr),
        math.max(t, b),
      );
    }
    _snapXs = hx;
    _snapYs = hy;
    // keep the frame within a sensible area around the canvas
    final w = c.doc.width.toDouble(), h = c.doc.height.toDouble();
    final lim = Rect.fromLTRB(-w * 2, -h * 2, w * 3, h * 3);
    return out.intersect(lim);
  }

  Future<void> _applyCrop() async {
    if (c.fillBusy) {
      _snack('Crop is available when the AI fill is done');
      return;
    }
    if (c.cropFillEmpty && !await _ensureAiModel()) return;
    await c.applyCrop();
    if (c.cropFillEmpty && c.aiLastEngine != null) {
      _snack('Cropped; new areas filled (${c.aiLastEngine})');
    }
  }

  // ---------------------------------------------------------------------------
  // AI fill

  /// The LaMa model is large: ask before the one-time download. Returns
  /// false when the user cancelled the whole action.
  Future<bool> _ensureAiModel() => _ensureModel(
    LamaInpainter.store,
    'Download the AI fill model?',
    'The LaMa neural network (open source, Apache-2.0) fills areas from '
        'their surroundings. It is downloaded once',
  );

  /// A model is large: ask before its one-time download. Returns false
  /// when the user cancelled the whole action ("Quick" = use the built-in
  /// method this time).
  Future<bool> _ensureModel(ModelStore store, String title, String what) async {
    if (c.inpaintPassOverride != null || c.mattePassOverride != null)
      return true;
    if (await store.downloaded()) return true;
    if (!mounted) return false;
    final mb = store.approxMb;
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => GlassDialog(
        title: Text(title),
        content: Text(
          '$what, about $mb MB, and then works offline. Without it a quick '
          'built-in method is used.',
        ),
        actions: [
          GlassTextButton(
            onPressed: () => Navigator.pop(ctx, 'cancel'),
            child: const Text('Cancel'),
          ),
          GlassTextButton(
            onPressed: () => Navigator.pop(ctx, 'quick'),
            child: const Text('Quick'),
          ),
          GlassTextButton(
            primary: true,
            onPressed: () => Navigator.pop(ctx, 'download'),
            child: const Text('Download'),
          ),
        ],
      ),
    );
    if (choice == 'cancel' || choice == null) return false;
    if (choice == 'quick') {
      c.setFillEngine(FillEngine.none);
      return true;
    }
    if (!mounted) return false;
    final progress = ValueNotifier<double>(0);
    final nav = Navigator.of(context);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => GlassDialog(
        title: const Text('Downloading the AI model…'),
        content: ValueListenableBuilder<double>(
          valueListenable: progress,
          builder: (_, v, _) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              GlassProgress(value: v > 0 ? v : null),
              const SizedBox(height: 8),
              Text('${(v * mb).round()} / $mb MB'),
            ],
          ),
        ),
      ),
    );
    final ok = await store.download(onProgress: (v) => progress.value = v);
    nav.pop();
    if (!ok) _snack('Download failed; using the quick built-in method');
    return true;
  }

  Future<void> _filter(FilterKind kind) async {
    final settings = await showFilterDialog(context, c, kind);
    if (settings == null) return;
    final ok = await c.applyFilterToActive(settings);
    if (!ok) _snack('The picture changed meanwhile, the filter was dropped');
  }

  Future<void> _separate() async {
    final radius = await showSeparationDialog(context, c);
    if (radius == null) return;
    final group = await c.separateActiveLayer(radius);
    _snack(
      group == null
          ? 'The picture changed meanwhile, nothing was split'
          : 'Smooth colours on "Tone", stamp skin on "Texture"',
    );
  }

  Future<void> _replaceBackground() async {
    if (c.transformActive) c.commitTransform();
    final alpha = c.subjectAlpha();
    if (alpha == null) {
      _snack(
        'Select the person or object first (Select → AI select), then '
        '"Refine edges" for hair',
      );
      return;
    }
    final choice = await showBackgroundDialog(context, c, alpha);
    if (choice == null) return;
    final done = await c.replaceActiveBackground(choice.$1, picture: choice.$2);
    _snack(
      done == null
          ? 'The picture changed meanwhile, nothing was replaced'
          : 'Subject and background are separate layers now. The original is '
                'hidden below',
    );
  }

  Future<void> _generate() async {
    if (c.filterBusy || c.fillBusy || c.refineBusy) return;
    final ok = await showGenerateDialog(context, c);
    if (ok == null) return;
    _snack(
      ok
          ? 'The picture is on a new layer'
          : 'The canvas changed meanwhile, the picture was dropped',
    );
  }

  Future<void> _selectionEdge() async {
    final change = await showSelectionEdgeDialog(context);
    if (change != null) c.changeSelectionEdge(change.$1, change.$2);
  }

  Future<void> _aiFill() async {
    if (!c.hasSelection) {
      _snack('Select the area to fill first');
      return;
    }
    if (c.fillBusy || c.refineBusy) return;
    final layer = c.activeLayer;
    if (layer == null || layer.kind != LayerKind.raster || layer.locked) {
      _snack('Pick an unlocked pixel layer to fill');
      return;
    }
    if (c.fillEngine == FillEngine.lama) {
      if (!await _ensureAiModel()) return;
    }
    final t0 = DateTime.now();
    final ok = await c.aiFillSelection();
    if (ok) {
      final s = DateTime.now().difference(t0).inMilliseconds / 1000;
      _snack('Filled with ${c.aiLastEngine} in ${s.toStringAsFixed(1)} s');
    } else if (c.fillNote != null) {
      _snack(c.fillNote!);
    }
  }

  Future<void> _refineEdges() async {
    if (!await _ensureModel(
      EdgeRefiner.store,
      'Download the edge refinement model?',
      'ViTMatte (open source, MIT) fits the selection to the object: '
          'hair, fur and semi-transparent edges. It is downloaded once',
    )) {
      return;
    }
    final t0 = DateTime.now();
    if (await c.refineSelectionEdgesAi()) {
      final s = DateTime.now().difference(t0).inMilliseconds / 1000;
      _snack(
        'Edges refined (${c.refineLastEngine}) in ${s.toStringAsFixed(1)} s',
      );
    }
  }

  /// Copy / cut the selected pixels to a new layer and pick the move tool
  /// so they can be dragged right away.
  void _selectionToLayer({required bool cut}) {
    final before = c.activeLayerId;
    if (cut) {
      c.cutSelectionToNewLayer();
    } else {
      c.copySelectionToNewLayer();
    }
    if (c.activeLayerId != before) c.setTool(ToolType.move);
  }

  /// Crop aspect ratios (free, original, 1:1, 4:3, 3:2, 16:9).
  static const _cropRatios = [
    (null, AppIcons.cropFree, 'Free ratio'),
    (-1.0, AppIcons.cropOriginal, 'Original ratio'),
    (1.0, AppIcons.crop1x1, '1:1'),
    (4 / 3, AppIcons.crop4x3, '4:3'),
    (3 / 2, AppIcons.crop3x2, '3:2'),
    (16 / 9, AppIcons.crop16x9, '16:9'),
  ];

  bool _ratioActive(double? r) {
    final a = c.cropAspect;
    if (r == null) return a == null;
    if (a == null) return false;
    final want = r < 0 ? c.doc.width / c.doc.height : r;
    return (a - want).abs() < 1e-3 || (a - 1 / want).abs() < 1e-3;
  }

  List<List<StretchDockItem>> _cropDockGroups() => [
    [
      for (final (i, (r, icon, tip)) in _cropRatios.indexed)
        _dockButton(
          'crop.ratio$i',
          icon,
          'Aspect ratio: $tip',
          tip,
          () => c.setCropAspect(
            r == null ? null : (r < 0 ? c.doc.width / c.doc.height : r),
          ),
          active: _ratioActive(r),
          small: true,
        ),
      _dockButton(
        'crop.flip',
        AppIcons.cropFlip,
        'Swap orientation',
        'Swap orientation',
        c.flipCropAspect,
        small: true,
        stretch: false,
      ),
    ],
    [
      _dockButton(
        'crop.delete',
        AppIcons.cropDelete,
        c.cropDeletePixels
            ? 'Delete cropped pixels: on'
            : 'Delete cropped pixels: off (kept off-canvas)',
        'Delete cropped pixels',
        () => c.setCropDeletePixels(!c.cropDeletePixels),
        active: c.cropDeletePixels,
        small: true,
        stretch: false,
      ),
      _dockButton(
        'crop.fill',
        AppIcons.cropAiFill,
        c.cropFillEmpty
            ? 'AI fill of new empty areas: on'
            : 'AI fill of new empty areas: off',
        'AI fill new areas',
        () => c.setCropFillEmpty(!c.cropFillEmpty),
        active: c.cropFillEmpty,
        small: true,
        stretch: false,
      ),
      _dockButton(
        'crop.content',
        AppIcons.cropContent,
        'Frame the filled pixels',
        'Fit to content',
        c.cropContentBounds == null ? null : c.cropToContent,
        small: true,
        stretch: false,
      ),
      _dockButton(
        'crop.reset',
        AppIcons.reset,
        'Reset the frame',
        'Reset',
        c.resetCrop,
        small: true,
        stretch: false,
      ),
      _dockButton(
        'crop.apply',
        AppIcons.check,
        'Apply crop',
        'Apply crop',
        c.fillBusy ? null : _applyCrop,
        small: true,
        stretch: false,
      ),
    ],
  ];

  /// Tools dock on the left edge (BlueSketchy's quick-tools dock, mirrored).
  /// Tool buttons stretch to the right towards the pointer; the active
  /// tool is shown wide with its name.
  Widget _toolDock(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: _polyCount,
      builder: (context, _, _) => _toolDockInner(context),
    );
  }

  Widget _toolDockInner(BuildContext context) {
    return StretchDock(
      key: const ValueKey('toolDock'),
      side: DockSide.left,
      pointer: _dockPointer,
      header: _dockHeader,
      groups: _dockGroups,
      footer: [
        StretchDockItem(
          id: 'colors',
          stretch: false,
          builder: (context, t) => Padding(
            padding: const EdgeInsets.only(left: 2),
            child: ColorSwatches(controller: c),
          ),
        ),
      ],
    );
  }

  Widget _contextBar(BuildContext context, List<List<StretchDockItem>> groups) {
    final p = GlassScope.paletteOf(context);
    return GlassCard(
      key: const ValueKey('contextBar'),
      radius: 18,
      padding: EdgeInsets.zero,
      child: GlassScrollRow(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        children: [
          for (final (i, g) in groups.indexed) ...[
            if (i > 0)
              Container(
                width: 1,
                height: 24,
                margin: const EdgeInsets.symmetric(horizontal: 6),
                color: p.text.withValues(alpha: 0.15),
              ),
            for (final it in g)
              KeyedSubtree(
                key: ValueKey('bar.${it.id}'),
                child: it.builder(context, 0),
              ),
          ],
        ],
      ),
    );
  }

  /// Narrow window: the same quick tools as a strip at the bottom.
  Widget _toolStrip(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: _polyCount,
      builder: (context, _, _) => _toolStripInner(context),
    );
  }

  Widget _toolStripInner(BuildContext context) {
    Widget button(StretchDockItem it) => KeyedSubtree(
      key: ValueKey('strip.${it.id}'),
      child: it.builder(context, 0),
    );
    final groups = [
      for (final g in _dockGroups)
        if (_usable(g) case final usable when usable.isNotEmpty) usable,
    ];
    final strip = GlassCard(
      key: const ValueKey('toolStrip'),
      radius: Dims.sideRadius,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      child: Row(
        children: [
          for (final it in _usable(_dockHeader)) button(it),
          Expanded(
            child: GlassScrollRow(
              // room for the glow of the active tool
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              children: [
                for (final (i, g) in groups.indexed) ...[
                  if (i > 0) const SizedBox(width: 10),
                  for (final it in g) button(it),
                ],
              ],
            ),
          ),
          const SizedBox(width: 4),
          ColorSwatches(controller: c),
        ],
      ),
    );
    // press one button, slide to another, release
    return SlideSelect(axis: Axis.horizontal, child: strip);
  }

  /// Tool settings at the bottom: collapsed into a button by default.
  Widget _toolSettings(BuildContext context, {required double height}) {
    final p = GlassScope.paletteOf(context);
    if (!_toolSettingsOpen) {
      return GlassButton(
        key: const ValueKey('toolSettingsToggle'),
        icon: AppIcons.settings,
        tooltip: 'Tool settings',
        label: c.tool == ToolType.none
            ? 'Tool settings'
            : '${c.tool.label} settings',
        trailing: const Icon(AppIcons.up),
        small: true,
        onPressed: () => setState(() => _toolSettingsOpen = true),
      );
    }
    return LayoutBuilder(
      builder: (context, box) => GlassCard(
        key: const ValueKey('toolSettingsPanel'),
        radius: 22,
        solid: true,
        padding: const EdgeInsets.fromLTRB(12, 4, 6, 10),
        child: SizedBox(
          width: math.min(460, box.maxWidth),
          height: height,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(toolIcon(c.tool), size: 18, color: p.accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      c.tool.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: p.text,
                      ),
                    ),
                  ),
                  // wide and highlighted so it is easy to find and hit
                  GlassButton(
                    key: const ValueKey('toolSettingsCollapse'),
                    icon: AppIcons.down,
                    tooltip: 'Collapse tool settings',
                    label: 'Hide',
                    width: 112,
                    expand: true,
                    small: true,
                    active: true,
                    onPressed: () => setState(() => _toolSettingsOpen = false),
                  ),
                ],
              ),
              Expanded(child: ToolOptionsPanel(controller: c)),
            ],
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Canvas

  Widget _canvasArea(BuildContext context, Rect fitRect) {
    final p = GlassScope.paletteOf(context);
    return LayoutBuilder(
      builder: (context, box) {
        _canvasSize = Size(box.maxWidth, box.maxHeight);
        _fitRect = fitRect;
        // Include the window in the key: after a resize, rotation or
        // narrow<->wide switch the old scale/offset no longer centres
        // the document in the uncovered area, so refit for the new size.
        // Opening and closing the tools panel keeps the user's zoom.
        final fitKey =
            '${c.doc.width}x${c.doc.height}@'
            '${box.maxWidth.round()}x${box.maxHeight.round()}'
            '+${fitRect.left.round()},${fitRect.right.round()}';
        if (_fittedForKey != fitKey && _canvasSize.width > 0) {
          _fittedForKey = fitKey;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) c.fitView(fitRect);
          });
        }
        // Плавающие элементы холста живут в видимой зоне: отступы от
        // краёв — поверх панелей, которые теперь лежат над холстом.
        // below the options bar when it is shown
        final topInset =
            fitRect.top +
            8 +
            _sheetExtent +
            (_barShown ? _barExtent - 8 : 0) +
            (_addPinned ? 52 : 0);
        final rightInset = box.maxWidth - fitRect.right + 8;
        return Listener(
          key: _canvasKey,
          behavior: HitTestBehavior.opaque,
          onPointerDown: _onPointerDown,
          onPointerMove: _onPointerMove,
          onPointerUp: _onPointerUp,
          onPointerCancel: _onPointerCancel,
          onPointerHover: _onPointerHover,
          onPointerSignal: _onPointerSignal,
          child: Stack(
            children: [
              // what shows through the glass: labels above take their colour
              // from it (the buttons over the canvas stay outside)
              Positioned.fill(
                child: AdaptiveBackdrop(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      const GlassBackground(),
                      ListenableBuilder(
                        listenable: Listenable.merge([
                          c.view,
                          c.adjustValues,
                          c,
                          _composite,
                          _previewRev,
                          _antsPhase,
                        ]),
                        builder: (context, _) {
                          _composite.sync(
                            c.doc,
                            c.revision,
                            live: c.liveEdit,
                            content: c.contentRevision,
                            adjusting: c.adjusting,
                            overlay: c.transformLifted
                                ? _transformOverlay
                                : null,
                          );
                          if (_selectionVer != c.selectionVersion) {
                            _selectionVer = c.selectionVersion;
                            _selectionFuture = _makeSelectionImage();
                          }
                          if (c.transformActive) _overlayQuad = c.transformQuad;
                          final framed =
                              c.transformActive &&
                              (c.tool == ToolType.transform ||
                                  c.transformLifted);
                          return FutureBuilder<ui.Image?>(
                            future: _selectionFuture,
                            builder: (context, selSnap) {
                              return CustomPaint(
                                painter: _CanvasPainter(
                                  composite: _composite.image,
                                  selectionOverlay: selSnap.data,
                                  docWidth: c.doc.width,
                                  docHeight: c.doc.height,
                                  scale: c.viewScale,
                                  offset: c.viewOffset,
                                  checkerLight: p.isDark
                                      ? const Color(0xFF2A3547)
                                      : const Color(0xFFC7CDD6),
                                  checkerDark: p.isDark
                                      ? const Color(0xFF1D2735)
                                      : const Color(0xFFAEB6C2),
                                  strokePoints: _gesture == _Gesture.brush
                                      ? _strokePoints
                                      : const [],
                                  strokePressures: _strokePressures,
                                  brushSize: c.brushSize,
                                  brushHardness: c.brushHardness,
                                  brushArgb: c.isEditingMask
                                      ? (c.tool == ToolType.eraser
                                            ? 0xFFFFFFFF
                                            : 0xFF000000)
                                      : c.foregroundArgb,
                                  brushOpacity: c.brushOpacity,
                                  strokeWidths: _strokeWidths,
                                  dynamics: c.brushDynamics,
                                  erase: _strokeErase,
                                  stamp: c.tool == ToolType.cloneStamp,
                                  stampPicking: c.stampNeedsSample,
                                  stampSource: c.stampSource,
                                  stampDelta: _stampDelta,
                                  lassoPoints: _gesture == _Gesture.lasso
                                      ? _lassoPoints
                                      : const [],
                                  polyPoints: _polyPoints,
                                  polyLive: _polyLive,
                                  polyNearStart: _polyNearStart(),
                                  rectPreview: _gesture == _Gesture.rect
                                      ? Rect.fromPoints(
                                          _gestureStart ?? Offset.zero,
                                          _gestureCurrent ?? Offset.zero,
                                        )
                                      : null,
                                  ellipsePreview:
                                      c.tool == ToolType.ellipseSelect &&
                                      _gesture == _Gesture.rect,
                                  gradientStart: _gesture == _Gesture.gradient
                                      ? _gestureStart
                                      : null,
                                  gradientEnd: _gesture == _Gesture.gradient
                                      ? _gestureCurrent
                                      : null,
                                  antDots: _antDots,
                                  antsPhase: _antsPhase.value,
                                  cursorDoc: _cursorDoc,
                                  showBrushCursor:
                                      c.tool == ToolType.brush ||
                                      c.tool == ToolType.eraser ||
                                      c.tool == ToolType.cloneStamp,
                                  overlay: _composite.overlay,
                                  overlayQuad: _overlayQuad,
                                  frame: framed ? c.transformQuad : const [],
                                  rotateHandle:
                                      framed && c.tool == ToolType.transform
                                      ? _rotateHandle(c.transformQuad)
                                      : null,
                                  frameGrid:
                                      c.transformMode != TransformMode.free &&
                                      c.tool == ToolType.transform,
                                  accentColor: p.accent,
                                  cropRect: c.tool == ToolType.crop
                                      ? c.cropRect
                                      : null,
                                  snapXs: _snapXs,
                                  snapYs: _snapYs,
                                ),
                              );
                            },
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
              if (c.fillArea != null)
                Positioned.fill(
                  child: AiFillOverlay(
                    key: const ValueKey('aiFillOverlay'),
                    controller: c,
                    color: p.accent,
                  ),
                ),
              const Positioned(left: 0, top: 0, child: LensFloor()),
              if (c.fillBusy)
                Positioned(
                  top: topInset + (c.aiBusy ? 100 : 56),
                  right: rightInset,
                  child: IgnorePointer(
                    child: GlassCard(
                      key: const ValueKey('aiFillPill'),
                      clear: true,
                      radius: 16,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: Text(
                        c.fillLoading
                            ? 'Loading the AI model…'
                            : c.fillProgress > 0
                            ? 'AI fill ${(c.fillProgress * 100).round()}%'
                            : 'AI fill…',
                        style: TextStyle(color: p.text, fontSize: 12),
                      ),
                    ),
                  ),
                ),
              Positioned(
                top: topInset,
                right: rightInset,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    GlassButton(
                      icon: AppIcons.fitView,
                      tooltip: 'Fit document to canvas',
                      small: true,
                      bare: true,
                      onPressed: () => c.fitView(_fitRect),
                    ),
                    const SizedBox(width: 6),
                    GlassButton(
                      icon: AppIcons.zoomOut,
                      tooltip: 'Zoom out',
                      small: true,
                      bare: true,
                      onPressed: () => _zoomAt(_fitRect.center, 0.8),
                    ),
                    const SizedBox(width: 6),
                    GlassButton(
                      icon: AppIcons.zoomIn,
                      tooltip: 'Zoom in',
                      small: true,
                      bare: true,
                      onPressed: () => _zoomAt(_fitRect.center, 1.25),
                    ),
                  ],
                ),
              ),
              if (c.aiBusy)
                Positioned(
                  top: topInset + 56,
                  right: rightInset,
                  child: GlassCard(
                    clear: true,
                    radius: 16,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: p.text,
                          ),
                        ),
                        SizedBox(width: 8),
                        Text(
                          'AI selecting…',
                          style: TextStyle(color: p.text, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  static Future<ui.Image> _upload(Uint8List rgba, int w, int h) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(rgba);
    final descriptor = ui.ImageDescriptor.raw(
      buffer,
      width: w,
      height: h,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    final codec = await descriptor.instantiateCodec();
    final frame = await codec.getNextFrame();
    descriptor.dispose();
    buffer.dispose();
    return frame.image;
  }

  /// What the canvas draws itself while a transform handle is dragged.
  Future<_Overlay?> _transformOverlay() {
    if (_overlayVersion != c.floatingVersion || _overlayFuture == null) {
      _overlayVersion = c.floatingVersion;
      _overlayFuture = _makeOverlay();
    }
    return _overlayFuture!;
  }

  Future<_Overlay?> _makeOverlay() async {
    final layer = c.transformSource;
    if (layer == null) return null;
    final frame = c.floatingSrcRect;
    final canvas = Offset.zero & Size(c.doc.width + 0.0, c.doc.height + 0.0);
    final floating = c.floatingImage;
    final maskOnly = c.transformMaskOnly;
    final mask = layer.maskEnabled || maskOnly ? layer.fullMask() : null;
    final density = layer.maskEnabled ? layer.maskDensity : 0.0;
    // how much of a pixel the mask hides, 0..1
    double hidden(int v) => density * (1 - v / 255);

    Uint8List? pixels;
    var pixelsRect = canvas;
    if (floating != null || layer.hasPixels) {
      pixelsRect = floating == null ? canvas : frame;
      pixels = Uint8List.fromList(rgbaBytes(floating ?? layer.image));
      final w = pixelsRect.width.toInt();
      final x0 = pixelsRect.left.toInt(), y0 = pixelsRect.top.toInt();
      final baked = floating != null && c.transformMovesMask && mask != null;
      for (var i = 0, j = 0; j < pixels.length; i++, j += 4) {
        var a = pixels[j + 3] / 255;
        if (baked) a *= 1 - hidden(mask.at(x0 + i % w, y0 + i ~/ w));
        pixels[j] = (pixels[j] * a).round();
        pixels[j + 1] = (pixels[j + 1] * a).round();
        pixels[j + 2] = (pixels[j + 2] * a).round();
        pixels[j + 3] = (a * 255).round();
      }
    }

    Uint8List? hide;
    final hideRect = maskOnly ? frame : canvas;
    final tint = pixels == null;
    if (mask != null && (maskOnly || !c.transformMovesMask)) {
      final part = mask.window(
        hideRect.left.toInt(),
        hideRect.top.toInt(),
        hideRect.width.toInt(),
        hideRect.height.toInt(),
      );
      hide = Uint8List(part.px.length * 4);
      for (var i = 0, j = 0; i < part.px.length; i++, j += 4) {
        // a mask without pixels is shown as a red tint over what it hides
        final a = tint ? 0.45 * (1 - part.px[i] / 255) : hidden(part.px[i]);
        if (tint) hide[j] = (a * 230).round();
        hide[j + 3] = (a * 255).round();
      }
    }
    final outside = mask == null || !maskOnly || mask.outside == 255
        ? 0.0
        : tint
        ? 0.45
        : density;
    Future<ui.Image?> image(Uint8List? bytes, Rect r) async => bytes == null
        ? null
        : _upload(bytes, r.width.toInt(), r.height.toInt());
    return _Overlay(
      frame: frame,
      opacity: tint ? 1 : layer.opacity,
      pixels: await image(pixels, pixelsRect),
      pixelsRect: pixelsRect,
      pixelsMove: floating != null,
      hide: await image(hide, hideRect),
      hideRect: hideRect,
      hideMoves: maskOnly,
      hideOutside: outside,
    );
  }

  Future<ui.Image?> _makeSelectionImage() async {
    final sel = c.selection;
    // Marching-ants edge points (recomputed with the mask).
    final dots = [<double>[], <double>[]];
    if (sel != null) {
      for (var y = 0; y < sel.height; y++) {
        for (var x = 0; x < sel.width; x++) {
          if (sel.alphaAt(x, y) == 0) continue;
          if (sel.alphaAt(x + 1, y) == 0 ||
              sel.alphaAt(x - 1, y) == 0 ||
              sel.alphaAt(x, y + 1) == 0 ||
              sel.alphaAt(x, y - 1) == 0) {
            // dashes of 3 along the diagonals, swapped by the phase
            dots[(x + y) % 6 < 3 ? 0 : 1]
              ..add(x.toDouble())
              ..add(y.toDouble());
          }
        }
      }
    }
    _antDots = [for (final d in dots) Float32List.fromList(d)];
    if (sel == null || sel.isEmpty) return null;
    final overlay = img.Image(
      width: sel.width,
      height: sel.height,
      numChannels: 4,
    );
    for (var y = 0; y < sel.height; y++) {
      for (var x = 0; x < sel.width; x++) {
        final m = sel.alphaAt(x, y);
        if (m == 0) continue;
        overlay.setPixelRgba(x, y, 60, 170, 255, (m * 0.38).round());
      }
    }
    final bytes = img.encodePng(overlay);
    final codec = await ui.instantiateImageCodec(bytes);
    return (await codec.getNextFrame()).image;
  }

  // ---------------------------------------------------------------------------
  // Pointer handling (touch / mouse / stylus)

  Offset _toDoc(Offset local) => (local - c.viewOffset) / c.viewScale;

  Offset _globalToDoc(Offset global) {
    final box = _canvasKey.currentContext!.findRenderObject()! as RenderBox;
    return _toDoc(box.globalToLocal(global));
  }

  bool _insideDoc(Offset d) =>
      d.dx >= 0 && d.dy >= 0 && d.dx < c.doc.width && d.dy < c.doc.height;

  void _zoomAt(Offset local, double factor) {
    final anchor = _toDoc(local);
    final newScale = (c.viewScale * factor).clamp(0.05, 12.0);
    c.viewScale = newScale;
    c.viewOffset = local - anchor * newScale;
    c.pingView();
  }

  void _startPinch() {
    _pinching = true;
    if (_polyStartedNow) _cancelPoly();
    _gesture = _Gesture.none;
    final pts = _pointerLocals.values.toList();
    if (pts.length < 2) return;
    _pinchStartMid = (pts[0] + pts[1]) / 2;
    _pinchStartDistance = (pts[0] - pts[1]).distance;
    _pinchStartScale = c.viewScale;
    _pinchAnchorDoc = _toDoc(_pinchStartMid);
  }

  /// The rotate handle and the point of the frame it is tied to: above the
  /// frame, below it, or inside when there is no free room around.
  (Offset, Offset) _rotateHandle(List<Offset> q) {
    (Offset, Offset) at(int place) {
      final below = place.isOdd;
      final mid = below ? (q[2] + q[3]) / 2 : (q[0] + q[1]) / 2;
      final out = mid - quadCenter(q);
      final len = math.max(out.distance, 1e-6);
      final far = (place >= 2 ? -48 : 44) / c.viewScale;
      return (mid + out * (far / len), mid);
    }

    if (_gesture != _Gesture.transform) {
      _rotatePlace = [0, 1, 2, 3].firstWhere(
        (i) => _transformRect.contains(at(i).$1 * c.viewScale + c.viewOffset),
        orElse: () => 2,
      );
    }
    return at(_rotatePlace);
  }

  List<Offset> _handles(List<Offset> q) => [
    ...q,
    for (var i = 0; i < 4; i++) (q[i] + q[(i + 1) % 4]) / 2,
    _rotateHandle(q).$1,
  ];

  /// Попадание по ручкам трансформации: 9 — поворот, 1..4 — углы,
  /// 5..8 — середины рёбер (top/right/bottom/left), 0 — внутри (двиг).
  int _transformHit(Offset doc) {
    final q = c.transformQuad;
    if (q.length != 4) return -1;
    final inside = pointInQuad(q, doc);
    // a small frame keeps some room to be grabbed inside
    final size = quadBounds(q).shortestSide * c.viewScale;
    final reach = (inside ? math.min(28.0, size / 4) : 28.0) / c.viewScale;
    var best = -1;
    var near = reach;
    for (final (i, p) in _handles(q).indexed) {
      final d = (doc - p).distance;
      if (d <= near) {
        near = d;
        best = i + 1;
      }
    }
    return best > 0 ? best : (inside ? 0 : -1);
  }

  void _beginTransformDrag(int mode, Offset doc) {
    _gesture = _Gesture.transform;
    _transformMode = mode;
    _transformStartQuad = List.of(c.transformQuad);
    _transformStartPointer = doc;
  }

  /// Новый четырёхугольник по текущему режиму драга.
  List<Offset> _transformedQuad(Offset doc) {
    final q = _transformStartQuad;
    final mode = _transformMode;
    final d = doc - _transformStartPointer;
    if (mode == 0) return quadTranslated(q, _snapMove(d));
    if (mode == 9) {
      final center = quadCenter(q);
      var angle =
          (doc - center).direction -
          (_transformStartPointer - center).direction;
      if (c.moveSnap) {
        // straight and diagonal positions of the top side
        const step = math.pi / 4;
        final top = (q[1] - q[0]).direction;
        final near = ((top + angle) / step).round() * step;
        if ((top + angle - near).abs() < 0.05) angle = near - top;
      }
      return quadRotated(q, angle);
    }
    return quadDragged(
          q,
          mode,
          d,
          c.transformMode,
          keepRatio: c.transformKeepRatio,
        ) ??
        c.transformQuad;
  }

  /// The move tool is done with every drag, the transform tool goes on
  /// until its frame is applied.
  void _endTransformDrag() {
    _moveTargets = null;
    c.tool == ToolType.transform ? c.settleTransform() : c.commitTransform();
  }

  void _onPointerDown(PointerDownEvent e) {
    _focusNode.requestFocus();
    if (e.kind == PointerDeviceKind.touch && _penDown) {
      _ignoredPointers.add(e.pointer);
      return;
    }
    if (_isPen(e.kind) && _pointerLocals.isNotEmpty) {
      // The palm landed before the pen: forget what it began.
      _ignoredPointers.addAll(_pointerLocals.keys);
      _pointerLocals.clear();
      _pointerKinds.clear();
      _dropGesture();
    }
    _pointerLocals[e.pointer] = e.localPosition;
    _pointerKinds[e.pointer] = e.kind.index;
    if (_pointerLocals.length == 2) {
      if (_gesture == _Gesture.transform) _endTransformDrag();
      _startPinch();
      return;
    }
    if (_pointerLocals.length > 1) return;
    _gesturePointer = e.pointer;
    final lifted =
        c.tool == ToolType.cloneStamp &&
        e.kind == PointerDeviceKind.touch &&
        BrushPrefs.instance.aboveFinger;
    _strokeLifted = lifted;
    final doc = _toDoc(_brushAt(e.localPosition));
    _cursorDoc = doc;
    final penButton = _isPen(e.kind) && e.buttons & kPrimaryStylusButton != 0;
    if (penButton && _insideDoc(doc)) {
      if (c.tool == ToolType.cloneStamp) {
        c.setStampSource(doc);
        return;
      }
      if (c.tool == ToolType.brush) {
        final picked = c.sampleColor(doc);
        if (picked != null) {
          c.setPrimaryColor(argbFromRgba(picked) | 0xFF000000);
        }
        return;
      }
    }

    final isPanButton =
        e.buttons & kMiddleMouseButton != 0 ||
        e.buttons & kSecondaryMouseButton != 0;
    if (isPanButton ||
        c.tool == ToolType.none ||
        (BrushPrefs.instance.penOnly &&
            e.kind == PointerDeviceKind.touch &&
            c.tool.group == ToolGroup.brush &&
            c.tool != ToolType.eyedropper) ||
        // nothing to tap while it fills: one finger drags the canvas
        (c.tool == ToolType.aiFill && c.fillBusy) ||
        (c.tool == ToolType.move && _spaceHeld)) {
      _gesture = _Gesture.pan;
      _lastPanLocal = e.localPosition;
      return;
    }
    if (c.tool == ToolType.move) {
      final refusal = c.transformRefusal;
      if (refusal != null) {
        _snack(refusal);
      } else if (c.beginTransform(doc)) {
        _beginTransformDrag(0, doc);
      }
      return;
    }
    if (c.tool == ToolType.transform) {
      if (!c.transformActive) c.poke(); // frames the layer if it can
      final hit = _transformHit(doc);
      if (hit >= 0) {
        c.liftTransform();
        _beginTransformDrag(hit, doc);
        return;
      }
      if (!c.transformActive) {
        _snack(c.transformRefusal ?? 'Nothing to transform here');
      }
      // off the frame: drag the canvas
      _gesture = _Gesture.pan;
      _lastPanLocal = e.localPosition;
      return;
    }
    if (c.tool == ToolType.crop) {
      // double tap off the picture applies the crop
      final dbl = _isDoubleTap(e);
      if (dbl && !_insideDoc(doc)) {
        _applyCrop();
        return;
      }
      _cropDown(doc);
      return;
    }
    // selections and gradients may start off the picture (they only
    // ever change pixels inside it)
    final mayStartOutside =
        c.tool == ToolType.rectSelect ||
        c.tool == ToolType.ellipseSelect ||
        c.tool.isLasso ||
        c.tool == ToolType.gradient;
    if (!mayStartOutside && !_insideDoc(doc) && _polyPoints.isEmpty) return;
    // Palm rejection: finger drawing is ignored while the stylus is
    // down or hovering (design guide §7). Two-finger gestures above
    // already returned, so pan/zoom with fingers still works.
    if (e.kind == PointerDeviceKind.touch && _penNear) return;
    // Do not start a selection/gradient gesture while the canvas is being
    // panned or pinched (protects the selection from accidental activation
    // during view navigation).
    if (_gesture == _Gesture.pan || _pinching) return;

    switch (c.tool) {
      case ToolType.brush:
      case ToolType.eraser:
        if (!_editable()) return;
        _beginStroke(e, doc);
      case ToolType.cloneStamp:
        if (c.stampNeedsSample) {
          c.setStampSource(doc);
          _snack('Sample taken. Now paint over the spot');
          return;
        }
        if (!_editable()) return;
        if (c.isEditingMask || c.activeLayer?.kind != LayerKind.raster) {
          _snack('The stamp paints on pixel layers only');
          return;
        }
        _beginStroke(e, doc);
      case ToolType.gradient:
        if (!_editable()) return;
        _gesture = _Gesture.gradient;
        _gestureStart = doc;
        _gestureCurrent = doc;
        _bumpPreview();
      case ToolType.rectSelect:
      case ToolType.ellipseSelect:
        _dragCombine = _modifierCombine();
        _gesture = _Gesture.rect;
        _gestureStart = doc;
        _gestureCurrent = doc;
        _bumpPreview();
      case ToolType.autoRefineSelect:
        _dragCombine = _modifierCombine();
        _gesture = c.autoRefineShape == ToolType.lassoSelect
            ? _Gesture.lasso
            : _Gesture.rect;
        _gestureStart = doc;
        _gestureCurrent = doc;
        _lassoPoints = [doc];
        _bumpPreview();
      case ToolType.lassoSelect:
        _dragCombine = _modifierCombine();
        _gesture = _Gesture.lasso;
        _lassoPoints = [doc];
        _bumpPreview();
      case ToolType.polygonLasso:
        _polyDown(e, doc);
      case ToolType.magneticLasso:
        _magneticDown(e, doc);
      case ToolType.wandSelect:
        final mask = c.wandAt(doc);
        if (mask != null) c.setSelection(mask, mode: _modifierCombine());
      case ToolType.aiSelect:
        _runAi(doc);
      case ToolType.eyedropper:
        final picked = c.sampleColor(doc);
        if (picked != null) {
          final argb = argbFromRgba(picked) | 0xFF000000;
          if (HardwareKeyboard.instance.isAltPressed) {
            c.setSecondaryColor(argb);
          } else {
            c.setPrimaryColor(argb);
          }
        }
      case ToolType.fill:
        if (!_editable()) return;
        c.commitFloodFill(doc);
      case ToolType.aiFill:
        final sel = c.selection;
        if (sel == null || sel.isEmpty) {
          _snack('Select the area to fill first');
        } else if (sel.alphaAt(doc.dx.floor(), doc.dy.floor()) > 0) {
          _aiFill();
        }
      case ToolType.text:
        _textDialogAt(doc);
      case ToolType.move:
      case ToolType.transform:
      case ToolType.crop:
      case ToolType.none:
        break;
    }
  }

  /// Where the brush is for a pointer at [local] (view coordinates).
  Offset _brushAt(Offset local) => _strokeLifted
      ? local.translate(0, -math.max(56.0, c.brushSize / 2 * c.viewScale + 36))
      : local;

  /// 0..1; mouse and finger always paint with full strength (some systems
  /// report 0 for them).
  static double _pressureOf(PointerEvent e) {
    final range = e.pressureMax - e.pressureMin;
    if (!_isPen(e.kind) || range <= 0) return 1;
    return ((e.pressure - e.pressureMin) / range).clamp(0.05, 1.0);
  }

  /// 1 for an upright pen, up to 3 for one lying flat.
  static double _widthOf(PointerEvent e) =>
      _isPen(e.kind) && BrushPrefs.instance.tiltWidth
      ? 1 + 2 * (e.tilt / (math.pi / 2)).clamp(0.0, 1.0)
      : 1;

  /// Painted − sampled place for the stroke in progress, or for one that
  /// would start under the cursor.
  Offset? get _stampDelta {
    final at = _gesture == _Gesture.brush && _strokePoints.isNotEmpty
        ? _strokePoints.first
        : _cursorDoc;
    return at == null ? null : c.stampDeltaAt(at);
  }

  void _beginStroke(PointerDownEvent e, Offset doc) {
    _gesture = _Gesture.brush;
    _strokeErase =
        c.tool == ToolType.eraser ||
        (c.tool == ToolType.brush &&
            e.kind == PointerDeviceKind.invertedStylus);
    _strokeStart = DateTime.now();
    _strokePoints = [doc];
    _strokePressures = [_pressureOf(e)];
    _strokeWidths = [_widthOf(e)];
    _bumpPreview();
  }

  /// Forget the gesture in progress without applying it.
  void _dropGesture() {
    if (_gesture == _Gesture.transform) _endTransformDrag();
    if (_polyStartedNow) _cancelPoly();
    _gesturePointer = -1;
    _pinching = false;
    _gesture = _Gesture.none;
    _strokePoints = const [];
    _strokePressures = const [];
    _strokeWidths = const [];
    _lassoPoints = const [];
    _gestureStart = null;
    _gestureCurrent = null;
    _bumpPreview();
  }

  bool _editable() {
    final layer = c.activeLayer;
    if (layer == null) return false;
    if (layer.locked) {
      _snack('Active layer is locked');
      return false;
    }
    if (!layer.hasPixels && !c.isEditingMask) {
      _snack(
        layer.isGroup ? 'Select a layer inside the group to paint' : 'Adjustment layers have no pixels — paint on its mask or pick another layer',
      );
      return false;
    }
    return true;
  }

  void _onPointerMove(PointerMoveEvent e) {
    if (_ignoredPointers.contains(e.pointer)) return;
    _pointerLocals[e.pointer] = e.localPosition;
    if (!_pointerKinds.containsKey(e.pointer)) {
      _pointerKinds[e.pointer] = e.kind.index;
    }
    final doc = _toDoc(_brushAt(e.localPosition));
    if (_pointerLocals.length == 1) _cursorDoc = doc;
    if (_pinching && _pointerLocals.length >= 2) {
      final pts = _pointerLocals.values.toList();
      final mid = (pts[0] + pts[1]) / 2;
      final dist = (pts[0] - pts[1]).distance;
      if (_pinchStartDistance > 0) {
        final newScale = (_pinchStartScale * dist / _pinchStartDistance).clamp(
          0.05,
          12.0,
        );
        c.viewScale = newScale;
        c.viewOffset = mid - _pinchAnchorDoc * newScale;
        c.pingView();
      }
      return;
    }
    if (e.pointer != _gesturePointer) return;
    if (_pinching) return;
    switch (_gesture) {
      case _Gesture.pan:
        c.viewOffset += e.localPosition - _lastPanLocal;
        _lastPanLocal = e.localPosition;
        c.pingView();
      case _Gesture.transform:
        c.setTransformQuad(_transformedQuad(doc));
      case _Gesture.crop:
        c.setCropRect(_croppedRect(doc));
      case _Gesture.brush:
        if (_strokeLifted &&
            DateTime.now().difference(_strokeStart) <
                const Duration(milliseconds: 250)) {
          // a moment to bring the floating stamp to the spot
          _strokePoints = [doc];
          _bumpPreview();
          return;
        }
        final last = _strokePoints.last;
        final minStep = math.max(0.6, c.brushSize * 0.06 / c.viewScale);
        if ((doc - last).distance >= minStep) {
          _strokePoints = [..._strokePoints, doc];
          _strokePressures = [..._strokePressures, _pressureOf(e)];
          _strokeWidths = [..._strokeWidths, _widthOf(e)];
          _bumpPreview();
        }
      case _Gesture.lasso:
        final last = _lassoPoints.last;
        if ((doc - last).distance >= 2.0 / c.viewScale) {
          _lassoPoints = [..._lassoPoints, doc];
          _bumpPreview();
        }
      case _Gesture.rect:
      case _Gesture.gradient:
        _gestureCurrent = doc;
        _bumpPreview();
      case _Gesture.poly:
        _polyCursor = doc;
        _polyLive = [_polyPoints.last, doc];
        _bumpPreview();
      case _Gesture.magnetic:
        _magneticTrack(doc);
      case _Gesture.none:
        break;
    }
  }

  void _onPointerUp(PointerUpEvent e) {
    if (_ignoredPointers.remove(e.pointer)) return;
    _pointerLocals.remove(e.pointer);
    _pointerKinds.remove(e.pointer);
    if (_pointerLocals.length < 2) _pinching = false;
    if (e.pointer != _gesturePointer) return;
    _gesturePointer = -1;
    switch (_gesture) {
      case _Gesture.brush:
        if (c.tool == ToolType.cloneStamp) {
          c.commitCloneStroke(
            _strokePoints,
            _strokePressures,
            widths: _strokeWidths,
          );
        } else {
          c.commitBrushStroke(
            _strokePoints,
            _strokePressures,
            widths: _strokeWidths,
            erase: _strokeErase,
          );
        }
        _strokePoints = const [];
        _strokePressures = const [];
        _strokeWidths = const [];
      case _Gesture.gradient:
        final start = _gestureStart, end = _gestureCurrent;
        if (start != null && end != null && (end - start).distance > 3) {
          c.commitGradient(start, end);
        }
      case _Gesture.rect:
        final a = _gestureStart, b = _gestureCurrent;
        if (a != null && b != null) {
          final rect = Rect.fromPoints(a, b);
          if (rect.width >= 2 && rect.height >= 2) {
            final mask =
                c.tool == ToolType.ellipseSelect ||
                    (c.tool == ToolType.autoRefineSelect &&
                        c.autoRefineShape == ToolType.ellipseSelect)
                ? SelectionMask.ellipse(c.doc.width, c.doc.height, rect)
                : SelectionMask.rectangle(c.doc.width, c.doc.height, rect);
            c.setSelection(mask, mode: _dragCombine);
            if (c.tool == ToolType.autoRefineSelect) {
              c.aiRefineSelection();
            }
          }
        }
      case _Gesture.lasso:
        if (_lassoPoints.length >= 3) {
          c.setSelection(
            SelectionMask.polygon(c.doc.width, c.doc.height, _lassoPoints),
            mode: _dragCombine,
          );
          if (c.tool == ToolType.autoRefineSelect) {
            c.aiRefineSelection();
          }
        }
        _lassoPoints = const [];
      case _Gesture.poly:
        _polyUp(e);
      case _Gesture.magnetic:
        _magneticUp(e);
      case _Gesture.transform:
        _endTransformDrag();
      case _Gesture.crop:
        final r = c.cropRect;
        if (r != null && (r.width < 2 || r.height < 2)) {
          c.setCropRect(_cropPrevRect);
        }
      case _Gesture.pan:
      case _Gesture.none:
        break;
    }
    _snapXs = const [];
    _snapYs = const [];
    _gesture = _Gesture.none;
    _gestureStart = null;
    _gestureCurrent = null;
    _bumpPreview();
  }

  void _onPointerCancel(PointerCancelEvent e) {
    if (_ignoredPointers.remove(e.pointer)) return;
    _pointerLocals.remove(e.pointer);
    _pointerKinds.remove(e.pointer);
    if (_pointerLocals.length < 2) _pinching = false;
    if (e.pointer == _gesturePointer) _dropGesture();
  }

  void _onPointerHover(PointerHoverEvent e) {
    if (_isPen(e.kind)) _penHoverAt = DateTime.now();
    _strokeLifted = false;
    _cursorDoc = _toDoc(e.localPosition);
    if (_polyPoints.isNotEmpty) {
      if (_polyTool == ToolType.magneticLasso) {
        _magneticTrack(_cursorDoc!);
      } else {
        _polyCursor = _cursorDoc;
        _polyLive = [_polyPoints.last, _cursorDoc!];
      }
    }
    _bumpPreview();
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent) {
      final factor = math.exp(-event.scrollDelta.dy * 0.0012);
      _zoomAt(event.localPosition, factor);
    }
  }

  // ---------------------------------------------------------------------------
  // Selection modifiers + polygonal / magnetic lasso

  /// Photoshop modifiers: Shift = add, Alt = subtract, Shift+Alt =
  /// intersect. Null = use the mode chosen in the dock.
  SelectionCombine? _modifierCombine() {
    final kb = HardwareKeyboard.instance;
    final shift = kb.isShiftPressed, alt = kb.isAltPressed;
    if (shift && alt) return SelectionCombine.intersect;
    if (shift) return SelectionCombine.add;
    if (alt) return SelectionCombine.subtract;
    return null;
  }

  bool _polyNearStart() {
    if (_polyPoints.length < 3) return false;
    final cur = _polyCursor;
    if (cur == null) return false;
    return (cur - _polyPoints.first).distance * c.viewScale <= 12;
  }

  bool _isDoubleTap(PointerDownEvent e) {
    final now = DateTime.now();
    final dbl =
        now.difference(_lastPolyTap).inMilliseconds < 350 &&
        (e.localPosition - _lastPolyTapLocal).distance < 10;
    _lastPolyTap = now;
    _lastPolyTapLocal = e.localPosition;
    return dbl;
  }

  void _polyDown(PointerDownEvent e, Offset doc) {
    _polyCursor = doc;
    if (_polyPoints.isEmpty) {
      _polyTool = ToolType.polygonLasso;
      _polyMode = _modifierCombine();
      _polyPoints = [doc];
      _polyLive = const [];
      _polyStartedNow = true;
      _isDoubleTap(e);
      _gesture = _Gesture.poly;
      _bumpPreview();
      return;
    }
    _polyStartedNow = false;
    final dbl = _isDoubleTap(e);
    if (_polyNearStart() || (dbl && _polyPoints.length >= 3)) {
      _finishPoly();
      return;
    }
    // The new corner follows the pointer while it is held and is placed
    // on release (touch-friendly: drag to aim, lift to drop).
    _gesture = _Gesture.poly;
    _polyLive = [_polyPoints.last, doc];
    _bumpPreview();
  }

  void _polyUp(PointerUpEvent e) {
    final cur = _polyCursor;
    if (cur == null || _polyPoints.isEmpty) return;
    final last = _polyPoints.last;
    if ((cur - last).distance * c.viewScale >= 3) {
      if (_polyNearStart()) {
        _finishPoly();
        return;
      }
      _polyPoints = [..._polyPoints, cur];
    }
    _polyStartedNow = false;
    _polyLive = e.kind == PointerDeviceKind.mouse
        ? [_polyPoints.last, cur]
        : const [];
  }

  MagneticLasso _ensureMagnet() {
    if (_magnet == null || _magnetRev != c.revision) {
      _magnet = MagneticLasso.fromImage(c.edgeSource);
      _magnetRev = c.revision;
    }
    return _magnet!;
  }

  void _magneticDown(PointerDownEvent e, Offset doc) {
    final m = _ensureMagnet();
    final width = (c.magneticWidth / c.viewScale).clamp(1, 60).round();
    _polyCursor = doc;
    if (_polyPoints.isEmpty) {
      _polyTool = ToolType.magneticLasso;
      _polyMode = _modifierCombine();
      _polyPoints = [m.snap(doc, width)];
      _polyAnchors
        ..clear()
        ..add(0);
      _polyLive = const [];
      _magLiveTarget = null;
      _polyStartedNow = true;
      _isDoubleTap(e);
      _gesture = _Gesture.magnetic;
      _bumpPreview();
      return;
    }
    _polyStartedNow = false;
    final dbl = _isDoubleTap(e);
    if (_polyNearStart() || (dbl && _polyPoints.length >= 3)) {
      _finishPoly();
      return;
    }
    // A click places a manual anchor at the snapped point.
    _magneticTrack(doc);
    _commitMagneticLive();
    _gesture = _Gesture.magnetic;
    _bumpPreview();
  }

  /// Update the live wire from the last anchor to the (edge-snapped)
  /// cursor and drop automatic anchors every "frequency" pixels.
  void _magneticTrack(Offset doc) {
    if (_polyPoints.isEmpty) return;
    final m = _ensureMagnet();
    _polyCursor = doc;
    final width = (c.magneticWidth / c.viewScale).clamp(1, 60).round();
    final target = m.snap(doc, width);
    if (_magLiveTarget != null && (_magLiveTarget! - target).distance < 1) {
      return;
    }
    _magLiveTarget = target;
    _polyLive = m.path(_polyPoints.last, target, margin: 16 + width);
    if ((target - _polyPoints.last).distance >= c.magneticFrequency) {
      _commitMagneticLive();
    }
    _bumpPreview();
  }

  void _commitMagneticLive() {
    if (_polyLive.length < 2) return;
    _polyPoints = [..._polyPoints, ..._polyLive.skip(1)];
    _polyAnchors.add(_polyPoints.length - 1);
    _polyLive = const [];
    _magLiveTarget = null;
  }

  void _magneticUp(PointerUpEvent e) {
    // Touch / pen have no hover: lifting fixes the segment drawn so far.
    if (e.kind != PointerDeviceKind.mouse) _commitMagneticLive();
    _polyStartedNow = false;
  }

  void _finishPoly() {
    var pts = List<Offset>.of(_polyPoints);
    if (_polyTool == ToolType.magneticLasso && pts.length > 1) {
      if (_polyLive.length > 1) pts.addAll(_polyLive.skip(1));
      // Close along the edge back to the start point.
      final closing = _ensureMagnet().path(pts.last, pts.first, margin: 20);
      pts.addAll(closing.skip(1));
    }
    final mode = _polyMode;
    _cancelPoly();
    if (pts.length >= 3) {
      c.setSelection(
        SelectionMask.polygon(c.doc.width, c.doc.height, pts),
        mode: mode,
      );
    }
  }

  void _cancelPoly() {
    _polyPoints = const [];
    _polyAnchors.clear();
    _polyLive = const [];
    _polyCursor = null;
    _polyTool = null;
    _polyMode = null;
    _polyStartedNow = false;
    _magLiveTarget = null;
    if (_gesture == _Gesture.poly || _gesture == _Gesture.magnetic) {
      _gesture = _Gesture.none;
    }
    _bumpPreview();
  }

  /// Backspace: remove the last corner / magnetic segment.
  void _polyBackspace() {
    if (_polyPoints.length <= 1) {
      _cancelPoly();
      return;
    }
    if (_polyTool == ToolType.magneticLasso && _polyAnchors.length > 1) {
      _polyAnchors.removeLast();
      _polyPoints = _polyPoints.sublist(0, _polyAnchors.last + 1);
    } else {
      _polyPoints = _polyPoints.sublist(0, _polyPoints.length - 1);
    }
    _polyLive = const [];
    _magLiveTarget = null;
    final cur = _polyCursor;
    if (cur != null) {
      if (_polyTool == ToolType.magneticLasso) {
        _magneticTrack(cur);
      } else {
        _polyLive = [_polyPoints.last, cur];
      }
    }
    _bumpPreview();
  }

  Future<void> _runAi(Offset docPoint) async {
    final mode = _modifierCombine();
    final mask = await c.aiAt(docPoint);
    if (!mounted) return;
    if (mask != null) {
      c.setSelection(mask, mode: mode);
      _snack(c.aiReady ? 'AI selection created' : 'Smart selection created');
    } else {
      _snack('Selection failed');
    }
  }

  // ---------------------------------------------------------------------------
  // Keyboard (design guide §6)

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    final inTextField =
        FocusManager.instance.primaryFocus?.context
            // the focus sits on a widget inside the text field
            ?.findAncestorStateOfType<EditableTextState>() !=
        null;
    // Пробел — временная панорама холста в любом инструменте.
    if (event.logicalKey == LogicalKeyboardKey.space && !inTextField) {
      _spaceHeld = event is KeyDownEvent;
      return KeyEventResult.handled;
    }
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final kb = HardwareKeyboard.instance;
    final ctrl = kb.isControlPressed || kb.isMetaPressed;
    final shift = kb.isShiftPressed;
    final key = event.logicalKey;

    KeyEventResult handled(VoidCallback fn) {
      fn();
      return KeyEventResult.handled;
    }

    final alt = kb.isAltPressed;
    if (ctrl) {
      if (key == LogicalKeyboardKey.keyG && alt) {
        return handled(c.toggleActiveClip);
      }
      if (key == LogicalKeyboardKey.keyG && shift) {
        return handled(c.ungroupActive);
      }
      if (key == LogicalKeyboardKey.keyG) {
        return handled(() => c.groupSelectedLayers());
      }
      if (key == LogicalKeyboardKey.keyD) return handled(c.clearSelection);
      if (key == LogicalKeyboardKey.bracketRight) {
        return handled(() => c.moveActiveLayer(1));
      }
      if (key == LogicalKeyboardKey.bracketLeft) {
        return handled(() => c.moveActiveLayer(-1));
      }
      if (key == LogicalKeyboardKey.keyE) return handled(c.mergeActiveDown);
      if (key == LogicalKeyboardKey.keyZ && shift) {
        return handled(() => c.canRedo ? c.redo() : null);
      }
      if (key == LogicalKeyboardKey.keyZ) return handled(c.undo);
      if (key == LogicalKeyboardKey.keyY) return handled(c.redo);
      if (key == LogicalKeyboardKey.keyS) return handled(_exportPng);
      if (key == LogicalKeyboardKey.keyO) return handled(_openImage);
      if (key == LogicalKeyboardKey.keyV && !inTextField) {
        return handled(() {
          c.pasteImageFromClipboard();
        });
      }
      if (key == LogicalKeyboardKey.keyN && shift) {
        return handled(() => c.addBlankLayer());
      }
      if (key == LogicalKeyboardKey.keyN) return handled(_newDocumentDialog);
      if (key == LogicalKeyboardKey.keyJ) {
        if (c.hasSelection) {
          return handled(() => _selectionToLayer(cut: shift));
        }
        return handled(c.duplicateSelectedLayers);
      }
      if (key == LogicalKeyboardKey.keyA) return handled(c.selectAll);
      if (key == LogicalKeyboardKey.equal ||
          key == LogicalKeyboardKey.numpadAdd) {
        return handled(() => _zoomAt(_fitRect.center, 1.2));
      }
      if (key == LogicalKeyboardKey.minus ||
          key == LogicalKeyboardKey.numpadSubtract) {
        return handled(() => _zoomAt(_fitRect.center, 0.83));
      }
      if (key == LogicalKeyboardKey.digit0) {
        return handled(() => c.fitView(_fitRect));
      }
      return KeyEventResult.ignored;
    }
    if (inTextField) return KeyEventResult.ignored;
    if (_polyPoints.isNotEmpty) {
      if (key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.numpadEnter) {
        return handled(_finishPoly);
      }
      if (key == LogicalKeyboardKey.escape) return handled(_cancelPoly);
      if (key == LogicalKeyboardKey.backspace ||
          key == LogicalKeyboardKey.delete) {
        return handled(_polyBackspace);
      }
    }
    if (key == LogicalKeyboardKey.keyX) return handled(c.swapColors);
    if (key == LogicalKeyboardKey.keyD) return handled(c.resetColors);
    if (key == LogicalKeyboardKey.keyL) {
      return handled(() {
        if (shift && c.tool.isLasso) {
          // Shift+L cycles lasso variants (Photoshop).
          const order = [
            ToolType.lassoSelect,
            ToolType.polygonLasso,
            ToolType.magneticLasso,
          ];
          c.setTool(order[(order.indexOf(c.tool) + 1) % order.length]);
        } else {
          c.setTool(c.lastLasso);
        }
      });
    }
    if (c.tool == ToolType.crop) {
      if (key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.numpadEnter) {
        return handled(_applyCrop);
      }
      if (key == LogicalKeyboardKey.escape) {
        final full =
            Offset.zero & Size(c.doc.width.toDouble(), c.doc.height.toDouble());
        if (c.cropRect != full) return handled(c.resetCrop);
      }
    }
    if (c.transformActive && key == LogicalKeyboardKey.enter) {
      return handled(_applyTransform);
    }
    if (key == LogicalKeyboardKey.escape) {
      return handled(() {
        if (c.transformActive) {
          c.tool == ToolType.transform
              ? c.dismissTransform()
              : c.cancelTransform();
        } else if (c.hasSelection) {
          c.clearSelection();
        } else if (c.tool != ToolType.none) {
          c.cancelTool();
        }
      });
    }
    if (key == LogicalKeyboardKey.delete ||
        key == LogicalKeyboardKey.backspace) {
      if (c.hasSelection) return handled(c.deleteSelection);
      return KeyEventResult.ignored;
    }
    // Single-letter tool shortcuts.
    for (final tool in ToolType.values) {
      final letter = tool.shortcut;
      if (letter == null) continue;
      if (key == LogicalKeyboardKey(letter.toLowerCase().codeUnits.first)) {
        return handled(() => c.setTool(tool));
      }
    }
    return KeyEventResult.ignored;
  }

  // ---------------------------------------------------------------------------
  // File dialogs / document actions

  Future<void> _newDocumentDialog() async {
    var wText = TextEditingController(text: '1024');
    var hText = TextEditingController(text: '768');
    final created = await showDialog<bool>(
      context: context,
      builder: (ctx) => GlassDialog(
        title: const Text('New document'),
        content: StatefulBuilder(
          builder: (ctx, setLocal) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final preset in const [
                    (1024, 1024),
                    (1920, 1080),
                    (1080, 1920),
                    (800, 600),
                  ])
                    GlassChip(
                      label: Text('${preset.$1}×${preset.$2}'),
                      selected:
                          wText.text == '${preset.$1}' &&
                          hText.text == '${preset.$2}',
                      onSelected: (_) => setLocal(() {
                        wText.text = '${preset.$1}';
                        hText.text = '${preset.$2}';
                      }),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: GlassTextField(
                      controller: wText,
                      keyboardType: TextInputType.number,
                      label: 'Width',
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: GlassTextField(
                      controller: hText,
                      keyboardType: TextInputType.number,
                      label: 'Height',
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          GlassTextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          GlassTextButton(
            primary: true,
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Create'),
          ),
        ],
      ),
    );
    if (created != true) return;
    final w = int.tryParse(wText.text) ?? 1024;
    final h = int.tryParse(hText.text) ?? 768;
    wText.dispose();
    hText.dispose();
    if (w < 1 || h < 1 || w > 8192 || h > 8192) {
      _snack('Size must be 1..8192 px');
      return;
    }
    c.setDocument(
      PhotoDocument.blank(
        w.clamp(1, 8192),
        h.clamp(1, 8192),
        title: 'Untitled',
      ),
    );
    _snack('New document $w×$h');
  }

  /// "Canvas size…" dialog: change the canvas size (grow or shrink),
  /// anchored at a chosen point, optionally deleting cropped pixels.
  /// One undo step.
  Future<void> _showCanvasSizeDialog() async {
    var wCtrl = TextEditingController(text: '${c.doc.width}');
    var hCtrl = TextEditingController(text: '${c.doc.height}');
    // Anchor: which point of the old canvas stays put when it grows.
    // Values are (dx, dy) offsets of the new canvas' top-left relative
    // to the old top-left for a grow; symmetric for a shrink.
    _CanvasAnchor? _anchor;
    var _deletePixels = true;
    _CanvasAnchor _anchorOrDefault() => _anchor ?? _canvasAnchors[4]; // 'Центр'

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => GlassDialog(
          title: const Text('Canvas size…'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: GlassTextField(
                      controller: wCtrl,
                      keyboardType: TextInputType.number,
                      label: 'Width',
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: GlassTextField(
                      controller: hCtrl,
                      keyboardType: TextInputType.number,
                      label: 'Height',
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              const Text(
                'Якорь (что остаётся на месте):',
                style: TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final a in _canvasAnchors)
                    GlassChip(
                      label: Text(a.label),
                      selected: _anchor == a,
                      onSelected: (_) => setLocal(() => _anchor = a),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  GlassCheckbox(
                    value: _deletePixels,
                    onChanged: (v) => setLocal(() => _deletePixels = v),
                  ),
                  const Expanded(
                    child: Text(
                      'Удалить лишнее за пределами холста',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
            ],
          ),
          actions: [
            GlassTextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Отмена'),
            ),
            GlassTextButton(
              primary: true,
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Применить'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    final w = int.tryParse(wCtrl.text);
    final h = int.tryParse(hCtrl.text);
    if (w == null || h == null || w < 1 || h < 1 || w > 8192 || h > 8192) {
      _snack('Size must be 1..8192 px');
      return;
    }
    final a = _anchorOrDefault();
    final oldW = c.doc.width.toDouble();
    final oldH = c.doc.height.toDouble();
    final newW = w.toDouble();
    final newH = h.toDouble();
    // Top-left corner of the new canvas in document (old-canvas) coords.
    // Negative = canvas grows beyond the old top/left edge.
    final nx = (oldW - newW) * a.dx;
    final ny = (oldH - newH) * a.dy;
    final r = Rect.fromLTWH(nx, ny, newW, newH);
    if (c.fillBusy) {
      _snack('Canvas size is available when the AI fill is done');
      return;
    }
    await c.cropTo(r, deletePixels: _deletePixels);
    _snack('Canvas ${c.doc.width}×${c.doc.height}');
  }

  Future<void> _openImage() async {
    try {
      final doc = await pickImageDocument();
      if (doc == null) return;
      c.setDocument(doc);
      _snack('Opened ${doc.title}');
    } on FormatException catch (e) {
      _snack(e.message);
    } catch (e) {
      _snack('Could not open the image: $e');
    }
  }

  final GlobalKey _exportKey = GlobalKey();

  /// Save / share the flattened picture as PNG: "Save as" on desktop,
  /// the share sheet on phones (save to Files / Photos, send anywhere).
  Future<void> _exportPng() async {
    final flat = compositeDocument(c.doc);
    final w = flat.width, h = flat.height;
    final raw = flat.getBytes(order: img.ChannelOrder.rgba);
    final bytes = await Isolate.run(
      () => img.encodePng(
        img.Image.fromBytes(
          width: w,
          height: h,
          bytes: raw.buffer,
          numChannels: 4,
          order: img.ChannelOrder.rgba,
        ),
      ),
    );
    var name = c.doc.title.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    if (name.isEmpty) name = 'image';
    final box = _exportKey.currentContext?.findRenderObject() as RenderBox?;
    final origin = box != null && box.hasSize
        ? box.localToGlobal(Offset.zero) & box.size
        : null;
    try {
      final path = await saveImageBytes(
        Uint8List.fromList(bytes),
        '$name.png',
        shareOrigin: origin,
      );
      if (path != null) _snack('Saved: $path');
    } catch (e) {
      _snack('Export failed: $e');
    }
  }

  // ---------------------------------------------------------------------------
  // Text tool

  Future<void> _textDialogAt(Offset docPoint, {PhotoLayer? existing}) async {
    final isEditing = existing != null && existing.text != null;
    final initial = existing?.text;
    final textCtrl = TextEditingController(text: initial?.text ?? '');
    var fontSize = initial?.fontSize ?? 64.0;
    var bold = initial?.bold ?? false;
    var italic = initial?.italic ?? false;
    var argb = initial?.argb ?? c.foregroundArgb;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => GlassDialog(
        title: Text(isEditing ? 'Edit text' : 'Text layer'),
        content: StatefulBuilder(
          builder: (ctx, setLocal) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              GlassTextField(
                controller: textCtrl,
                autofocus: true,
                minLines: 1,
                maxLines: 4,
                hint: 'Type something…',
              ),
              const SizedBox(height: 10),
              Text(
                'Size ${fontSize.round()}px',
                style: const TextStyle(fontSize: 12),
              ),
              GlassSlider(
                value: fontSize,
                min: 8,
                max: 400,
                onChanged: (v) => setLocal(() => fontSize = v),
                magnetic: false,
              ),
              Row(
                children: [
                  GlassCheckbox(
                    value: bold,
                    onChanged: (v) => setLocal(() => bold = v),
                  ),
                  const Text('Bold'),
                  const SizedBox(width: 16),
                  GlassCheckbox(
                    value: italic,
                    onChanged: (v) => setLocal(() => italic = v),
                  ),
                  const Text('Italic'),
                ],
              ),
              ColorField(
                label: 'Text colour',
                argb: argb,
                onChanged: (v) => setLocal(() => argb = v),
              ),
            ],
          ),
        ),
        actions: [
          GlassTextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          GlassTextButton(
            primary: true,
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(isEditing ? 'Update' : 'Add text'),
          ),
        ],
      ),
    );
    if (confirmed != true || textCtrl.text.trim().isEmpty) {
      textCtrl.dispose();
      return;
    }
    final data = TextLayerData(
      text: textCtrl.text,
      x: isEditing ? initial!.x : docPoint.dx,
      y: isEditing ? initial!.y : docPoint.dy,
      fontSize: fontSize,
      argb: argb,
      bold: bold,
      italic: italic,
    );
    textCtrl.dispose();
    final image = await _renderTextImage(data);
    if (!mounted) return;
    // Tapping with the text tool while a text layer is active edits it.
    final target =
        existing ??
        (c.activeLayer?.kind == LayerKind.text ? c.activeLayer : null);
    c.addTextLayer(data, image, existing: target);
    _snack(isEditing ? 'Text updated' : 'Text layer added');
  }

  // Рендер текста живёт в контроллере (нужен и панели слоёв для перекраски).
  Future<img.Image> _renderTextImage(TextLayerData data) =>
      c.renderTextImage(data);
}

/// '/' works in Windows file APIs as well as POSIX ones.

/// One anchor point for the canvas resize: where the old content stays
/// put when the canvas grows/shrinks (dx, dy in 0..1 across the old canvas).
class _CanvasAnchor {
  final double dx, dy;
  final String label;
  const _CanvasAnchor(this.dx, this.dy, this.label);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _CanvasAnchor &&
          runtimeType == other.runtimeType &&
          dx == other.dx &&
          dy == other.dy &&
          label == other.label;
  @override
  int get hashCode => Object.hash(dx, dy, label);
}

const List<_CanvasAnchor> _canvasAnchors = [
  _CanvasAnchor(0, 0, 'По левому верхнему'),
  _CanvasAnchor(0.5, 0, 'По верхнему краю'),
  _CanvasAnchor(1, 0, 'По правому верхнему'),
  _CanvasAnchor(0, 0.5, 'По левому краю'),
  _CanvasAnchor(0.5, 0.5, 'Центр'),
  _CanvasAnchor(1, 0.5, 'По правому краю'),
  _CanvasAnchor(0, 1, 'По левому нижнему'),
  _CanvasAnchor(0.5, 1, 'По нижнему краю'),
  _CanvasAnchor(1, 1, 'По правому нижнему'),
];

// ---------------------------------------------------------------------------
// Canvas painter

/// A layer drawn by the canvas itself during a transform drag.
class _Overlay {
  _Overlay({
    required this.frame,
    required this.opacity,
    required this.pixels,
    required this.pixelsRect,
    required this.pixelsMove,
    required this.hide,
    required this.hideRect,
    required this.hideMoves,
    required this.hideOutside,
  });

  final Rect frame;
  final double opacity;

  /// Null for a mask without pixels (adjustment): it is shown as a tint.
  final ui.Image? pixels;
  final Rect pixelsRect;
  final bool pixelsMove;

  /// What the mask hides (alpha), when it does not go with the pixels.
  final ui.Image? hide;
  final Rect hideRect;
  final bool hideMoves;

  /// How much a moving mask hides past its own area, 0..1.
  final double hideOutside;

  void paint(Canvas canvas, List<Offset> quad, Rect docRect) {
    final h = homographyFromQuad(frame, quad);
    final matrix = Float64List.fromList([
      ...[h[0], h[3], 0, h[6]],
      ...[h[1], h[4], 0, h[7]],
      ...[0, 0, 1, 0],
      ...[h[2], h[5], 0, h[8]],
    ]);
    void draw(ui.Image image, Rect to, bool moves) {
      canvas.save();
      if (moves) canvas.transform(matrix);
      canvas.drawImageRect(
        image,
        Offset.zero & Size(image.width + 0.0, image.height + 0.0),
        to,
        Paint()..filterQuality = FilterQuality.medium,
      );
      canvas.restore();
    }

    void drawHidden(Color outside) {
      final image = hide;
      if (image == null) return;
      draw(image, hideRect, hideMoves);
      if (hideOutside > 0) {
        canvas.drawPath(
          Path()
            ..fillType = PathFillType.evenOdd
            ..addRect(docRect.expandToInclude(quadBounds(quad)))
            ..addPolygon(quad, true),
          Paint()..color = outside.withValues(alpha: hideOutside),
        );
      }
    }

    final px = pixels;
    if (px == null) {
      canvas.save();
      canvas.clipRect(docRect);
      drawHidden(const Color(0xFFE60000));
      canvas.restore();
      return;
    }
    // a mask that stays covers the canvas only
    final canvasOnly = hide != null && !hideMoves;
    canvas.save();
    if (canvasOnly) canvas.clipRect(docRect);
    canvas.saveLayer(
      null,
      Paint()..color = Colors.white.withValues(alpha: opacity),
    );
    draw(px, pixelsRect, pixelsMove);
    canvas.saveLayer(null, Paint()..blendMode = ui.BlendMode.dstOut);
    drawHidden(Colors.black);
    canvas.restore();
    canvas.restore();
    canvas.restore();
  }
}

class _CanvasPainter extends CustomPainter {
  _CanvasPainter({
    required this.composite,
    required this.selectionOverlay,
    required this.docWidth,
    required this.docHeight,
    required this.scale,
    required this.offset,
    required this.checkerLight,
    required this.checkerDark,
    required this.strokePoints,
    required this.strokePressures,
    required this.brushSize,
    required this.brushHardness,
    required this.brushArgb,
    required this.brushOpacity,
    required this.erase,
    this.strokeWidths = const [],
    this.dynamics = const BrushDynamics(),
    this.stamp = false,
    this.stampPicking = false,
    this.stampSource,
    this.stampDelta,
    required this.lassoPoints,
    required this.polyPoints,
    required this.polyLive,
    required this.polyNearStart,
    required this.rectPreview,
    required this.ellipsePreview,
    required this.gradientStart,
    required this.gradientEnd,
    required this.antDots,
    required this.antsPhase,
    required this.cursorDoc,
    required this.showBrushCursor,
    this.overlay,
    this.overlayQuad = const [],
    this.frame = const [],
    this.rotateHandle,
    this.frameGrid = false,
    required this.accentColor,
    this.cropRect,
    this.snapXs = const [],
    this.snapYs = const [],
  });

  final Rect? cropRect;
  final List<double> snapXs;
  final List<double> snapYs;

  final ui.Image? composite;
  final ui.Image? selectionOverlay;
  final int docWidth;
  final int docHeight;
  final double scale;
  final Offset offset;
  final Color checkerLight;
  final Color checkerDark;
  final List<Offset> strokePoints;
  final List<double> strokePressures;
  final double brushSize;
  final double brushHardness;
  final int brushArgb;
  final double brushOpacity;
  final bool erase;
  final List<double> strokeWidths;
  final BrushDynamics dynamics;

  /// Clone stamp: the brush shows the pixels it copies.
  final bool stamp;
  final bool stampPicking;
  final Offset? stampSource;
  final Offset? stampDelta;
  final List<Offset> lassoPoints;
  final List<Offset> polyPoints;
  final List<Offset> polyLive;
  final bool polyNearStart;
  final Rect? rectPreview;
  final bool ellipsePreview;
  final Offset? gradientStart;
  final Offset? gradientEnd;
  final List<Float32List> antDots;
  final int antsPhase;
  final Offset? cursorDoc;
  final bool showBrushCursor;

  /// Pixels / mask being dragged in the transform frame, and where to.
  final _Overlay? overlay;
  final List<Offset> overlayQuad;

  /// The transform frame (empty = none); with [rotateHandle] (and the point
  /// it is tied to) all handles are shown.
  final List<Offset> frame;
  final (Offset, Offset)? rotateHandle;

  /// Thirds inside the frame: they show the perspective.
  final bool frameGrid;
  final Color accentColor;

  /// Fills circles (centre, radius, strength) with the picture shifted by
  /// [delta], soft at the edge like the brush.
  void _paintSample(
    Canvas canvas,
    List<(Offset, double, double)> dabs,
    Offset delta,
  ) {
    final picture = composite;
    if (picture == null || dabs.isEmpty) return;
    var bounds = Rect.fromCircle(center: dabs.first.$1, radius: dabs.first.$2);
    for (final (p, r, _) in dabs) {
      bounds = bounds.expandToInclude(Rect.fromCircle(center: p, radius: r));
    }
    canvas.saveLayer(
      bounds,
      Paint()..color = Color.fromRGBO(0, 0, 0, brushOpacity),
    );
    final hard = brushHardness.clamp(0.0, 0.98);
    for (final (p, r, strength) in dabs) {
      final full = Color.fromRGBO(255, 255, 255, strength);
      canvas.drawCircle(
        p,
        r,
        Paint()
          ..shader = ui.Gradient.radial(
            p,
            r,
            [full, full, const Color(0x00FFFFFF)],
            [0, hard, 1],
          ),
      );
    }
    canvas.drawImageRect(
      picture,
      Rect.fromLTWH(0, 0, picture.width.toDouble(), picture.height.toDouble()),
      Rect.fromLTWH(
        0,
        0,
        docWidth.toDouble(),
        docHeight.toDouble(),
      ).shift(delta),
      Paint()
        ..blendMode = ui.BlendMode.srcIn
        ..filterQuality = FilterQuality.medium,
    );
    canvas.restore();
  }

  void _paintFrame(Canvas canvas) {
    final q = frame;
    final lw = 2.5 / scale;
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = lw
      ..color = accentColor;
    final white = Paint()..color = Colors.white;
    if (frameGrid) {
      final h = homographyFromQuad(const Rect.fromLTWH(0, 0, 3, 3), q);
      final thin = Paint()
        ..strokeWidth = 1 / scale
        ..color = accentColor.withValues(alpha: 0.7);
      for (var i = 1.0; i < 3; i++) {
        for (final (a, b) in [
          (Offset(i, 0), Offset(i, 3)),
          (Offset(0, i), Offset(3, i)),
        ]) {
          canvas.drawLine(applyHomography(h, a), applyHomography(h, b), thin);
        }
      }
    }
    canvas.drawPath(Path()..addPolygon(q, true), line);
    final rotate = rotateHandle;
    if (rotate == null) return;
    for (final p in q) {
      final r = Rect.fromCenter(
        center: p,
        width: 12 / scale,
        height: 12 / scale,
      );
      canvas
        ..drawRect(r, white)
        ..drawRect(r, line);
    }
    for (var i = 0; i < 4; i++) {
      final m = (q[i] + q[(i + 1) % 4]) / 2;
      canvas
        ..drawCircle(m, 5 / scale, white)
        ..drawCircle(m, 5 / scale, line);
    }
    final (at, from) = rotate;
    canvas
      ..drawLine(from, at, line)
      ..drawCircle(at, 9 / scale, white)
      ..drawCircle(at, 9 / scale, line);
  }

  void _crosshair(Canvas canvas, Offset at) {
    final arm = 9 / scale;
    for (final (color, width) in [
      (Colors.black.withValues(alpha: 0.6), 3.5 / scale),
      (Colors.white, 1.6 / scale),
    ]) {
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..color = color
        ..strokeWidth = width;
      canvas.drawLine(at.translate(-arm, 0), at.translate(arm, 0), paint);
      canvas.drawLine(at.translate(0, -arm), at.translate(0, arm), paint);
      canvas.drawCircle(at, arm * 0.6, paint);
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    // Clip to the canvas widget bounds so the document can never paint
    // over the tool dock / side panels. Outside the document stays
    // transparent, letting the glass background show through (instead
    // of a hard-coded grey rectangle behind the document).
    canvas.clipRect(Offset.zero & size);

    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    canvas.scale(scale);
    final docRect = Rect.fromLTWH(
      0,
      0,
      docWidth.toDouble(),
      docHeight.toDouble(),
    );
    canvas.save();
    canvas.clipRect(docRect);

    // Checkerboard (transparency).
    paintCheckerboard(
      canvas,
      docRect,
      cell: 16,
      light: checkerLight,
      dark: checkerDark,
    );

    final comp = composite;
    if (comp != null) {
      canvas.drawImageRect(
        comp,
        Rect.fromLTWH(0, 0, comp.width.toDouble(), comp.height.toDouble()),
        docRect,
        Paint()..filterQuality = FilterQuality.medium,
      );
    }
    final sel = selectionOverlay;
    if (sel != null) {
      canvas.drawImageRect(
        sel,
        Rect.fromLTWH(0, 0, sel.width.toDouble(), sel.height.toDouble()),
        docRect,
        Paint()..filterQuality = FilterQuality.low,
      );
    }

    final over = overlay;
    if (over != null && overlayQuad.length == 4) {
      // moved pixels may go past the canvas: show them (they are kept)
      canvas.restore();
      over.paint(canvas, overlayQuad, docRect);
      canvas.save();
      canvas.clipRect(docRect);
    }
    if (frame.length == 4) {
      canvas.restore();
      _paintFrame(canvas);
      canvas.save();
      canvas.clipRect(docRect);
    }

    // Marching ants.
    final ants = antDots[antsPhase];
    if (ants.isNotEmpty) {
      final sz = math.max(1.0, 1.6 / scale);
      canvas.save();
      canvas.translate(sz / 2, sz / 2);
      canvas.drawRawPoints(
        ui.PointMode.points,
        ants,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.9)
          ..strokeWidth = sz
          ..strokeCap = StrokeCap.square,
      );
      canvas.restore();
    }

    // In-progress stroke preview.
    double widthAt(int i) => i < strokeWidths.length ? strokeWidths[i] : 1;
    double pressureAt(int i) =>
        i < strokePressures.length ? strokePressures[i] : 1;
    final delta = stampDelta;
    if (stamp) {
      if (delta != null) {
        _paintSample(canvas, [
          for (var i = 0; i < strokePoints.length; i++)
            (
              strokePoints[i],
              brushSize / 2 * dynamics.sizeAt(pressureAt(i)) * widthAt(i),
              dynamics.opacityAt(pressureAt(i)),
            ),
        ], delta);
      }
    } else if (strokePoints.isNotEmpty) {
      final color = Color(brushArgb);
      // One layer for the whole stroke: overlapping dabs stay within the
      // brush opacity, like the finished stroke.
      canvas.saveLayer(
        null,
        Paint()..color = Colors.white.withValues(alpha: brushOpacity),
      );
      for (var i = 0; i < strokePoints.length; i++) {
        final pr = i < strokePressures.length
            ? strokePressures[i].clamp(0.05, 1.0)
            : 1.0;
        final r = brushSize / 2 * dynamics.sizeAt(pr) * widthAt(i);
        final outerAlpha = erase ? 0.25 : 0.35;
        canvas.drawCircle(
          strokePoints[i],
          r,
          Paint()
            ..color = erase
                ? Colors.white.withValues(alpha: outerAlpha)
                : color.withValues(alpha: outerAlpha),
        );
        canvas.drawCircle(
          strokePoints[i],
          r * brushHardness.clamp(0.05, 1.0),
          Paint()
            ..color = erase
                ? Colors.white
                : color.withValues(alpha: dynamics.opacityAt(pr)),
        );
      }
      canvas.restore();
    }

    // Lasso preview.
    if (lassoPoints.length > 1) {
      final path = Path()..moveTo(lassoPoints.first.dx, lassoPoints.first.dy);
      for (final p in lassoPoints.skip(1)) {
        path.lineTo(p.dx, p.dy);
      }
      if (lassoPoints.length > 2) path.close();
      canvas.drawPath(
        path,
        Paint()
          ..color = const Color(0xFF3BA7B5).withValues(alpha: 0.18)
          ..style = PaintingStyle.fill,
      );
      canvas.drawPath(
        path,
        Paint()
          ..color = const Color(0xFF3BA7B5)
          ..strokeWidth = math.max(1.0, 1.5 / scale)
          ..style = PaintingStyle.stroke,
      );
    }

    // Polygonal / magnetic lasso in progress.
    if (polyPoints.isNotEmpty) {
      final path = Path()..moveTo(polyPoints.first.dx, polyPoints.first.dy);
      for (final p in polyPoints.skip(1)) {
        path.lineTo(p.dx, p.dy);
      }
      final live = Path();
      if (polyLive.length > 1) {
        live.moveTo(polyLive.first.dx, polyLive.first.dy);
        for (final p in polyLive.skip(1)) {
          live.lineTo(p.dx, p.dy);
        }
      }
      final w = math.max(1.0, 1.6 / scale);
      for (final pth in [path, live]) {
        canvas.drawPath(
          pth,
          Paint()
            ..color = const Color(0xCCFFFFFF)
            ..strokeWidth = w * 2.6
            ..style = PaintingStyle.stroke
            ..strokeJoin = StrokeJoin.round,
        );
        canvas.drawPath(
          pth,
          Paint()
            ..color = const Color(0xFF1E88E5)
            ..strokeWidth = w
            ..style = PaintingStyle.stroke
            ..strokeJoin = StrokeJoin.round,
        );
      }
      // Start marker: grows when the cursor is close enough to close.
      final r = (polyNearStart ? 7.0 : 4.5) / scale;
      canvas.drawCircle(
        polyPoints.first,
        r,
        Paint()..color = polyNearStart ? accentColor : const Color(0xFFFFFFFF),
      );
      canvas.drawCircle(
        polyPoints.first,
        r,
        Paint()
          ..color = const Color(0xFF1E88E5)
          ..style = PaintingStyle.stroke
          ..strokeWidth = w,
      );
    }

    // Rect / ellipse preview.
    final rect = rectPreview;
    if (rect != null && !rect.isEmpty) {
      final paint = Paint()
        ..color = const Color(0xFF3BA7B5)
        ..strokeWidth = math.max(1.0, 1.5 / scale)
        ..style = PaintingStyle.stroke;
      if (ellipsePreview) {
        canvas.drawOval(rect, paint);
      } else {
        canvas.drawRect(rect, paint);
      }
    }

    // Gradient direction preview.
    final gs = gradientStart, ge = gradientEnd;
    if (gs != null && ge != null) {
      canvas.drawLine(
        gs,
        ge,
        Paint()
          ..color = Colors.white
          ..strokeWidth = math.max(1.0, 2 / scale),
      );
      canvas.drawCircle(
        gs,
        math.max(3.0, 5 / scale),
        Paint()..color = Colors.white,
      );
      canvas.drawCircle(
        ge,
        math.max(3.0, 5 / scale),
        Paint()..color = const Color(0xFF3BA7B5),
      );
    }

    // Brush cursor ring.
    final cursor = cursorDoc;
    if (stamp && !stampPicking) {
      final from = strokePoints.isNotEmpty && delta != null
          ? strokePoints.last - delta
          : cursor != null && delta != null
          ? cursor - delta
          : stampSource;
      if (from != null) _crosshair(canvas, from);
    }
    if (stamp && stampPicking && cursor != null) _crosshair(canvas, cursor);
    if (stamp && !stampPicking && cursor != null && delta != null) {
      _paintSample(canvas, [(cursor, brushSize / 2, 1)], delta);
    }
    if (showBrushCursor && cursor != null) {
      canvas.drawCircle(
        cursor,
        brushSize / 2,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = math.max(0.8, 1 / scale)
          ..color = Colors.white.withValues(alpha: 0.85),
      );
      canvas.drawCircle(
        cursor,
        brushSize / 2,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = math.max(0.8, 1 / scale) * 0.5
          ..color = Colors.black.withValues(alpha: 0.35),
      );
    }
    canvas.restore();

    // Document border.
    canvas.drawRect(
      docRect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1.0, 1 / scale)
        ..color = Colors.white.withValues(alpha: 0.6),
    );

    // Snap guides (move / crop).
    final guide = Paint()
      ..color = const Color(0xFFFF2D95)
      ..strokeWidth = math.max(1.0, 1.2 / scale);
    final far = 1e5;
    for (final x in snapXs) {
      canvas.drawLine(Offset(x, -far), Offset(x, far), guide);
    }
    for (final y in snapYs) {
      canvas.drawLine(Offset(-far, y), Offset(far, y), guide);
    }

    // Crop frame: dim outside, thirds grid, handles.
    final cr = cropRect;
    if (cr != null) {
      final outside = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Rect.fromLTRB(-far, -far, far, far))
        ..addRect(cr);
      canvas.drawPath(outside, Paint()..color = const Color(0x99000000));
      final lw = math.max(1.0, 1.5 / scale);
      final thin = Paint()
        ..color = Colors.white.withValues(alpha: 0.45)
        ..strokeWidth = lw * 0.6;
      for (var i = 1; i < 3; i++) {
        final x = cr.left + cr.width * i / 3;
        final y = cr.top + cr.height * i / 3;
        canvas.drawLine(Offset(x, cr.top), Offset(x, cr.bottom), thin);
        canvas.drawLine(Offset(cr.left, y), Offset(cr.right, y), thin);
      }
      canvas.drawRect(
        cr,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = lw * 1.4
          ..color = Colors.white,
      );
      final hl = 18 / scale, hw = 4 / scale;
      final hp = Paint()..color = Colors.white;
      for (final (p, sx, sy) in [
        (cr.topLeft, 1.0, 1.0),
        (cr.topRight, -1.0, 1.0),
        (cr.bottomRight, -1.0, -1.0),
        (cr.bottomLeft, 1.0, -1.0),
      ]) {
        canvas.drawRect(Rect.fromPoints(p, p + Offset(hl * sx, hw * sy)), hp);
        canvas.drawRect(Rect.fromPoints(p, p + Offset(hw * sx, hl * sy)), hp);
      }
      for (final m in [
        cr.topCenter,
        cr.centerRight,
        cr.bottomCenter,
        cr.centerLeft,
      ]) {
        canvas.drawRect(
          Rect.fromCenter(center: m, width: hl * 0.8, height: hl * 0.8),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = hw * 0.7
            ..color = Colors.white,
        );
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CanvasPainter old) => true; // driven by listenables
}
