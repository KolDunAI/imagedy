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
  ToolType.autoRefineSelect => Icons.auto_fix_high,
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

/// One category of the top menu.
class _Category {
  const _Category(this.title, this.icon, this.active, this.items);
  final String title;
  final IconData icon;
  final bool active;
  final List<GlassMenuItem<VoidCallback>> items;
}

/// Top menu: every tool and command, grouped by category (Move, Select,
/// Brush, Fill, Colour, Type, Layer). A category button opens its menu; it is
/// highlighted while one of its tools is active and shows that tool's
/// icon.
class ToolsMenuBar extends StatelessWidget {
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

  GlassMenuItem<VoidCallback> _tool(EditorController c, ToolType t) =>
      GlassMenuItem<VoidCallback>(
        value: () => c.setTool(t),
        label: toolTooltip(t),
        icon: toolIcon(t),
        checked: c.tool == t,
      );

  List<_Category> _categories(BuildContext context) {
    final c = controller;
    final layer = c.activeLayer;
    final sel = c.tool.isSelection;
    return [
      _Category(
        'Move',
        c.tool.group == ToolGroup.move ? toolIcon(c.tool) : Icons.open_with,
        c.tool.group == ToolGroup.move,
        [
          for (final t in ToolGroup.move.tools) _tool(c, t),
          GlassMenuItem(
            value: c.cancelTool,
            label: 'No tool — pan',
            icon: Icons.pan_tool_outlined,
            checked: c.tool == ToolType.none,
          ),
        ],
      ),
      _Category('Select', sel ? toolIcon(c.tool) : Icons.highlight_alt, sel, [
        const GlassMenuItem.header('Selection tools'),
        for (final t in ToolGroup.select.tools) _tool(c, t),
        const GlassMenuItem.header('Selection'),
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
          icon: Icons.layers_outlined,
          enabled: layer != null && layer.kind == LayerKind.raster,
        ),
        GlassMenuItem(
          value: () => onSelectionEdge?.call(),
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
          icon: Icons.delete_outline,
          enabled: c.hasSelection,
        ),
        GlassMenuItem(
          value: c.fillSelectionWithForeground,
          label: 'Fill with primary colour',
          icon: Icons.format_color_fill,
          enabled: layer != null && !layer.locked,
        ),
      ]),
      _Category(
        'Brush',
        c.tool.group == ToolGroup.brush ? toolIcon(c.tool) : Icons.brush,
        c.tool.group == ToolGroup.brush,
        [for (final t in ToolGroup.brush.tools) _tool(c, t)],
      ),
      _Category(
        'Fill',
        c.tool.group == ToolGroup.fill
            ? toolIcon(c.tool)
            : Icons.format_color_fill,
        c.tool.group == ToolGroup.fill,
        [
          for (final t in ToolGroup.fill.tools) _tool(c, t),
          GlassMenuItem(
            value: () => onAiFill?.call(),
            label: 'Fill selection with AI',
            icon: Icons.auto_fix_normal_outlined,
            enabled: c.hasSelection && !c.fillBusy,
          ),
        ],
      ),
      _Category('Colour', Icons.palette_outlined, false, [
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
          icon: Icons.colorize_outlined,
        ),
      ]),
      _Category('Image', Icons.photo_outlined, false, [
        const GlassMenuItem.header('Filters'),
        for (final (kind, icon) in const [
          (FilterKind.blur, Icons.blur_on),
          (FilterKind.denoise, Icons.grain),
          (FilterKind.sharpen, Icons.details),
        ])
          GlassMenuItem(
            value: () => onFilter?.call(kind),
            label: '${filterTitle(kind)}…',
            icon: icon,
            enabled:
                layer != null &&
                layer.kind == LayerKind.raster &&
                !layer.locked &&
                !c.filterBusy,
          ),
        const GlassMenuItem.header('AI'),
        GlassMenuItem(
          value: () => onGenerate?.call(),
          label: 'Generate picture…',
          icon: Icons.auto_awesome,
          enabled: !c.filterBusy && !c.fillBusy && !c.refineBusy,
        ),
        const GlassMenuItem.header('Background'),
        GlassMenuItem(
          value: () => onReplaceBackground?.call(),
          label: 'Replace background…',
          icon: Icons.wallpaper,
          enabled:
              layer != null &&
              layer.kind == LayerKind.raster &&
              !layer.locked &&
              !c.filterBusy,
        ),
        const GlassMenuItem.header('Retouch'),
        GlassMenuItem(
          value: () => c.setTool(ToolType.cloneStamp),
          label: 'Clone stamp',
          icon: toolIcon(ToolType.cloneStamp),
          checked: c.tool == ToolType.cloneStamp,
        ),
        GlassMenuItem(
          value: () => onSeparate?.call(),
          label: 'Frequency separation…',
          icon: Icons.layers_outlined,
          enabled:
              layer != null &&
              layer.kind == LayerKind.raster &&
              !layer.locked &&
              !c.filterBusy,
        ),
        const GlassMenuItem.header('Canvas'),
        GlassMenuItem(
          value: () => onCanvasSize?.call(),
          label: 'Canvas size…',
          icon: Icons.aspect_ratio,
        ),
      ]),
      _Category('Type', Icons.text_fields, c.tool == ToolType.text, [
        _tool(c, ToolType.text),
      ]),
      _Category('Layer', Icons.layers_outlined, false, [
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
          label: 'Duplicate',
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
        const GlassMenuItem.header('Structure'),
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
        if (onLayerStyle != null)
          GlassMenuItem(
            value: onLayerStyle!,
            label: 'Layer style…',
            icon: Icons.auto_awesome_outlined,
            enabled: layer?.hasPixels ?? false,
          ),
      ]),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final cats = _categories(context);
    return GlassCard(
      radius: 18,
      padding: EdgeInsets.zero,
      child: LayoutBuilder(
        builder: (context, box) {
          // Category buttons always come first; the rest of the width is
          // filled with the categories' own tools and commands, taken in
          // turn from each category, as many as fit.
          const pad = 16.0, inlineW = 48.0, gap = 4.0;
          double catW(_Category cat) =>
              showLabels ? 116 + 8.5 * cat.title.length : 48;
          var used = pad;
          for (final cat in cats) {
            used += catW(cat) + gap;
          }
          final pools = [
            for (final cat in cats)
              [
                for (final it in cat.items)
                  if (it.value != null && it.icon != null) it,
              ],
          ];
          final picked = [
            for (final _ in cats) <GlassMenuItem<VoidCallback>>[],
          ];
          final avail = box.maxWidth.isFinite ? box.maxWidth : 0.0;
          var room = avail - used - 8; // separator
          var round = 0;
          var added = true;
          while (added && room >= inlineW + gap) {
            added = false;
            for (var ci = 0; ci < cats.length; ci++) {
              if (round < pools[ci].length && room >= inlineW + gap) {
                picked[ci].add(pools[ci][round]);
                room -= inlineW + gap;
                added = true;
              }
            }
            round++;
          }
          final children = <Widget>[];
          for (var ci = 0; ci < cats.length; ci++) {
            final cat = cats[ci];
            if (ci > 0) {
              children.add(const SizedBox(width: gap));
            }
            children.add(
              Builder(
                builder: (bctx) => GlassButton(
                  key: ValueKey('menu.${cat.title}'),
                  icon: cat.icon,
                  tooltip: '${cat.title} tools',
                  label: showLabels ? cat.title : null,
                  trailing: showLabels
                      ? const Icon(Icons.arrow_drop_down)
                      : null,
                  small: true,
                  flat: true,
                  active: cat.active,
                  onPressed: () async {
                    final box = bctx.findRenderObject() as RenderBox?;
                    final at = box == null
                        ? Offset.zero
                        : box.localToGlobal(Offset(0, box.size.height));
                    final run = await showGlassMenu<VoidCallback>(
                      context,
                      at,
                      cat.items,
                      width: 270,
                    );
                    run?.call();
                  },
                ),
              ),
            );
            for (final it in picked[ci]) {
              children.add(const SizedBox(width: gap));
              children.add(
                GlassButton(
                  key: ValueKey('menuInline.${it.label}'),
                  icon: it.icon!,
                  tooltip: it.label,
                  small: true,
                  flat: true,
                  active: it.checked,
                  onPressed: it.enabled ? it.value : null,
                ),
              );
            }
            if (ci < cats.length - 1 && picked[ci].isNotEmpty) {
              children.add(const SizedBox(width: gap));
              children.add(
                Container(
                  width: 1,
                  height: 24,
                  color: Colors.white.withValues(alpha: 0.15),
                ),
              );
            }
          }
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            clipBehavior: Clip.hardEdge,
            physics: const ClampingScrollPhysics(),
            // room for the glow of the active button inside the clip
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: (avail - 16).clamp(0, double.infinity),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: children),
            ),
          );
        },
      ),
    );
  }
}
