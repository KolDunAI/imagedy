import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart'
    show
        kSecondaryMouseButton,
        LongPressGestureRecognizer,
        PointerDeviceKind,
        VerticalDragGestureRecognizer;
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/services.dart';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import '../model/document.dart';
import '../state/editor_controller.dart';

import 'package:glass_ui/glass_ui.dart';

import 'adjustment_panel.dart';
import 'controls.dart';
import 'layer_style_dialog.dart';
import 'solo.dart';
import 'app_icons.dart';

/// Layers as a dock on the right edge (same behaviour as the tools dock):
/// every layer is a rounded thumbnail with the image's aspect ratio. The
/// pointer stretches the nearest thumbnails to the left, the stretched
/// tile shows the mask (if any) and the name. Tapping a layer makes it
/// active and opens it: the layer commands (lock, clip, duplicate, delete,
/// …) appear in its row, as many as fit; the rest go to the controls that
/// slide out below it, between its left edge and the column of the other
/// thumbnails (opacity, blend mode, …, and Layer style at the bottom).
/// A double tap on the name edits it in place; hold and move (with a mouse
/// just move) drags the layer to another place in the stack.
class LayerDock extends StatefulWidget {
  const LayerDock({
    super.key,
    required this.controller,
    this.pointer,
    this.onEditTextLayer,
    this.grow = 236,
    this.showLabels = false,
    this.endPadding = 14,
    this.onAddPinned,
  });

  final EditorController controller;
  final ValueListenable<Offset?>? pointer;
  final void Function(PhotoLayer layer)? onEditTextLayer;

  /// Collapsed column width.
  static const double base = 48;

  /// Extra width of a stretched (open) layer.
  final double grow;

  /// Names next to the icons of the "add layer" options.
  final bool showLabels;

  /// Free space below the last layer at the end of the scroll.
  final double endPadding;

  /// The "add layer" options were pinned open / closed.
  final ValueChanged<bool>? onAddPinned;

  /// [grow] for a window: wide enough for long names and a precise opacity
  /// slider, but always inside the screen.
  static double growFor(double window) =>
      (window - base - 48).clamp(160.0, 372.0);

  @override
  State<LayerDock> createState() => LayerDockState();
}

class LayerDockState extends State<LayerDock> {
  final Map<String, (Object, int, Future<ui.Image?>)> _thumbs = {};
  final Map<String, bool> _expanded = {};

  /// Layer whose controls are shown (null = none).
  String? openId;

  /// Layer whose name is being edited in its row.
  String? _renaming;

  /// Pointers that went down on something in a tile that handles them
  /// itself (buttons, the name field), and the one on a layer's name.
  final Set<int> _claimed = {};
  int? _onName;
  Timer? _closeLater;

  final Map<String, GlobalKey> _tileKeys = {};
  final _dragLayer = OverlayPortalController();
  final _drag = ValueNotifier<_LayerDrag?>(null);
  EdgeDraggingAutoScroller? _scroller;
  bool _reopen = false;

  /// [LayerDock.pointer] for the dock; away while a layer is dragged, so
  /// that the rows keep still under it.
  final _pointer = ValueNotifier<Offset?>(null);

  EditorController get c => widget.controller;

  void _pointerMoved() =>
      _pointer.value = _drag.value == null ? widget.pointer?.value : null;

  @override
  void initState() {
    super.initState();
    widget.pointer?.addListener(_pointerMoved);
    _drag.addListener(_pointerMoved);
  }

