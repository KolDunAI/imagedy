import 'package:flutter/gestures.dart'
    show GestureBinding, PointerScrollEvent, PointerSignalEvent;
import 'package:material_ui/material_ui.dart';

import '../engine/filters.dart';
import '../engine/transform_ops.dart' show TransformMode;
import '../model/document.dart' show LayerKind;
import 'filter_dialog.dart';
import '../state/editor_controller.dart';

import 'package:glass_ui/glass_ui.dart';

import 'color_swatches.dart' show showDualColorPicker;

IconData toolIcon(ToolType t) => switch (t) {
  ToolType.none => Icons.pan_tool_outlined,
  ToolType.move => Icons.open_with,
  ToolType.transform => Icons.format_shapes,
  ToolType.crop => Icons.crop,
  ToolType.aiFill => Icons.healing,
  ToolType.brush => Icons.brush,
  ToolType.eraser => Icons.auto_fix_high,
  ToolType.cloneStamp => Icons.approval,
  ToolType.gradient => Icons.gradient,
  ToolType.fill => Icons.format_color_fill,
  ToolType.eyedropper => Icons.colorize,
  ToolType.rectSelect => Icons.crop_square,
  ToolType.ellipseSelect => Icons.panorama_fish_eye,
  ToolType.lassoSelect => Icons.gesture,
  ToolType.polygonLasso => Icons.polyline_outlined,
  ToolType.magneticLasso => Icons.attractions_outlined,
  ToolType.wandSelect => Icons.auto_fix_normal,
  ToolType.aiSelect => Icons.auto_awesome,
  ToolType.autoRefineSelect => Icons.center_focus_strong,
  ToolType.text => Icons.text_fields,
};

/// Modes of the transform tool: icon and label.
const transformModes = [
  (TransformMode.free, Icons.crop_free, 'Free'),
  (TransformMode.distort, Icons.pentagon_outlined, 'Distort'),
  (TransformMode.perspective, Icons.change_history, 'Perspective'),
];

String toolTooltip(ToolType t) => t.label;

/// Selection tools, in the order of the selection bar and the Select menu.
const selectionTools = [
  ToolType.rectSelect,
  ToolType.ellipseSelect,
  ToolType.lassoSelect,
  ToolType.polygonLasso,
  ToolType.magneticLasso,
  ToolType.wandSelect,
  ToolType.aiSelect,
  ToolType.autoRefineSelect,
];

/// Top menu: every tool and command in one horizontal scrolling list, without
/// submenus. Thin lines separate the groups (move, select, brush, fill,
/// colour, image, type, layer). With [showLabels] the buttons have captions,
/// otherwise only icons, so no two entries may share an icon.
class ToolsMenuBar extends StatefulWidget {
  const ToolsMenuBar({
    super.key,
    required this.controller,
    this.showLabels = true,
    this.onLayerStyle,
    this.onAiFill,
    this.onCanvasSize,
    this.onFilter,
    this.onSelectionEdge,
    this.onSeparate,
    this.onReplaceBackground,
    this.onGenerate,
  });

  final EditorController controller;
  final bool showLabels;

  /// Opens Layer style for the active layer.
  final VoidCallback? onLayerStyle;

  /// Fill the selection with the AI fill (asks to download the model).
  final VoidCallback? onAiFill;

  /// Open the "Canvas size…" dialog.
  final VoidCallback? onCanvasSize;

  /// Open the settings of a filter for the active layer.
  final void Function(FilterKind kind)? onFilter;

  /// Open "Selection edge…" (grow, shrink, soften).
  final VoidCallback? onSelectionEdge;

  /// Open "Frequency separation…" for the active layer.
  final VoidCallback? onSeparate;

  /// Open "Replace background…" for the active layer.
  final VoidCallback? onReplaceBackground;

  /// Open "Generate picture…".
  final VoidCallback? onGenerate;

  @override
  State<ToolsMenuBar> createState() => _ToolsMenuBarState();
}

