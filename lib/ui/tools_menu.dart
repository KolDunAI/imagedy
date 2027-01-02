import 'package:flutter/gestures.dart'
    show GestureBinding, PointerScrollEvent, PointerSignalEvent;
import 'package:material_ui/material_ui.dart';

import '../engine/filters.dart';
import '../engine/transform_ops.dart' show TransformMode;
import '../model/document.dart' show LayerKind;
import 'filter_dialog.dart';
import '../state/editor_controller.dart';

import 'package:glass_ui/glass_ui.dart';

import 'app_icons.dart';
import 'glass_settings.dart';
import 'color_swatches.dart' show showDualColorPicker;

IconData toolIcon(ToolType t) => switch (t) {
  ToolType.none => AppIcons.pan,
  ToolType.move => AppIcons.move,
  ToolType.transform => AppIcons.transform,
  ToolType.crop => AppIcons.crop,
  ToolType.aiFill => AppIcons.aiFill,
  ToolType.brush => AppIcons.brush,
  ToolType.eraser => AppIcons.eraser,
  ToolType.cloneStamp => AppIcons.cloneStamp,
  ToolType.gradient => AppIcons.gradient,
  ToolType.fill => AppIcons.fill,
  ToolType.eyedropper => AppIcons.eyedropper,
  ToolType.rectSelect => AppIcons.rectSelect,
  ToolType.ellipseSelect => AppIcons.ellipseSelect,
  ToolType.lassoSelect => AppIcons.lasso,
  ToolType.polygonLasso => AppIcons.polygonLasso,
  ToolType.magneticLasso => AppIcons.magneticLasso,
  ToolType.wandSelect => AppIcons.wand,
  ToolType.aiSelect => AppIcons.aiSelect,
  ToolType.autoRefineSelect => AppIcons.aiRefineSelect,
  ToolType.text => AppIcons.text,
};