  @override
  void didUpdateWidget(LayerDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pointer == widget.pointer) return;
    oldWidget.pointer?.removeListener(_pointerMoved);
    widget.pointer?.addListener(_pointerMoved);
  }

  @override
  void dispose() {
    widget.pointer?.removeListener(_pointerMoved);
    _closeLater?.cancel();
    _scroller?.stopAutoScroll();
    _drag.dispose();
    _pointer.dispose();
    super.dispose();
  }

  void open(String? id) => setState(() => openId = id);

  // ---------------------------------------------------------------------
  // Thumbnails

  Future<ui.Image?> _thumb(String key, img.Image src, int version) {
    final hit = _thumbs[key];
    if (hit != null && identical(hit.$1, src) && hit.$2 == version) {
      return hit.$3;
    }
    final f = _makeThumb(src);
    _thumbs[key] = (src, version, f);
    return f;
  }

  static Future<ui.Image?> _makeThumb(img.Image src) async {
    final small = src.width > 96 || src.height > 96
        ? img.copyResize(src, width: 96, height: 96, maintainAspect: true)
        : src;
    final rgba = small.convert(numChannels: 4);
    final bytes = rgba.getBytes(order: img.ChannelOrder.rgba);
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final desc = ui.ImageDescriptor.raw(
      buffer,
      width: rgba.width,
      height: rgba.height,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    final codec = await desc.instantiateCodec();
    final frame = await codec.getNextFrame();
    return frame.image;
  }

  /// Thumbnail box with the document's aspect ratio.
  Size get _thumbSize {
    final a = c.doc.width / math.max(1, c.doc.height);
    var w = 40.0, h = 40 / a;
    if (h > 60) {
      h = 60;
      w = 60 * a;
    }
    return Size(w.clamp(20, 40), h.clamp(22, 60));
  }

  // ---------------------------------------------------------------------
  // Structure

  List<(PhotoLayer, int)> _visible() {
    final out = <(PhotoLayer, int)>[];
    void add(PhotoLayer l, int depth) {
      out.add((l, depth));
      if (l.isGroup && (_expanded[l.id] ?? true)) {
        for (final ch in l.children!.reversed) {
          add(ch, depth + 1);
        }
      }
    }

    for (final l in c.doc.layers.reversed) {
      add(l, 0);
    }
    return out;
  }

  void _tapLayer(PhotoLayer l, {bool onName = false}) {
    _closeLater?.cancel();
    // Ctrl+click adds / removes a layer, Shift+click selects a range.
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed || keys.isMetaPressed) {
      c.toggleLayerSelected(l.id);
      return;
    }
    if (keys.isShiftPressed) {
      c.selectLayerRange(l.id, _order());
      return;
    }
    if (c.activeLayerId != l.id || c.selectedLayerIds.isNotEmpty) {
      c.setActiveLayer(l.id);
      open(l.id);
    } else {
      if (openId != l.id) {
        open(l.id);
      } else if (onName) {
        // the second tap of a double tap may follow
        _closeLater = Timer(_HoldDetector.doubleTap, () {
          if (mounted && openId == l.id) open(null);
        });
      } else {
        open(null);
      }
    }
  }

  /// Layer ids in the order the dock shows them (top first).
  List<String> _order() => [for (final (l, _) in _visible()) l.id];

  /// Hold (long press): add the layer to the selection.
  void _holdLayer(PhotoLayer l) {
    HapticFeedback.selectionClick();
    c.toggleLayerSelected(l.id);
  }

  void _rename(PhotoLayer l) {
    _closeLater?.cancel();
    setState(() {
      openId = l.id; // the row is wide enough only when it is open
      _renaming = l.id;
    });
  }

  void _renamed(PhotoLayer l, String? name) {
    if (name != null) c.renameLayer(l.id, name);
    if (mounted && _renaming == l.id) setState(() => _renaming = null);
  }

  /// Hold even longer: menu "select layer" / "select all layers up to".
  Future<void> _holdMenu(PhotoLayer l, Offset global) async {
    final v = await showGlassMenu<String>(context, global, [
      GlassMenuItem.header(l.name),
      const GlassMenuItem(
        value: 'add',
        label: 'Select layer',
        icon: AppIcons.layerSelect,
      ),
      const GlassMenuItem(
        value: 'range',
        label: 'Select all layers up to this',
        icon: AppIcons.layerSelectRange,
      ),
      const GlassMenuItem(
        value: 'only',
        label: 'Select only this layer',
        icon: AppIcons.layerSelectOnly,
      ),
    ]);
    switch (v) {
      case 'add':
        if (!c.isLayerSelected(l.id)) c.toggleLayerSelected(l.id);
      case 'range':
        c.selectLayerRange(l.id, _order());
      case 'only':
        c.setActiveLayer(l.id);
    }
  }

  // ---------------------------------------------------------------------
  // Tiles

  Widget _thumbBox(BuildContext context, PhotoLayer l, {bool active = false}) {
    final p = GlassScope.paletteOf(context);
    final s = _thumbSize;
    Widget inner;
    if (l.isGroup || l.isAdjustment) {
      inner = ColoredBox(
        color: p.accent.withValues(alpha: 0.18),
        child: Center(
          child: Icon(
            l.isGroup
                ? ((_expanded[l.id] ?? true)
                      ? AppIcons.groupOpen
                      : AppIcons.group)
                : AppIcons.adjustment,
            size: 20,
            color: l.visible ? p.text : p.textMuted,
          ),
        ),
      );
    } else {
      inner = FutureBuilder<ui.Image?>(
        future: _thumb(l.id, l.image, l.version),
        builder: (context, snap) =>
            CustomPaint(painter: ThumbPainter(snap.data, l.visible)),
      );
    }
    return Container(
      width: s.width,
      height: s.height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(9),
        border: Border.all(
          color: active ? p.accent : p.glassBorder,
          width: active ? 2 : 1,
        ),
        boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 4)],
      ),
      // the preview itself is rounded too
      child: ClipRRect(borderRadius: BorderRadius.circular(8), child: inner),
    );
  }

  Widget _maskBox(BuildContext context, PhotoLayer l) {
    final p = GlassScope.paletteOf(context);
    final s = _thumbSize;
    final editing = c.editTarget == EditTarget.mask && c.activeLayerId == l.id;
    return Tooltip(
      message: editing ? 'Painting on the mask' : 'Layer mask',
      child: Container(
        width: s.width,
        height: s.height,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
            color: editing ? p.accent : p.glassBorder,
            width: editing ? 2 : 1,
          ),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Opacity(
            opacity: l.maskEnabled ? 1 : 0.4,
            child: FutureBuilder<ui.Image?>(
              future: _thumb('${l.id}.mask', l.mask!, l.version),
              builder: (context, snap) =>
                  CustomPaint(painter: ThumbPainter(snap.data, true)),
            ),
          ),
        ),
      ),
    );
  }

  Widget _tile(BuildContext context, PhotoLayer l, double t) {
    final p = GlassScope.paletteOf(context);
    final active = c.isLayerSelected(l.id);
    final s = _thumbSize;
    final w = LayerDock.base + widget.grow * t;
    final isOpen = l.id == openId;
    final renaming = isOpen && _renaming == l.id;
    final h = isOpen ? math.max(s.height + 8, 48.0) : s.height + 8;
    final showName = w >= 120;
    final showMask = l.mask != null && w >= 100;
    final showEye = w >= 170;
    final clipBase = c.isClipBase(l);
    final thumb = Stack(
      clipBehavior: Clip.none,
      children: [
        _thumbBox(context, l, active: active),
        if (l.clippedToPrevious)
          Positioned(
            left: -7,
            bottom: -5,
            child: Icon(
              AppIcons.clip,
              size: 14,
              color: c.clipBaseOf(l) != null ? p.accent : p.textMuted,
            ),
          ),
        if (!l.visible && !showEye)
          Positioned(
            right: 1,
            top: 1,
            child: Icon(AppIcons.eyeOff, size: 11, color: p.textMuted),
          ),
      ],
    );
    final nameStyle = TextStyle(
      fontSize: 13,
      fontWeight: active ? FontWeight.w700 : FontWeight.w600,
      color: l.visible ? p.text : p.textMuted,
      decoration: clipBase ? TextDecoration.underline : null,
    );
    final row = Row(
      mainAxisSize: MainAxisSize.max,
      children: [
        if (showEye)
          isOpen
              ? _rowButton(_eyeAction(l))
              : _miniIcon(
                  context,
                  l.visible ? AppIcons.eye : AppIcons.eyeOff,
                  l.visible ? 'Hide layer' : 'Show layer',
                  () => _toggleVisible(l),
                ),
        if (showEye && l.isGroup)
          _miniIcon(
            context,
            (_expanded[l.id] ?? true) ? AppIcons.up : AppIcons.down,
            (_expanded[l.id] ?? true) ? 'Collapse group' : 'Expand group',
            () => setState(() => _expanded[l.id] = !(_expanded[l.id] ?? true)),
          ),
        if (isOpen && !renaming)
          for (final a in _actions(l).take(_rowRoom(l, w))) _rowButton(a),
        const SizedBox(width: 6),
        Expanded(
          child: !showName
              ? const SizedBox.shrink()
              : renaming
              ? _claim(
                  _NameField(
                    key: const ValueKey('layerNameField'),
                    name: l.name,
                    style: nameStyle,
                    onDone: (name) => _renamed(l, name),
                  ),
                )
              : Opacity(
                  opacity: ((w - 120) / 40).clamp(0.0, 1.0),
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: (e) => _onName = e.pointer,
                    child: SizedBox(
                      height: double.infinity,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: Text(
                          l.name,
                          key: ValueKey('layerName.${l.id}'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.right,
                          style: nameStyle,
                        ),
                      ),
                    ),
                  ),
                ),
        ),
        if (showMask) ...[const SizedBox(width: 6), _maskBox(context, l)],
        const SizedBox(width: 4),
        thumb,
      ],
    );
    final bg = Color.lerp(
      Colors.transparent,
      active
          ? Color.alphaBlend(
              p.accent.withValues(alpha: 0.18),
              p.solidFill,
            ).withValues(alpha: 0.6)
          : p.solidFill.withValues(alpha: 0.6),
      (t * 2).clamp(0.0, 1.0),
    )!;
    final tile = Semantics(
      button: true,
      selected: active,
      label: 'Layer ${l.name}',
      child: _HoldDetector(
        key: ValueKey('layerTile.${l.id}'),
        claimed: _claimed.remove,
        onTap: (pointer) => _tapLayer(l, onName: pointer == _onName),
        onDoubleTap: (pointer) {
          if (pointer != _onName &&
              l.kind == LayerKind.text &&
              widget.onEditTextLayer != null) {
            widget.onEditTextLayer!(l);
          } else {
            _rename(l);
          }
        },
        onHold: () => _holdLayer(l),
        onLongHold: (at) => _holdMenu(l, at),
        onDragStart: (at) => _dragStart(l, at),
        onDragUpdate: _dragMove,
        onDragEnd: _dragEnd,
        child: Container(
          width: w,
          height: h,
          padding: const EdgeInsets.fromLTRB(2, 4, 4, 4),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: Color.lerp(
                Colors.transparent,
                active ? p.highlightBorder : p.glassBorder,
                (t * 2).clamp(0.0, 1.0),
              )!,
            ),
          ),
          child: ClipRect(
            child: w < 100
                ? Align(alignment: Alignment.centerRight, child: thumb)
                : GlassSurface(fill: bg, child: row),
          ),
        ),
      ),
    );
    // the open tile and its controls form one tap region: a tap anywhere
    // else closes the controls
    final placed = KeyedSubtree(
      key: _tileKeys.putIfAbsent(l.id, GlobalKey.new),
      child: ValueListenableBuilder(
        valueListenable: _drag,
        child: tile,
        builder: (context, drag, child) => Opacity(
          opacity: drag != null && drag.ids.contains(l.id) ? 0.35 : 1,
          child: child,
        ),
      ),
    );
    return TapRegion(groupId: _openGroup, enabled: isOpen, child: placed);
  }

  static const _openGroup = 'layerDock.open';

  void _tapOutside(PointerDownEvent _) {
    // a dialog / dropdown opened from the controls is not "outside"
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    if (openId != null) open(null);
  }

  Widget _miniIcon(
    BuildContext context,
    IconData icon,
    String tip,
    VoidCallback onTap,
  ) {
    final p = GlassScope.paletteOf(context);
    return _claim(
      Tooltip(
        message: tip,
        child: InkResponse(
          radius: 16,
          canRequestFocus: false,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(5),
            child: Icon(icon, size: 17, color: p.text),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------
  // Commands of the open layer: in its row, the rest in the controls

  /// A touch on [child] is not a tap on the layer.
  Widget _claim(Widget child) =>
      Listener(onPointerDown: (e) => _claimed.add(e.pointer), child: child);

  static const _rowStep = 40.0;

  /// Space the name keeps next to the commands.
  static const _nameRoom = 88.0;

  /// How many commands fit in the row of the open layer [l] at [width].
  int _rowRoom(PhotoLayer l, double width) {
    final s = _thumbSize;
    final taken =
        2 + // border
        6 + // padding
        _rowStep + // eye
        (l.isGroup ? 27 : 0) +
        6 +
        _nameRoom +
        (l.mask != null ? s.width + 6 : 0) +
        4 +
        s.width;
    return math.max(0, ((width - taken) / _rowStep).floor());
  }

  Widget _button(_LayerAction a) => GlassButton(
    icon: a.icon,
    tooltip: a.tip,
    small: true,
    flat: !a.danger,
    danger: a.danger,
    active: a.active,
    onPressed: a.onPressed,
  );

  Widget _rowButton(_LayerAction a) => _claim(
    SizedBox(
      width: _rowStep,
      child: OverflowBox(
        minWidth: 0,
        maxWidth: 48,
        minHeight: 0,
        maxHeight: 48,
        child: _button(a),
      ),
    ),
  );

  void _toggleVisible(PhotoLayer l) {
    l.visible = !l.visible;
    c.notifyLayerPropertyChanged();
  }

  _LayerAction _eyeAction(PhotoLayer l) => _LayerAction(
    l.visible ? AppIcons.eye : AppIcons.eyeOff,
    l.visible ? 'Hide layer' : 'Show layer',
    () => _toggleVisible(l),
  );

  /// Commands of [l], the most used first: those that do not fit in the
  /// row are taken from the end.
  List<_LayerAction> _actions(PhotoLayer l) {
    final many = c.selectedIds.length;
    final maskEditing =
        c.editTarget == EditTarget.mask && c.activeLayerId == l.id;
    return [
      _LayerAction(
        l.locked ? AppIcons.lock : AppIcons.unlock,
        l.locked ? 'Unlock layer' : 'Lock layer',
        () {
          l.locked = !l.locked;
          c.notifyLayerPropertyChanged();
        },
        active: l.locked,
      ),
      _LayerAction(
        AppIcons.clip,
        l.clippedToPrevious
            ? 'Release clipping mask'
            : 'Clipping mask: show only inside the layer / group below',
        c.canClip(l) ? () => c.setLayerClipped(l, !l.clippedToPrevious) : null,
        active: l.clippedToPrevious,
      ),
      _LayerAction(
        AppIcons.duplicate,
        many > 1 ? 'Duplicate $many layers' : 'Duplicate layer',
        c.duplicateSelectedLayers,
      ),
      _LayerAction(
        AppIcons.trash,
        many > 1 ? 'Delete $many layers' : 'Delete layer',
        c.canDeleteSelected
            ? () {
                c.deleteSelectedLayers();
                open(null);
              }
            : null,
        danger: true,
      ),
      if (many > 1)
        _LayerAction(AppIcons.groupAdd, 'Group $many layers', () {
          c.groupSelectedLayers();
          open(null);
        }),
      _LayerAction(
        AppIcons.mergeDown,
        'Merge down',
        c.canMergeActiveDown ? c.mergeActiveDown : null,
      ),
      if (l.mask == null)
        _LayerAction(
          AppIcons.maskAdd,
          'Add mask (from the selection if there is one)',
          () => c.addLayerMask(l, fromSelection: c.hasSelection),
        )
      else ...[
        _LayerAction(
          maskEditing ? AppIcons.check : AppIcons.maskPaint,
          maskEditing
              ? 'Done painting the mask'
              : 'Paint on the mask (brush hides, eraser shows)',
          () => maskEditing
              ? c.setEditTarget(EditTarget.pixels)
              : c.editMaskOf(l),
          active: maskEditing,
        ),
        _LayerAction(
          l.maskEnabled ? AppIcons.eye : AppIcons.eyeOff,
          l.maskEnabled ? 'Disable mask' : 'Enable mask',
          () => c.setMaskEnabled(l, !l.maskEnabled),
        ),
        _LayerAction(
          l.maskLinked ? AppIcons.link : AppIcons.linkOff,
          l.maskLinked
              ? 'Unlink mask (move and transform it separately)'
              : 'Link mask (moves and transforms with the image)',
          () => c.setMaskLinked(l, !l.maskLinked),
          active: l.maskLinked,
        ),
        _LayerAction(
          AppIcons.maskInvert,
          'Invert mask',
          () => c.invertLayerMask(l),
        ),
        _LayerAction(
          AppIcons.maskRemove,
          'Remove mask',
          () => c.removeLayerMask(l),
        ),
      ],
      if (l.isGroup) ...[
        _LayerAction(AppIcons.ungroup, 'Ungroup', c.ungroupActive),
        _LayerAction(
          AppIcons.rasterizeGroup,
          'Rasterize group',
          c.rasterizeActiveGroup,
        ),
      ],
      if (l.kind == LayerKind.text) ...[
        if (widget.onEditTextLayer != null)
          _LayerAction(
            AppIcons.editText,
            'Edit text',
            () => widget.onEditTextLayer!(l),
          ),
        _LayerAction(
          AppIcons.rasterize,
          'Rasterize text',
          () => c.rasterizeTextLayer(l),
        ),
      ],
      _LayerAction(AppIcons.layerUp, 'Move up', () => c.moveActiveLayer(1)),
      _LayerAction(
        AppIcons.layerDown,
        'Move down',
        () => c.moveActiveLayer(-1),
      ),
    ];
  }

  Widget _controls(BuildContext context, PhotoLayer l) {
    final p = GlassScope.paletteOf(context);
    void changed() => c.notifyLayerPropertyChanged();
    final rest = _actions(l)
        .skip(_rowRoom(l, LayerDock.base + widget.grow))
        .toList();
    final fxOn = !l.effects.isEmpty;
    final many = c.selectedIds.length;
    return TapRegion(
      groupId: _openGroup,
      onTapOutside: _tapOutside,
      child: GlassCard(
        key: const ValueKey('layerControls'),
        radius: 18,
        clear: true,
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (many > 1)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '$many layers selected',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: p.accent,
                  ),
                ),
              ),
            LabeledSlider(
              label: 'Opacity',
              stacked: true,
              editable: true,
              value: l.opacity * 100,
              min: 0,
              max: 100,
              format: (v) => '${v.round()}%',
              onChanged: (v) {
                l.opacity = v / 100;
                changed();
              },
            ),
            if (!l.isGroup)
              BlendDropdown(
                value: l.blend,
                onChanged: (m) {
                  l.blend = m;
                  changed();
                },
              )
            else
              GroupBlendDropdown(
                passThrough: l.passThrough,
                value: l.blend,
                onChanged: (pass, m) {
                  l.passThrough = pass;
                  l.blend = m;
                  changed();
                },
              ),
            if (rest.isNotEmpty) ...[
              const SizedBox(height: 4),
              Wrap(
                key: const ValueKey('layerActionsRest'),
                children: [for (final a in rest) _button(a)],
              ),
            ],
            if (l.mask != null)
              LabeledSlider(
                label: 'Mask density',
                stacked: true,
                editable: true,
                value: l.maskDensity * 100,
                min: 0,
                max: 100,
                format: (v) => '${v.round()}%',
                onChanged: (v) => c.setMaskDensity(l, v / 100),
              ),
            if (l.isAdjustment) ...[
              const SizedBox(height: 6),
              GlassButton(
                icon: AppIcons.adjustment,
                tooltip: 'Edit the colour correction',
                label: 'Adjustment…',
                expand: true,
                small: true,
                onPressed: () => _openSettings(
                  () => showAdjustmentDialog(this.context, c, l),
                ),
              ),
            ],
            if (l.hasPixels) ...[
              const SizedBox(height: 6),
              GlassButton(
                key: const ValueKey('layerStyleButton'),
                icon: AppIcons.layerStyle,
                tooltip: 'Layer style: stroke, shadow, glow, bevel…',
                label: fxOn ? 'Layer style · on' : 'Layer style',
                expand: true,
                small: true,
                // not `active`: that one grows past the edges of the card
                primary: fxOn,
                onPressed: () => _openSettings(
                  () => showLayerStyleDialog(this.context, c, l),
                ),
              ),
            ],
            if (l.kind == LayerKind.text && l.text != null) ...[
              const SizedBox(height: 6),
              ColorField(
                label: 'Text colour',
                argb: l.text!.argb,
                onChanged: (argb) => c.updateTextLayerColor(l, argb),
              ),
            ],
            if (c.clipBaseOf(l) case final base?)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'Clipped to ${base.name}',
                  style: TextStyle(fontSize: 11, color: p.textMuted),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// The controls step aside while a settings dialog is open, so that they
  /// do not cover the picture behind it.
  Future<void> _openSettings(Future<void> Function() show) async {
    final id = openId;
    open(null);
    await show();
    if (mounted && openId == null) open(id);
  }

  // ---------------------------------------------------------------------
  // Dragging a layer up or down the stack

  Rect? _tileRect(String id) {
    final box = _tileKeys[id]?.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  void _dragStart(PhotoLayer l, Offset at) {
    // a selected layer takes the other selected ones along
    final ids = c.isLayerSelected(l.id) ? c.selectedIds : {l.id};
    final taken = {
      for (final x in c.doc.allLayers)
        if (ids.contains(x.id)) ...x.selfAndDescendants.map((d) => d.id),
    };
    _closeLater?.cancel();
    _reopen = openId == l.id;
    setState(() {
      openId = null;
      _renaming = null;
    });
    final tile = _tileKeys[l.id]?.currentContext;
    final scrollable = tile == null ? null : Scrollable.maybeOf(tile);
    _scroller = scrollable == null
        ? null
        : EdgeDraggingAutoScroller(
            scrollable,
            velocityScalar: 20,
            onScrollViewScrolled: () {
              final d = _drag.value;
              if (d != null) _dragMove(d.at);
            },
          );
    HapticFeedback.selectionClick();
    _drag.value = _LayerDrag(l, ids, taken, at, null);
    _dragLayer.show();
    _dragMove(at);
  }

  void _dragMove(Offset at) {
    final d = _drag.value;
    if (d == null) return;
    final target = _targetAt(at.dy, d.taken);
    if (target != null && target != d.target) HapticFeedback.selectionClick();
    _drag.value = _LayerDrag(d.layer, d.ids, d.taken, at, target);
    _scroller?.startAutoScrollIfNecessary(
      Rect.fromCenter(center: at, width: 1, height: 60),
    );
  }

  void _dragEnd(bool drop) {
    if (!mounted) return;
    final d = _drag.value;
    _scroller?.stopAutoScroll();
    _scroller = null;
    _drag.value = null;
    if (_dragLayer.isShowing) _dragLayer.hide();
    if (d == null) return;
    final t = d.target;
    if (drop && t != null) c.moveLayers(d.ids, t.place, t.anchor);
    if (_reopen) open(d.layer.id);
  }

  /// Where a layer dropped at [y] goes: the upper half of a row means above
  /// it, the lower half below it, so the place is always in the group of
  /// the row the finger is on. Below the title of an open group, or on the
  /// middle of a closed one, means into the group.
  _DropTarget? _targetAt(double y, Set<String> taken) {
    final rows = [
      for (final (l, _) in _visible())
        if (!taken.contains(l.id))
          if (_tileRect(l.id) case final rect?) (l, rect),
    ];
    if (rows.isEmpty) return null;
    if (y < rows.first.$2.top) return const _DropTarget(LayerPlace.above, null);
    if (y > rows.last.$2.bottom) {
      return const _DropTarget(LayerPlace.below, null);
    }
    double gap(Rect r) => y < r.top
        ? r.top - y
        : y > r.bottom
        ? y - r.bottom
        : 0;
    final (l, rect) = rows.reduce((a, b) => gap(a.$2) <= gap(b.$2) ? a : b);
    final f = (y - rect.top) / rect.height;
    final place = !l.isGroup
        ? (f < 0.5 ? LayerPlace.above : LayerPlace.below)
        : (_expanded[l.id] ?? true)
        ? (f < 0.5 ? LayerPlace.above : LayerPlace.into)
        : f < 0.3
        ? LayerPlace.above
        : f > 0.7
        ? LayerPlace.below
        : LayerPlace.into;
    return _DropTarget(place, l.id);
  }

  /// The line where the layer will go (a frame: into this group).
  Widget? _dropMark(GlassPalette p, _LayerDrag d, Offset Function(Offset) at) {
    final t = d.target;
    if (t == null) return null;
    var id = t.anchor;
    if (id == null) {
      final free = _order().where((x) => !d.taken.contains(x));
      if (free.isEmpty) return null;
      id = t.place == LayerPlace.above ? free.first : free.last;
    }
    final rect = _tileRect(id);
    if (rect == null) return null;
    final right = at(rect.centerRight).dx;
    if (t.place == LayerPlace.into) {
      final top = at(rect.topLeft);
      return Positioned.fromRect(
        rect: (top & rect.size).inflate(2),
        child: DecoratedBox(
          key: const ValueKey('layerDropGroup'),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: p.accent, width: 2.5),
          ),
        ),
      );
    }
    final y =
        at(t.place == LayerPlace.above ? rect.topLeft : rect.bottomLeft).dy +
        (t.place == LayerPlace.above ? -2 : 2);
    return Positioned(
      left: right - LayerDock.base - 6,
      width: LayerDock.base + 12,
      top: y - 2,
      height: 4,
      child: DecoratedBox(
        key: const ValueKey('layerDropLine'),
        decoration: BoxDecoration(
          color: p.accent,
          borderRadius: BorderRadius.circular(2),
          boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 4)],
        ),
      ),
    );
  }

  Widget _dragOverlay(BuildContext overlay) {
    final box = Overlay.of(context).context.findRenderObject();
    Offset at(Offset global) =>
        box is RenderBox ? box.globalToLocal(global) : global;
    return IgnorePointer(
      child: ExcludeSemantics(
        child: ValueListenableBuilder(
          valueListenable: _drag,
          builder: (_, d, _) {
            if (d == null) return const SizedBox.shrink();
            final p = GlassScope.paletteOf(context);
            final rect = _tileRect(d.layer.id);
            final right = rect == null ? at(d.at).dx : at(rect.topRight).dx;
            final h = _thumbSize.height + 16;
            final mark = _dropMark(p, d, at);
            return Stack(
              children: [
                ?mark,
                // beside the column: the place for the layer stays visible
                Positioned(
                  left: right - LayerDock.base - 14 - 190,
                  width: 190,
                  top: at(d.at).dy - h / 2,
                  height: h,
                  child: Material(
                    type: MaterialType.transparency,
                    child: GlassCard(
                      key: const ValueKey('layerDragged'),
                      radius: 16,
                      padding: const EdgeInsets.fromLTRB(12, 0, 7, 0),
                      child: SizedBox(
                        height: h,
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                d.ids.length > 1
                                    ? '${d.ids.length} layers'
                                    : d.layer.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.right,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: p.text,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            _thumbBox(context, d.layer, active: true),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------

  Widget _addOption(
    IconData icon,
    String tip,
    String? label,
    VoidCallback onPressed,
  ) => GlassButton(
    icon: icon,
    tooltip: tip,
    label: widget.showLabels ? label : null,
    small: true,
    flat: true,
    onPressed: onPressed,
  );

  Future<void> _moreMenu(BuildContext context) async {
    final box = context.findRenderObject() as RenderBox?;
    final at = box == null
        ? Offset.zero
        : box.localToGlobal(Offset(-220, box.size.height));
    final v = await showGlassMenu<String>(context, at, [
      GlassMenuItem(
        value: 'groupActive',
        label: 'Group the active layer',
        icon: AppIcons.groupAdd,
        enabled: c.activeLayer != null,
      ),
      GlassMenuItem(
        value: 'merge',
        label: 'Merge down',
        icon: AppIcons.mergeDown,
        enabled: c.canMergeActiveDown,
      ),
      GlassMenuItem(
        value: 'flatten',
        label: 'Flatten all layers',
        icon: AppIcons.flatten,
        enabled: c.doc.allLayers.length > 1,
      ),
      const GlassMenuItem(
        value: 'import',
        label: 'Import image as layer',
        icon: AppIcons.importImage,
      ),
      const GlassMenuItem(
        value: 'paste',
        label: 'Paste image as layer',
        icon: AppIcons.paste,
      ),
    ]);
    switch (v) {
      case 'groupActive':
        c.groupSelectedLayers();
      case 'merge':
        c.mergeActiveDown();
      case 'flatten':
        c.flattenAll();
      case 'import':
        await c.importFromGallery();
      case 'paste':
        await c.pasteImageFromClipboard();
    }
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visible();
    _tileKeys.removeWhere((id, _) => c.doc.layerById(id) == null);
    if (openId != null && c.doc.layerById(openId!) == null) openId = null;
    final openLayer = openId == null ? null : c.doc.layerById(openId!);
    final dock = StretchDock(
      side: DockSide.right,
      pointer: _pointer,
      base: LayerDock.base,
      grow: widget.grow,
      endPadding: openLayer == null ? 14 : widget.endPadding,
      spacing: 4,
      header: [
        StretchDockItem(
          id: 'addLayer',
          stretch: false,
          builder: (context, t) => _AddLayerButton(
            onPinned: widget.onAddPinned,
            options: [
              _addOption(
                AppIcons.layerAdd,
                'New layer',
                'Layer',
                c.addBlankLayer,
              ),
              _addOption(AppIcons.groupAdd, 'New group', 'Group', c.addGroup),
              _addOption(
                AppIcons.adjustment,
                'New adjustment layer (colour correction of everything below)',
                'Adjustment',
                c.addAdjustmentLayer,
              ),
              Builder(
                builder: (bctx) => _addOption(
                  AppIcons.more,
                  'More layer commands',
                  null,
                  () => _moreMenu(bctx),
                ),
              ),
            ],
          ),
        ),
      ],
      groups: [
        [
          for (final (l, depth) in visible)
            StretchDockItem(
              id: 'layer.${l.id}',
              open: l.id == openId,
              inset: 10.0 * depth + (l.clippedToPrevious ? 8 : 0),
              builder: (context, t) => _tile(context, l, t),
            ),
        ],
      ],
      overhang: openLayer == null ? null : _controls(context, openLayer),
      overhangOf: openLayer == null ? null : 'layer.${openLayer.id}',
    );
    // the dock disappears while opacity or mask density is dragged
    return OverlayPortal(
      controller: _dragLayer,
      overlayChildBuilder: _dragOverlay,
      child: SoloHost(onChanged: c.setLiveEdit, child: dock),
    );
  }
}

/// One command of a layer, shown in its row or below it.
class _LayerAction {
  const _LayerAction(
    this.icon,
    this.tip,
    this.onPressed, {
    this.active = false,
    this.danger = false,
  });

  final IconData icon;
  final String tip;
  final VoidCallback? onPressed;
  final bool active;
  final bool danger;
}

/// Where a dragged layer would be dropped; no [anchor] = the very top or
/// bottom of the stack.
@immutable
class _DropTarget {
  const _DropTarget(this.place, this.anchor);

  final LayerPlace place;
  final String? anchor;

  @override
  bool operator ==(Object other) =>
      other is _DropTarget && other.place == place && other.anchor == anchor;

  @override
  int get hashCode => Object.hash(place, anchor);
}

/// A layer (with [ids], all that move along) held at [at] (global).
/// [taken] also has the layers inside the moved groups.
class _LayerDrag {
  const _LayerDrag(this.layer, this.ids, this.taken, this.at, this.target);

  final PhotoLayer layer;
  final Set<String> ids;
  final Set<String> taken;
  final Offset at;
  final _DropTarget? target;
}

/// The layer's name as a text field: Enter or a tap elsewhere applies it,
/// Esc leaves the old name ([onDone] gets null).
class _NameField extends StatefulWidget {
  const _NameField({
    super.key,
    required this.name,
    required this.style,
    required this.onDone,
  });

  final String name;
  final TextStyle style;
  final ValueChanged<String?> onDone;

  @override
  State<_NameField> createState() => _NameFieldState();
}

class _NameFieldState extends State<_NameField> {
  late final _text = TextEditingController(
    text: widget.name,
  )..selection = TextSelection(baseOffset: 0, extentOffset: widget.name.length);
  bool _done = false;

  void _finish([String? name]) {
    if (_done) return;
    _done = true;
    widget.onDone(name);
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    return Center(
      child: Container(
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: p.glassFill,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: p.accent),
        ),
        child: CallbackShortcuts(
          bindings: {const SingleActivator(LogicalKeyboardKey.escape): _finish},
          child: TextField(
            controller: _text,
            autofocus: true,
            style: widget.style,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration.collapsed(hintText: 'Name'),
            onSubmitted: _finish,
            onTapOutside: (_) => _finish(_text.text),
          ),
        ),
      ),
    );
  }
}

/// One button for everything that adds layers: [options] slide out to its
/// left while the pointer is on it; a tap pins them open, another tap puts
/// them away.
class _AddLayerButton extends StatefulWidget {
  const _AddLayerButton({required this.options, this.onPinned});

  final List<Widget> options;
  final ValueChanged<bool>? onPinned;

  @override
  State<_AddLayerButton> createState() => _AddLayerButtonState();
}

class _AddLayerButtonState extends State<_AddLayerButton> {
  bool _hover = false;
  bool _pinned = false;
  Timer? _leave;

  @override
  void dispose() {
    _leave?.cancel();
    super.dispose();
  }

  void _setHover(bool on) {
    _leave?.cancel();
    if (on) {
      if (!_hover) setState(() => _hover = true);
      return;
    }
    // a short slip off the options does not close them
    _leave = Timer(const Duration(milliseconds: 250), () {
      if (mounted) setState(() => _hover = false);
    });
  }

  void _toggle() {
    _leave?.cancel();
    setState(() {
      _pinned = !_pinned;
      if (!_pinned) _hover = false;
    });
    widget.onPinned?.call(_pinned);
  }

  @override
  Widget build(BuildContext context) {
    final open = _hover || _pinned;
    return MouseRegion(
      onEnter: (_) => _setHover(true),
      onExit: (_) => _setHover(false),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: open ? 1 : 0),
              duration: Motion.quick,
              curve: Curves.easeOut,
              builder: (context, t, child) => t == 0
                  ? const SizedBox.shrink()
                  : ClipRect(
                      // fully open: shadows and grown buttons stay whole
                      clipBehavior: t < 1 ? Clip.hardEdge : Clip.none,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        widthFactor: t,
                        child: Opacity(opacity: t, child: child),
                      ),
                    ),
              child: Padding(
                padding: const EdgeInsets.only(right: 6),
                child: GlassCard(
                  key: const ValueKey('addLayerOptions'),
                  clear: true,
                  radius: 26,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: widget.options,
                  ),
                ),
              ),
            ),
          ),
          GlassButton(
            key: const ValueKey('addLayerButton'),
            icon: AppIcons.plus,
            tooltip: _pinned ? 'Hide the options' : 'Add a layer or group',
            small: true,
            active: _pinned,
            onPressed: _toggle,
          ),
        ],
      ),
    );
  }
}

/// Checkerboard + image, scaled to fill.
class ThumbPainter extends CustomPainter {
  ThumbPainter(this.image, this.visible);
  final ui.Image? image;
  final bool visible;

  @override
  void paint(Canvas canvas, Size size) {
    const cell = 6.0;
    final light = Paint()..color = const Color(0xFFB8BDC4);
    final dark = Paint()..color = const Color(0xFF8E939B);
    for (var y = 0; y < size.height / cell; y++) {
      for (var x = 0; x < size.width / cell; x++) {
        canvas.drawRect(
          Rect.fromLTWH(x * cell, y * cell, cell, cell),
          (x + y).isEven ? light : dark,
        );
      }
    }
    final im = image;
    if (im != null) {
      canvas.drawImageRect(
        im,
        Rect.fromLTWH(0, 0, im.width.toDouble(), im.height.toDouble()),
        Offset.zero & size,
        Paint()..filterQuality = FilterQuality.low,
      );
    }
    if (!visible) {
      canvas.drawRect(
        Offset.zero & size,
        Paint()..color = const Color(0x88000000),
      );
    }
  }

  @override
  bool shouldRepaint(ThumbPainter old) =>
      old.image != image || old.visible != visible;
}

/// Tap, double tap, hold (~0.45 s), long hold (~1.1 s) and drag on one
/// widget. A finger or pen drags after the hold (moving earlier scrolls the
/// list), a mouse at once. Both holds act on release, so that the layer can
/// still be dragged after any pause.
class _HoldDetector extends StatefulWidget {
  const _HoldDetector({
    super.key,
    required this.child,
    required this.claimed,
    required this.onTap,
    required this.onDoubleTap,
    required this.onHold,
    required this.onLongHold,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
  });

  final Widget child;

  /// Did something inside take this pointer for itself?
  final bool Function(int pointer) claimed;

  /// Get the pointer that went down last.
  final ValueChanged<int> onTap;
  final ValueChanged<int> onDoubleTap;
  final VoidCallback onHold;
  final void Function(Offset global) onLongHold;
  final ValueChanged<Offset> onDragStart;
  final ValueChanged<Offset> onDragUpdate;

  /// False: the drag was interrupted, nothing is dropped.
  final ValueChanged<bool> onDragEnd;

  static const hold = Duration(milliseconds: 450);
  static const longHold = Duration(milliseconds: 1100);
  static const doubleTap = Duration(milliseconds: 300);

  @override
  State<_HoldDetector> createState() => _HoldDetectorState();
}

class _HoldDetectorState extends State<_HoldDetector> {
  Timer? _long;
  int? _pointer;
  Offset _down = Offset.zero;
  bool _tap = false, _longHeld = false, _dragging = false;
  Duration? _lastTap;

  late final _press = LongPressGestureRecognizer(duration: _HoldDetector.hold)
    ..onLongPressStart = _held
    ..onLongPressMoveUpdate = _heldMove
    ..onLongPressEnd = _heldEnd
    ..onLongPressCancel = _cancel;

  late final _mouse =
      VerticalDragGestureRecognizer(
          supportedDevices: const {PointerDeviceKind.mouse},
        )
        ..onStart = ((_) => _start(_down))
        ..onUpdate = ((d) => widget.onDragUpdate(d.globalPosition))
        ..onEnd = ((_) => _end(true))
        ..onCancel = (() => _end(false));

  /// Frame clock (follows the test clock too, unlike DateTime.now).
  Duration get _now => SchedulerBinding.instance.currentSystemFrameTimeStamp;

  void _held(LongPressStartDetails d) {
    _tap = false;
    _longHeld = false;
    HapticFeedback.selectionClick();
    _long = Timer(_HoldDetector.longHold - _HoldDetector.hold, () {
      _longHeld = true;
      HapticFeedback.mediumImpact();
    });
  }

  void _heldMove(LongPressMoveUpdateDetails d) {
    if (_dragging) {
      widget.onDragUpdate(d.globalPosition);
    } else if (d.offsetFromOrigin.distance > 6) {
      _start(d.globalPosition);
    }
  }

  void _heldEnd(LongPressEndDetails d) {
    _long?.cancel();
    if (_dragging) {
      _end(true);
    } else if (_longHeld) {
      widget.onLongHold(d.globalPosition);
    } else {
      widget.onHold();
    }
  }

  void _cancel() {
    _long?.cancel();
    _end(false);
  }

  void _start(Offset at) {
    _long?.cancel();
    _tap = false;
    _dragging = true;
    widget.onDragStart(at);
  }

  void _end(bool drop) {
    if (!_dragging) return;
    _dragging = false;
    widget.onDragEnd(drop);
  }

  @override
  void dispose() {
    _long?.cancel();
    if (_dragging) {
      final end = widget.onDragEnd;
      SchedulerBinding.instance.addPostFrameCallback((_) => end(false));
    }
    _press.dispose();
    _mouse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (e) {
        if (widget.claimed(e.pointer)) return;
        if (e.buttons & kSecondaryMouseButton != 0) return;
        _tap = _pointer == null; // a second finger is not a tap
        if (!_tap) return;
        _pointer = e.pointer;
        _down = e.position;
        _press.addPointer(e);
        _mouse.addPointer(e);
      },
      onPointerMove: (e) {
        if (e.pointer == _pointer && (e.position - _down).distance > 8) {
          _tap = false;
        }
      },
      onPointerCancel: (e) {
        if (e.pointer != _pointer) return;
        _pointer = null;
        _tap = false;
        _cancel();
      },
      onPointerUp: (e) {
        if (e.pointer != _pointer) return;
        _pointer = null;
        if (!_tap) return;
        final now = _now;
        final last = _lastTap;
        if (last != null && now - last < _HoldDetector.doubleTap) {
          _lastTap = null;
          widget.onDoubleTap(e.pointer);
        } else {
          _lastTap = now;
          widget.onTap(e.pointer);
        }
      },
      child: widget.child,
    );
  }
}