class _ToolsMenuBarState extends State<ToolsMenuBar> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// An ordinary mouse wheel scrolls the list sideways.
  void _onSignal(PointerSignalEvent e) {
    if (e is! PointerScrollEvent || e.scrollDelta.dy == 0) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (_) {
      if (!_scroll.hasClients) return;
      final pos = _scroll.position;
      _scroll.jumpTo(
        (pos.pixels + e.scrollDelta.dy).clamp(
          pos.minScrollExtent,
          pos.maxScrollExtent,
        ),
      );
    });
  }

  GlassMenuItem<VoidCallback> _tool(EditorController c, ToolType t) =>
      GlassMenuItem<VoidCallback>(
        value: () => c.setTool(t),
        label: toolTooltip(t),
        icon: toolIcon(t),
        checked: c.tool == t,
      );

  List<List<GlassMenuItem<VoidCallback>>> _groups(BuildContext context) {
    final c = widget.controller;
    final layer = c.activeLayer;
    return [
      [
        for (final t in ToolGroup.move.tools) _tool(c, t),
        GlassMenuItem(
          value: c.cancelTool,
          label: 'No tool — pan',
          icon: Icons.pan_tool_outlined,
          checked: c.tool == ToolType.none,
        ),
      ],
      [
        for (final t in ToolGroup.select.tools) _tool(c, t),
        GlassMenuItem(
          value: c.selectAll,
          label: 'Select all',
          icon: Icons.select_all,
        ),
        GlassMenuItem(
          value: c.invertSelection,
          label: 'Invert selection',
          icon: Icons.flip,
        ),
        GlassMenuItem(
          value: () => c.selectLayerShape(),
          label: "Select the layer's shape",
          icon: Icons.category_outlined,
          enabled: layer != null && layer.kind == LayerKind.raster,
        ),
        GlassMenuItem(
          value: () => widget.onSelectionEdge?.call(),
          label: 'Grow, shrink, soften edge…',
          icon: Icons.open_in_full,
          enabled: c.hasSelection,
        ),
        GlassMenuItem(
          value: c.clearSelection,
          label: 'Deselect',
          icon: Icons.deselect,
          enabled: c.hasSelection,
          danger: true,
        ),
        GlassMenuItem(
          value: c.copySelectionToNewLayer,
          label: 'Copy to new layer',
          icon: Icons.copy,
          enabled: c.hasSelection,
        ),
        GlassMenuItem(
          value: c.cutSelectionToNewLayer,
          label: 'Cut to new layer',
          icon: Icons.content_cut,
          enabled: c.hasSelection,
        ),
        GlassMenuItem(
          value: c.deleteSelection,
          label: 'Delete selected pixels',
          icon: Icons.backspace_outlined,
          enabled: c.hasSelection,
        ),
        GlassMenuItem(
          value: c.fillSelectionWithForeground,
          label: 'Fill with primary colour',
          icon: Icons.format_paint,
          enabled: layer != null && !layer.locked,
        ),
      ],
      [for (final t in ToolGroup.brush.tools) _tool(c, t)],
      [
        for (final t in ToolGroup.fill.tools) _tool(c, t),
        GlassMenuItem(
          value: () => widget.onAiFill?.call(),
          label: 'Fill selection with AI',
          icon: Icons.assistant_outlined,
          enabled: c.hasSelection && !c.fillBusy,
        ),
      ],
      [
        GlassMenuItem(
          value: c.swapColors,
          label: 'Swap colours',
          icon: Icons.swap_horiz,
        ),
        GlassMenuItem(
          value: c.resetColors,
          label: 'Default black / white',
          icon: Icons.contrast,
          enabled: !c.colorsAreDefault,
        ),
        GlassMenuItem(
          value: () async {
            final r = await showDualColorPicker(
              context,
              primary: c.foregroundArgb,
              secondary: c.backgroundArgb,
            );
            if (r == null) return;
            c.setPrimaryColor(r.$1);
            c.setSecondaryColor(r.$2);
          },
          label: 'Pick colours…',
          icon: Icons.palette_outlined,
        ),
      ],
      [
        for (final (kind, icon) in const [
          (FilterKind.blur, Icons.blur_on),
          (FilterKind.denoise, Icons.grain),
          (FilterKind.sharpen, Icons.details),
        ])
          GlassMenuItem(
            value: () => widget.onFilter?.call(kind),
            label: '${filterTitle(kind)}…',
            icon: icon,
            enabled:
                layer != null &&
                layer.kind == LayerKind.raster &&
                !layer.locked &&
                !c.filterBusy,
          ),
        GlassMenuItem(
          value: () => widget.onGenerate?.call(),
          label: 'Generate picture…',
          icon: Icons.add_photo_alternate_outlined,
          enabled: !c.filterBusy && !c.fillBusy && !c.refineBusy,
        ),
        GlassMenuItem(
          value: () => widget.onReplaceBackground?.call(),
          label: 'Replace background…',
          icon: Icons.wallpaper,
          enabled:
              layer != null &&
              layer.kind == LayerKind.raster &&
              !layer.locked &&
              !c.filterBusy,
        ),
        GlassMenuItem(
          value: () => widget.onSeparate?.call(),
          label: 'Frequency separation…',
          icon: Icons.graphic_eq,
          enabled:
              layer != null &&
              layer.kind == LayerKind.raster &&
              !layer.locked &&
              !c.filterBusy,
        ),
        GlassMenuItem(
          value: () => widget.onCanvasSize?.call(),
          label: 'Canvas size…',
          icon: Icons.aspect_ratio,
        ),
      ],
      [_tool(c, ToolType.text)],
      [
        GlassMenuItem(
          value: c.addBlankLayer,
          label: 'New layer',
          icon: Icons.add,
        ),
        GlassMenuItem(
          value: c.addGroup,
          label: 'New group',
          icon: Icons.create_new_folder_outlined,
        ),
        GlassMenuItem(
          value: () => c.addAdjustmentLayer(),
          label: 'New adjustment layer',
          icon: Icons.tune,
        ),
        GlassMenuItem(
          value: () => c.addAdjustmentLayer(maskFromSelection: true),
          label: 'Adjustment layer for the selection',
          icon: Icons.tonality,
          enabled: c.hasSelection,
        ),
        GlassMenuItem(
          value: c.duplicateSelectedLayers,
          label: 'Duplicate layer',
          icon: Icons.copy_all_outlined,
          enabled: layer != null,
        ),
        GlassMenuItem(
          value: c.deleteSelectedLayers,
          label: 'Delete layer',
          icon: Icons.delete_outline,
          enabled: c.canDeleteSelected,
          danger: true,
        ),
        GlassMenuItem(
          value: () => c.groupSelectedLayers(),
          label: 'Group layer',
          icon: Icons.folder_outlined,
          enabled: layer != null,
        ),
        GlassMenuItem(
          value: c.ungroupActive,
          label: 'Ungroup',
          icon: Icons.folder_off_outlined,
          enabled: layer?.isGroup ?? false,
        ),
        GlassMenuItem(
          value: c.toggleActiveClip,
          label: 'Clipping mask',
          icon: Icons.subdirectory_arrow_right,
          enabled: layer != null && c.canClip(layer),
          checked: layer?.clippedToPrevious ?? false,
        ),
        GlassMenuItem(
          value: c.mergeActiveDown,
          label: 'Merge down',
          icon: Icons.call_merge,
          enabled: c.canMergeActiveDown,
        ),
        GlassMenuItem(
          value: c.flattenAll,
          label: 'Flatten image',
          icon: Icons.layers_clear_outlined,
          enabled: c.doc.allLayers.length > 1,
        ),
        if (widget.onLayerStyle != null)
          GlassMenuItem(
            value: widget.onLayerStyle!,
            label: 'Layer style…',
            icon: Icons.style_outlined,
            enabled: layer?.hasPixels ?? false,
          ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final entries = <GlassMenuItem<VoidCallback>?>[]; // null = separator
    for (final group in _groups(context)) {
      if (entries.isNotEmpty) entries.add(null);
      entries.addAll(group);
    }
    final p = GlassScope.paletteOf(context);
    final labels = widget.showLabels;
    return GlassCard(
      radius: 18,
      padding: EdgeInsets.zero,
      child: Listener(
        onPointerSignal: _onSignal,
        // the rounded corners cut the foot of a button melting into the edge
        child: ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: SizedBox(
            height: 58,
            // lazy: about fifty buttons, only the visible ones are built
            child: LayoutBuilder(
              builder: (context, box) => ListView.separated(
                controller: _scroll,
                scrollDirection: Axis.horizontal,
                clipBehavior: Clip.hardEdge,
                physics: const ClampingScrollPhysics(),
                // room for the glow of the active button inside the clip
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                itemCount: entries.length,
                separatorBuilder: (_, _) => SizedBox(width: labels ? 10 : 4),
                itemBuilder: (context, i) {
                  final it = entries[i];
                  if (it == null) {
                    return Center(
                      child: Container(
                        width: 1,
                        height: 24,
                        margin: const EdgeInsets.symmetric(horizontal: 6),
                        color: p.glassBorder,
                      ),
                    );
                  }
                  // a button crossing the edge gets narrower, then melts into it
                  return EdgeMelt(
                    viewportExtent: box.maxWidth,
                    color: it.checked
                        ? p.activeFill
                        : it.danger && it.enabled
                        ? const Color(0xFFB3261E)
                        : p.glassFill,
                    child: GlassButton(
                      key: ValueKey('menu.${it.label}'),
                      icon: it.icon!,
                      tooltip: it.label,
                      label: labels ? it.label : null,
                      labelOverflow: TextOverflow.fade,
                      small: true,
                      flat: true,
                      danger: it.danger,
                      active: it.checked,
                      onPressed: it.enabled ? it.value : null,
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
