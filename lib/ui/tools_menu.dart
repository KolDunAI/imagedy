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

typedef _Entry = GlassMenuItem<VoidCallback>;

/// A group of the tools panel: [featured] entries are buttons of the ribbon,
/// [sections] are all entries of the group (its menu, the grid on a phone).
class _Group {
  const _Group(this.title, this.sections, {this.featured = const {}});
  final String title;
  final List<(String?, List<_Entry>)> sections;

  /// Labels of the entries with a button on the ribbon; empty = all of them.
  final Set<String> featured;

  Iterable<_Entry> get all => sections.expand((s) => s.$2);

  /// What can be used now, without the sections left empty.
  _Group get usable => _Group(title, [
    for (final (title, items) in sections)
      if (items.any((e) => e.enabled))
        (
          title,
          [
            for (final e in items)
              if (e.enabled) e,
          ],
        ),
  ], featured: featured);

  Iterable<_Entry> get buttons =>
      featured.isEmpty ? all : all.where((e) => featured.contains(e.label));
}

/// The tools panel under the header, built like the one of BlueSketchy.
///
/// From 600 dp it is a ribbon: groups of round buttons, and under each group
/// its name, which opens a menu with everything in the group. On a narrow
/// screen ([sheetHeight] is set) it is a sheet with all entries as a grid by
/// group. Entries that cannot be used now are not shown. No two entries may
/// share an icon: the buttons have no captions.
class ToolsMenuBar extends StatefulWidget {
  const ToolsMenuBar({
    super.key,
    required this.controller,
    this.sheetHeight,
    this.pinned = true,
    this.onTogglePin,
    this.onPicked,
    this.onFit,
    this.onNewDocument,
    this.onLayerStyle,
    this.onAiFill,
    this.onCanvasSize,
    this.onFilter,
    this.onSelectionEdge,
    this.onSeparate,
    this.onReplaceBackground,
    this.onGenerate,
  });

  /// Height of the ribbon.
  static const ribbonHeight = 82.0;

  final EditorController controller;

  /// Height of the sheet; null = ribbon.
  final double? sheetHeight;

  /// The panel stays open after a pick (the button in the sheet's corner).
  final bool pinned;
  final VoidCallback? onTogglePin;

  /// An entry was used.
  final VoidCallback? onPicked;

  /// Fit the document to the free part of the canvas.
  final VoidCallback? onFit;

  /// "New document", when the header has no room for it.
  final VoidCallback? onNewDocument;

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

  /// An ordinary mouse wheel scrolls the ribbon sideways.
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

