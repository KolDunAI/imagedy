import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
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

/// Layers as a dock on the right edge (same behaviour as the tools dock):
/// every layer is a rounded thumbnail with the image's aspect ratio. The
/// pointer stretches the nearest thumbnails to the left, the stretched
/// tile shows the mask (if any) and the name. Tapping a layer makes it
/// active and opens it: its controls slide out below it, between its left
/// edge and the column of the other thumbnails (opacity, blend mode,
/// clipping mask, duplicate, delete, …, and Layer style at the bottom).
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

  EditorController get c => widget.controller;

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

  void _tapLayer(PhotoLayer l) {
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
      open(openId == l.id ? null : l.id);
    }
  }

  /// Layer ids in the order the dock shows them (top first).
  List<String> _order() => [for (final (l, _) in _visible()) l.id];

  /// Hold (long press): add the layer to the selection.
  void _holdLayer(PhotoLayer l) {
    HapticFeedback.selectionClick();
    c.toggleLayerSelected(l.id);
  }

  /// Hold even longer: menu "select layer" / "select all layers up to".
  Future<void> _holdMenu(PhotoLayer l, Offset global) async {
    // the menu replaces the plain hold
    c.toggleLayerSelected(l.id);
    HapticFeedback.mediumImpact();
    final v = await showGlassMenu<String>(context, global, [
      GlassMenuItem.header(l.name),
      const GlassMenuItem(
        value: 'add',
        label: 'Select layer',
        icon: Icons.add_task,
      ),
      const GlassMenuItem(
        value: 'range',
        label: 'Select all layers up to this',
        icon: Icons.playlist_add_check,
      ),
      const GlassMenuItem(
        value: 'only',
        label: 'Select only this layer',
        icon: Icons.check_box_outlined,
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
                ? ((_expanded[l.id] ?? true) ? Icons.folder_open : Icons.folder)
                : Icons.tune,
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
    final h = s.height + 8;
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
              Icons.subdirectory_arrow_right,
              size: 14,
              color: c.clipBaseOf(l) != null ? p.accent : p.textMuted,
            ),
          ),
        if (!l.visible && !showEye)
          Positioned(
            right: 1,
            top: 1,
            child: Icon(Icons.visibility_off, size: 11, color: p.textMuted),
          ),
      ],
    );
    final row = Row(
      mainAxisSize: MainAxisSize.max,
      children: [
        if (showEye)
          _miniIcon(
            context,
            l.visible ? Icons.visibility : Icons.visibility_off_outlined,
            l.visible ? 'Hide layer' : 'Show layer',
            () {
              l.visible = !l.visible;
              c.notifyLayerPropertyChanged();
            },
          ),
        if (showEye && l.isGroup)
          _miniIcon(
            context,
            (_expanded[l.id] ?? true) ? Icons.expand_less : Icons.expand_more,
            (_expanded[l.id] ?? true) ? 'Collapse group' : 'Expand group',
            () => setState(() => _expanded[l.id] = !(_expanded[l.id] ?? true)),
          ),
        const SizedBox(width: 6),
        Expanded(
          child: showName
              ? Opacity(
                  opacity: ((w - 120) / 40).clamp(0.0, 1.0),
                  child: Text(
                    l.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                      color: l.visible ? p.text : p.textMuted,
                      decoration: clipBase ? TextDecoration.underline : null,
                    ),
                  ),
                )
              : const SizedBox.shrink(),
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
        onTap: () => _tapLayer(l),
        onDoubleTap: () {
          if (l.kind == LayerKind.text && widget.onEditTextLayer != null) {
            widget.onEditTextLayer!(l);
          } else {
            _renameDialog(context, l);
          }
        },
        onHold: () => _holdLayer(l),
        onLongHold: (at) => _holdMenu(l, at),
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
                : row,
          ),
        ),
      ),
    );
    // the open tile and its controls form one tap region: a tap anywhere
    // else closes the controls
    return l.id == openId ? TapRegion(groupId: _openGroup, child: tile) : tile;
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
    return Tooltip(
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
    );
  }

  // ---------------------------------------------------------------------
  // Controls under the open layer

  Widget _button(
    IconData icon,
    String tip,
    VoidCallback? onPressed, {
    bool active = false,
    bool danger = false,
  }) => GlassButton(
    icon: icon,
    tooltip: tip,
    small: true,
    flat: !danger,
    danger: danger,
    active: active,
    onPressed: onPressed,
  );

  Widget _controls(BuildContext context, PhotoLayer l) {
    final p = GlassScope.paletteOf(context);
    void changed() => c.notifyLayerPropertyChanged();
    final maskEditing =
        c.editTarget == EditTarget.mask && c.activeLayerId == l.id;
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
            const SizedBox(height: 4),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              children: [
                _button(
                  Icons.subdirectory_arrow_right,
                  l.clippedToPrevious
                      ? 'Release clipping mask'
                      : 'Clipping mask: show only inside the layer / group '
                            'below',
                  c.canClip(l)
                      ? () => c.setLayerClipped(l, !l.clippedToPrevious)
                      : null,
                  active: l.clippedToPrevious,
                ),
                _button(
                  Icons.copy_all_outlined,
                  many > 1 ? 'Duplicate $many layers' : 'Duplicate layer',
                  c.duplicateSelectedLayers,
                ),
                _button(
                  Icons.delete_outline,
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
                  _button(
                    Icons.create_new_folder_outlined,
                    'Group $many layers',
                    () {
                      c.groupSelectedLayers();
                      open(null);
                    },
                  ),
                _button(
                  Icons.drive_file_rename_outline,
                  'Rename layer (double tap)',
                  () => _renameDialog(context, l),
                ),
                _button(
                  l.locked ? Icons.lock : Icons.lock_open,
                  l.locked ? 'Unlock layer' : 'Lock layer',
                  () {
                    l.locked = !l.locked;
                    changed();
                  },
                  active: l.locked,
                ),
                _button(
                  Icons.arrow_upward,
                  'Move up',
                  () => c.moveActiveLayer(1),
                ),
                _button(
                  Icons.arrow_downward,
                  'Move down',
                  () => c.moveActiveLayer(-1),
                ),
                _button(
                  Icons.call_merge,
                  'Merge down',
                  c.canMergeActiveDown ? c.mergeActiveDown : null,
                ),
                if (l.mask == null)
                  _button(
                    Icons.add_photo_alternate_outlined,
                    'Add mask (from the selection if there is one)',
                    () => c.addLayerMask(l, fromSelection: c.hasSelection),
                  )
                else ...[
                  _button(
                    maskEditing ? Icons.check : Icons.brush_outlined,
                    maskEditing
                        ? 'Done painting the mask'
                        : 'Paint on the mask (brush hides, eraser shows)',
                    () => maskEditing
                        ? c.setEditTarget(EditTarget.pixels)
                        : c.editMaskOf(l),
                    active: maskEditing,
                  ),
                  _button(
                    l.maskEnabled ? Icons.visibility : Icons.visibility_off,
                    l.maskEnabled ? 'Disable mask' : 'Enable mask',
                    () => c.setMaskEnabled(l, !l.maskEnabled),
                  ),
                  _button(
                    l.maskLinked ? Icons.link : Icons.link_off,
                    l.maskLinked
                        ? 'Unlink mask (move and transform it separately)'
                        : 'Link mask (moves and transforms with the image)',
                    () => c.setMaskLinked(l, !l.maskLinked),
                    active: l.maskLinked,
                  ),
                  _button(
                    Icons.invert_colors,
                    'Invert mask',
                    () => c.invertLayerMask(l),
                  ),
                  _button(
                    Icons.hide_image_outlined,
                    'Remove mask',
                    () => c.removeLayerMask(l),
                  ),
                ],
                if (l.isGroup) ...[
                  _button(
                    Icons.folder_off_outlined,
                    'Ungroup',
                    c.ungroupActive,
                  ),
                  _button(
                    Icons.layers_outlined,
                    'Rasterize group',
                    c.rasterizeActiveGroup,
                  ),
                ],
                if (l.kind == LayerKind.text) ...[
                  if (widget.onEditTextLayer != null)
                    _button(
                      Icons.edit,
                      'Edit text',
                      () => widget.onEditTextLayer!(l),
                    ),
                  _button(
                    Icons.image_outlined,
                    'Rasterize text',
                    () => c.rasterizeTextLayer(l),
                  ),
                ],
              ],
            ),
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
                icon: Icons.tune,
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
                icon: Icons.auto_awesome_outlined,
                tooltip: 'Layer style: stroke, shadow, glow, bevel…',
                label: fxOn ? 'Layer style · on' : 'Layer style',
                expand: true,
                small: true,
                active: fxOn,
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

  void _renameDialog(BuildContext context, PhotoLayer layer) {
    final textCtrl = TextEditingController(text: layer.name);
    showDialog<void>(
      context: context,
      builder: (ctx) => GlassDialog(
        title: const Text('Rename layer'),
        content: TextField(
          controller: textCtrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Name',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (_) {
            c.renameLayer(layer.id, textCtrl.text);
            Navigator.of(ctx).pop();
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              c.renameLayer(layer.id, textCtrl.text);
              Navigator.of(ctx).pop();
            },
            child: const Text('Rename'),
          ),
        ],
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
        icon: Icons.create_new_folder_outlined,
        enabled: c.activeLayer != null,
      ),
      GlassMenuItem(
        value: 'merge',
        label: 'Merge down',
        icon: Icons.call_merge,
        enabled: c.canMergeActiveDown,
      ),
      GlassMenuItem(
        value: 'flatten',
        label: 'Flatten all layers',
        icon: Icons.layers_clear_outlined,
        enabled: c.doc.allLayers.length > 1,
      ),
      const GlassMenuItem(
        value: 'import',
        label: 'Import image as layer',
        icon: Icons.photo_library_outlined,
      ),
      const GlassMenuItem(
        value: 'paste',
        label: 'Paste image as layer',
        icon: Icons.content_paste,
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
    if (openId != null && c.doc.layerById(openId!) == null) openId = null;
    final openLayer = openId == null ? null : c.doc.layerById(openId!);
    final dock = StretchDock(
      side: DockSide.right,
      pointer: widget.pointer,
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
                Icons.note_add_outlined,
                'New layer',
                'Layer',
                c.addBlankLayer,
              ),
              _addOption(
                Icons.create_new_folder_outlined,
                'New group',
                'Group',
                c.addGroup,
              ),
              _addOption(
                Icons.tune,
                'New adjustment layer (colour correction of everything below)',
                'Adjustment',
                c.addAdjustmentLayer,
              ),
              Builder(
                builder: (bctx) => _addOption(
                  Icons.more_horiz,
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
    return SoloHost(onChanged: c.setLiveEdit, child: dock);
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
            icon: Icons.add,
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

/// Tap, double tap, hold (~0.45 s) and long hold (~1.1 s) on one widget.
/// Moving the finger more than a few pixels (scrolling) cancels.
class _HoldDetector extends StatefulWidget {
  const _HoldDetector({
    super.key,
    required this.child,
    required this.onTap,
    required this.onDoubleTap,
    required this.onHold,
    required this.onLongHold,
  });

  final Widget child;
  final VoidCallback onTap;
  final VoidCallback onDoubleTap;
  final VoidCallback onHold;
  final void Function(Offset global) onLongHold;

  static const hold = Duration(milliseconds: 450);
  static const longHold = Duration(milliseconds: 1100);

  @override
  State<_HoldDetector> createState() => _HoldDetectorState();
}

class _HoldDetectorState extends State<_HoldDetector> {
  Timer? _hold, _long;
  Offset? _down;
  bool _held = false;
  Duration? _lastTap;

  /// Frame clock (follows the test clock too, unlike DateTime.now).
  Duration get _now => SchedulerBinding.instance.currentSystemFrameTimeStamp;

  void _cancel() {
    _hold?.cancel();
    _long?.cancel();
    _hold = _long = null;
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (e) {
        if (e.buttons & kSecondaryMouseButton != 0) return;
        _cancel();
        _down = e.position;
        _held = false;
        _hold = Timer(_HoldDetector.hold, () {
          _held = true;
          widget.onHold();
        });
        _long = Timer(_HoldDetector.longHold, () {
          _held = true;
          widget.onLongHold(e.position);
        });
      },
      onPointerMove: (e) {
        if (_down != null && (e.position - _down!).distance > 8) {
          _cancel();
          _down = null;
        }
      },
      onPointerCancel: (_) {
        _cancel();
        _down = null;
      },
      onPointerUp: (e) {
        final wasDown = _down != null;
        _cancel();
        _down = null;
        if (!wasDown || _held) return;
        final now = _now;
        final last = _lastTap;
        if (last != null && now - last < const Duration(milliseconds: 300)) {
          _lastTap = null;
          widget.onDoubleTap();
        } else {
          _lastTap = now;
          widget.onTap();
        }
      },
      child: widget.child,
    );
  }
}