/// Modes of the transform tool: icon and label.
const transformModes = [
  (TransformMode.free, AppIcons.transformFree, 'Free'),
  (TransformMode.distort, AppIcons.transformDistort, 'Distort'),
  (TransformMode.perspective, AppIcons.transformPerspective, 'Perspective'),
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
          icon: AppIcons.pan,
          checked: c.tool == ToolType.none,
        ),
      ],
      [
        for (final t in ToolGroup.select.tools) _tool(c, t),
        GlassMenuItem(
          value: c.selectAll,
          label: 'Select all',
          icon: AppIcons.selectAll,
        ),
        GlassMenuItem(
          value: c.invertSelection,
          label: 'Invert selection',
          icon: AppIcons.selectInvert,
        ),
        GlassMenuItem(
          value: () => c.selectLayerShape(),
          label: "Select the layer's shape",
          icon: AppIcons.selectLayer,
          enabled: layer != null && layer.kind == LayerKind.raster,
        ),
        GlassMenuItem(
          value: () => widget.onSelectionEdge?.call(),
          label: 'Grow, shrink, soften edge…',
          icon: AppIcons.selectEdge,
          enabled: c.hasSelection,
        ),
        GlassMenuItem(
          value: c.clearSelection,
          label: 'Deselect',
          icon: AppIcons.deselect,
          enabled: c.hasSelection,
          danger: true,
        ),
        GlassMenuItem(
          value: c.copySelectionToNewLayer,
          label: 'Copy to new layer',
          icon: AppIcons.selectionToLayer,
          enabled: c.hasSelection,
        ),
        GlassMenuItem(
          value: c.cutSelectionToNewLayer,
          label: 'Cut to new layer',
          icon: AppIcons.cutToLayer,
          enabled: c.hasSelection,
        ),
        GlassMenuItem(
          value: c.deleteSelection,
          label: 'Delete selected pixels',
          icon: AppIcons.deletePixels,
          enabled: c.hasSelection,
        ),
        GlassMenuItem(
          value: c.fillSelectionWithForeground,
          label: 'Fill with primary colour',
          icon: AppIcons.fillSelection,
          enabled: layer != null && !layer.locked,
        ),
      ],
      [for (final t in ToolGroup.brush.tools) _tool(c, t)],
      [
        for (final t in ToolGroup.fill.tools) _tool(c, t),
        GlassMenuItem(
          value: () => widget.onAiFill?.call(),
          label: 'Fill selection with AI',
          icon: AppIcons.aiFillSelection,
          enabled: c.hasSelection && !c.fillBusy,
        ),
      ],
      [
        GlassMenuItem(
          value: c.swapColors,
          label: 'Swap colours',
          icon: AppIcons.swapColors,
        ),
        GlassMenuItem(
          value: c.resetColors,
          label: 'Default black / white',
          icon: AppIcons.defaultColors,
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
          icon: AppIcons.pickColors,
        ),
      ],
      [
        for (final (kind, icon) in const [
          (FilterKind.blur, AppIcons.blur),
          (FilterKind.denoise, AppIcons.denoise),
          (FilterKind.sharpen, AppIcons.sharpen),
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
          icon: AppIcons.generateImage,
          enabled: !c.filterBusy && !c.fillBusy && !c.refineBusy,
        ),
        GlassMenuItem(
          value: () => widget.onReplaceBackground?.call(),
          label: 'Replace background…',
          icon: AppIcons.replaceBackground,
          enabled:
              layer != null &&
              layer.kind == LayerKind.raster &&
              !layer.locked &&
              !c.filterBusy,
        ),
        GlassMenuItem(
          value: () => widget.onSeparate?.call(),
          label: 'Frequency separation…',
          icon: AppIcons.frequencySeparation,
          enabled:
              layer != null &&
              layer.kind == LayerKind.raster &&
              !layer.locked &&
              !c.filterBusy,
        ),
        GlassMenuItem(
          value: () => widget.onCanvasSize?.call(),
          label: 'Canvas size…',
          icon: AppIcons.canvasSize,
        ),
      ],
      [_tool(c, ToolType.text)],
      [
        GlassMenuItem(
          value: c.addBlankLayer,
          label: 'New layer',
          icon: AppIcons.layerAdd,
        ),
        GlassMenuItem(
          value: c.addGroup,
          label: 'New group',
          icon: AppIcons.groupAdd,
        ),
        GlassMenuItem(
          value: () => c.addAdjustmentLayer(),
          label: 'New adjustment layer',
          icon: AppIcons.adjustment,
        ),
        GlassMenuItem(
          value: () => c.addAdjustmentLayer(maskFromSelection: true),
          label: 'Adjustment layer for the selection',
          icon: AppIcons.adjustmentSelection,
          enabled: c.hasSelection,
        ),
        GlassMenuItem(
          value: c.duplicateSelectedLayers,
          label: 'Duplicate layer',
          icon: AppIcons.duplicate,
          enabled: layer != null,
        ),
        GlassMenuItem(
          value: c.deleteSelectedLayers,
          label: 'Delete layer',
          icon: AppIcons.trash,
          enabled: c.canDeleteSelected,
          danger: true,
        ),
        GlassMenuItem(
          value: () => c.groupSelectedLayers(),
          label: 'Group layer',
          icon: AppIcons.group,
          enabled: layer != null,
        ),
        GlassMenuItem(
          value: c.ungroupActive,
          label: 'Ungroup',
          icon: AppIcons.ungroup,
          enabled: layer?.isGroup ?? false,
        ),
        GlassMenuItem(
          value: c.toggleActiveClip,
          label: 'Clipping mask',
          icon: AppIcons.clip,
          enabled: layer != null && c.canClip(layer),
          checked: layer?.clippedToPrevious ?? false,
        ),
        GlassMenuItem(
          value: c.mergeActiveDown,
          label: 'Merge down',
          icon: AppIcons.mergeDown,
          enabled: c.canMergeActiveDown,
        ),
        GlassMenuItem(
          value: c.flattenAll,
          label: 'Flatten image',
          icon: AppIcons.flatten,
          enabled: c.doc.allLayers.length > 1,
        ),
        if (widget.onLayerStyle != null)
          GlassMenuItem(
            value: widget.onLayerStyle!,
            label: 'Layer style…',
            icon: AppIcons.layerStyle,
            enabled: layer?.hasPixels ?? false,
          ),
      ],
      [
        GlassMenuItem(
          value: toggleGlassSettings,
          label: 'Glass settings',
          icon: AppIcons.glass,
          checked: GlassTuningHost.open.value,
        ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: GlassTuningHost.open,
    builder: (context, _, _) => _bar(context),
  );

  Widget _bar(BuildContext context) {
    final entries = <GlassMenuItem<VoidCallback>?>[]; // null = separator
    for (final group in _groups(context)) {
      // what cannot be used now is not shown
      final usable = group.where((it) => it.enabled);
      if (usable.isEmpty) continue;
      if (entries.isNotEmpty) entries.add(null);
      entries.addAll(usable);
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
                      onPressed: it.value,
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