  List<_Group> _groups(BuildContext context) {
    final c = widget.controller;
    final layer = c.activeLayer;
    return [
      _Group(
        'Move',
        [
          (
            null,
            [
              for (final t in ToolGroup.move.tools) _tool(c, t),
              GlassMenuItem(
                value: c.cancelTool,
                label: 'No tool — pan',
                icon: AppIcons.pan,
                checked: c.tool == ToolType.none,
              ),
            ],
          ),
        ],
        featured: {for (final t in ToolGroup.move.tools) t.label},
      ),
      _Group(
        'Select',
        [
          ('Tools', [for (final t in ToolGroup.select.tools) _tool(c, t)]),
          (
            'Selection',
            [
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
            ],
          ),
          (
            'Selected pixels',
            [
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
          ),
        ],
        featured: {
          for (final t in const [
            ToolType.rectSelect,
            ToolType.lassoSelect,
            ToolType.wandSelect,
            ToolType.aiSelect,
          ])
            t.label,
          'Deselect',
        },
      ),
      _Group('Brush', [
        (null, [for (final t in ToolGroup.brush.tools) _tool(c, t)]),
      ]),
      _Group('Fill', [
        (
          null,
          [
            for (final t in ToolGroup.fill.tools) _tool(c, t),
            GlassMenuItem(
              value: () => widget.onAiFill?.call(),
              label: 'Fill selection with AI',
              icon: AppIcons.aiFillSelection,
              enabled: c.hasSelection && !c.fillBusy,
            ),
          ],
        ),
      ]),
      _Group('Colour', [
        (
          null,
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
        ),
      ]),
      _Group(
        'Image',
        [
          (
            'Filters',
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
            ],
          ),
          (
            'Picture',
            [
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
          ),
        ],
        featured: const {
          'Generate picture…',
          'Replace background…',
          'Canvas size…',
        },
      ),
      _Group('Text', [
        (null, [_tool(c, ToolType.text)]),
      ]),
      _Group(
        'Layer',
        [
          (
            'New',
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
            ],
          ),
          (
            'Layer',
            [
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
          ),
        ],
        featured: const {
          'New layer',
          'New adjustment layer',
          'Duplicate layer',
          'Delete layer',
          'Layer style…',
        },
      ),
      _Group('View', [
        (
          null,
          [
            GlassMenuItem(
              value: toggleGlassSettings,
              label: 'Glass settings',
              icon: AppIcons.glass,
              checked: GlassTuningHost.open.value,
            ),
          ],
        ),
      ]),
    ];
  }

  void _run(_Entry e) {
    e.value!();
    widget.onPicked?.call();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: GlassTuningHost.open,
    builder: (context, _, _) {
      final groups = [
        for (final g in _groups(context))
          if (g.usable case final u when u.sections.isNotEmpty) u,
      ];
      final quick = <_Entry>[
        if (widget.onFit != null)
          GlassMenuItem(
            value: widget.onFit!,
            label: 'Fit to screen',
            icon: AppIcons.fitView,
          ),
        if (widget.onNewDocument != null)
          GlassMenuItem(
            value: widget.onNewDocument!,
            label: 'New document',
            icon: AppIcons.newDocument,
          ),
      ];
      return widget.sheetHeight == null
          ? _ribbon(context, quick, groups)
          : _sheet(context, quick, groups);
    },
  );

  Widget _button(_Entry e) => GlassButton(
    key: ValueKey('menu.${e.label}'),
    icon: e.icon!,
    tooltip: e.label,
    danger: e.danger,
    active: e.checked,
    onPressed: () => _run(e),
  );

  // ---------------------------------------------------------------------------
  // Ribbon

  Widget _ribbon(
    BuildContext context,
    List<_Entry> quick,
    List<_Group> groups,
  ) {
    final p = GlassScope.paletteOf(context);
    Widget divider() => Container(
      width: 1,
      height: 62,
      margin: const EdgeInsets.symmetric(horizontal: 8),
      color: p.glassBorder,
    );
    // a button crossing the edge melts into it instead of being cut
    Widget buttons(Iterable<_Entry> entries) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final e in entries)
          Padding(
            key: ValueKey(e.label),
            padding: const EdgeInsets.symmetric(horizontal: 1),
            child: EdgeMelt(squeeze: false, child: _button(e)),
          ),
      ],
    );
    return _PanelCard(
      radius: 18,
      axis: Axis.horizontal,
      child: Listener(
        onPointerSignal: _onSignal,
        child: SizedBox(
          height: ToolsMenuBar.ribbonHeight,
          child: SingleChildScrollView(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            physics: const ClampingScrollPhysics(),
            // room for the glow of an active button inside the clip
            padding: const EdgeInsets.fromLTRB(8, 5, 8, 0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (quick.isNotEmpty) ...[buttons(quick), divider()],
                for (final (i, g) in groups.indexed) ...[
                  if (i > 0) divider(),
                  Column(
                    key: ValueKey('group.${g.title}'),
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      buttons(g.buttons),
                      EdgeMelt(
                        squeeze: false,
                        child: _GroupTitle(
                          title: g.title,
                          // "No tool" being on is the absence of a tool
                          active: g.all.any(
                            (e) => e.checked && e.icon != AppIcons.pan,
                          ),
                          // everything is on the ribbon already: no menu
                          onOpen: g.buttons.length == g.all.length
                              ? null
                              : (at) => _openMenu(context, g, at),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openMenu(BuildContext context, _Group g, Offset at) async {
    final picked = await showGlassMenu<_Entry>(context, at, [
      for (final (title, items) in g.sections) ...[
        if (title != null) GlassMenuItem.header(title),
        for (final e in items)
          GlassMenuItem(
            value: e,
            label: e.label,
            icon: e.icon,
            danger: e.danger,
            checked: e.checked,
          ),
      ],
    ], width: 300);
    if (picked != null && mounted) _run(picked);
  }

  // ---------------------------------------------------------------------------
  // Sheet

  Widget _sheet(
    BuildContext context,
    List<_Entry> quick,
    List<_Group> groups,
  ) => _PanelCard(
    radius: Dims.cardRadius,
    axis: Axis.vertical,
    child: SizedBox(
      height: widget.sheetHeight,
      child: MeltEdges(
        child: SingleChildScrollView(
          controller: _scroll,
          physics: const ClampingScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 2,
                      children: [for (final e in quick) _button(e)],
                    ),
                  ),
                  if (widget.onTogglePin != null)
                    ToolbarPinButton(
                      pinned: widget.pinned,
                      onPressed: widget.onTogglePin!,
                    ),
                ],
              ),
              for (final g in groups) ...[
                PanelLabel(g.title),
                Wrap(spacing: 2, children: [for (final e in g.all) _button(e)]),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

/// Shows the tools panel inside with [animation]. The glass itself fades in:
/// under a plain opacity it would lose the picture behind it and look dark.
class ToolsPanelMotion extends InheritedWidget {
  const ToolsPanelMotion({
    super.key,
    required this.animation,
    required super.child,
  });
  final Animation<double> animation;

  @override
  bool updateShouldNotify(ToolsPanelMotion old) => animation != old.animation;
}

/// The glass of the panel, see [ToolsPanelMotion].
class _PanelCard extends StatelessWidget {
  const _PanelCard({
    required this.radius,
    required this.axis,
    required this.child,
  });
  final double radius;

  /// The way the panel scrolls.
  final Axis axis;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final shown =
        context
            .dependOnInheritedWidgetOfExactType<ToolsPanelMotion>()
            ?.animation ??
        kAlwaysCompleteAnimation;
    return AnimatedBuilder(
      animation: shown,
      child: FadeTransition(
        opacity: shown,
        // the rounded corners cut the foot of a button melting into the edge
        child: ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          // press a button, slide to another, let go: that one works
          child: SlideSelect(axis: axis, child: child),
        ),
      ),
      builder: (context, child) => GlassCard(
        radius: radius,
        padding: EdgeInsets.zero,
        presence: shown.value,
        child: child!,
      ),
    );
  }
}

/// Keeps the tools panel open after a pick.
class ToolbarPinButton extends StatelessWidget {
  const ToolbarPinButton({
    super.key,
    required this.pinned,
    required this.onPressed,
    this.flat = false,
  });
  final bool pinned, flat;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => GlassButton(
    key: const ValueKey('toolbarPin'),
    icon: pinned ? AppIcons.pinned : AppIcons.pin,
    tooltip: pinned ? 'Unpin the tools' : 'Keep the tools open',
    active: pinned,
    small: true,
    flat: flat,
    onPressed: onPressed,
  );
}

/// Name of a ribbon group; with [onOpen] it has an arrow and opens the menu.
class _GroupTitle extends StatelessWidget {
  const _GroupTitle({required this.title, required this.active, this.onOpen});
  final String title;
  final bool active;

  /// Called with the place for the menu, in global coordinates.
  final ValueChanged<Offset>? onOpen;

  @override
  Widget build(BuildContext context) {
    // dark or light by the picture under the glass, like the buttons
    final row = AdaptiveInk(builder: (context, ink) => _row(ink.text));
    if (onOpen == null) return row;
    return Semantics(
      button: true,
      child: InkWell(
        key: ValueKey('menuGroup.$title'),
        borderRadius: BorderRadius.circular(8),
        onTap: () {
          final box = context.findRenderObject()! as RenderBox;
          onOpen!(box.localToGlobal(Offset(0, box.size.height + 4)));
        },
        child: Padding(
          padding: const EdgeInsets.only(left: 8, right: 2),
          child: row,
        ),
      ),
    );
  }

  Widget _row(Color color) => SizedBox(
    height: 28,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // the group of the current tool is underlined: an accent colour would
        // be lost on a picture of a similar brightness
        DecoratedBox(
          decoration: UnderlineTabIndicator(
            borderRadius: BorderRadius.circular(1),
            insets: const EdgeInsets.only(right: 0.8),
            borderSide: BorderSide(
              width: 2,
              color: active ? color : Colors.transparent,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(
              title.toUpperCase(),
              style: TextStyle(
                fontSize: 10.5,
                letterSpacing: 0.8,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ),
        ),
        if (onOpen != null) Icon(Icons.arrow_drop_down, size: 18, color: color),
      ],
    ),
  );
}
