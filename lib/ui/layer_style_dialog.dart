import 'package:material_ui/material_ui.dart';

import '../engine/effects.dart';
import '../model/document.dart';
import '../state/editor_controller.dart';

import 'package:glass_ui/glass_ui.dart';

import 'controls.dart';
import 'solo.dart';
import 'app_icons.dart';

/// The layer styles, one tab each.
enum LayerStyleTab {
  stroke('Stroke', AppIcons.styleStroke),
  shadow('Drop shadow', AppIcons.styleShadow),
  outerGlow('Outer glow', AppIcons.styleOuterGlow),
  innerGlow('Inner glow', AppIcons.styleInnerGlow),
  bevel('Bevel & emboss', AppIcons.styleBevel),
  colorOverlay('Colour overlay', AppIcons.styleOverlay);

  const LayerStyleTab(this.label, this.icon);
  final String label;
  final IconData icon;

  bool enabledIn(LayerEffects fx) => switch (this) {
    LayerStyleTab.stroke => fx.stroke.enabled,
    LayerStyleTab.shadow => fx.shadow.enabled,
    LayerStyleTab.outerGlow => fx.outerGlow.enabled,
    LayerStyleTab.innerGlow => fx.innerGlow.enabled,
    LayerStyleTab.bevel => fx.bevel.enabled,
    LayerStyleTab.colorOverlay => fx.colorOverlay.enabled,
  };

  void setEnabled(LayerEffects fx, bool v) => switch (this) {
    LayerStyleTab.stroke => fx.stroke.enabled = v,
    LayerStyleTab.shadow => fx.shadow.enabled = v,
    LayerStyleTab.outerGlow => fx.outerGlow.enabled = v,
    LayerStyleTab.innerGlow => fx.innerGlow.enabled = v,
    LayerStyleTab.bevel => fx.bevel.enabled = v,
    LayerStyleTab.colorOverlay => fx.colorOverlay.enabled = v,
  };
}

/// Opens Layer style over the interface. Changes apply live; the whole
/// session is one undo step.
Future<void> showLayerStyleDialog(
  BuildContext context,
  EditorController c,
  PhotoLayer layer,
) => showLiveSettingsDialog(
  context,
  c,
  title: 'Layer style · ${layer.name}',
  maxWidth: 520,
  content: LayerStyleEditor(controller: c, layer: layer),
);

/// Tabs (one per style, enabled ones highlighted) + the selected style's
/// settings.
class LayerStyleEditor extends StatefulWidget {
  const LayerStyleEditor({
    super.key,
    required this.controller,
    required this.layer,
  });

  final EditorController controller;
  final PhotoLayer layer;

  @override
  State<LayerStyleEditor> createState() => _LayerStyleEditorState();
}

class _LayerStyleEditorState extends State<LayerStyleEditor> {
  late LayerStyleTab _tab = LayerStyleTab.values.firstWhere(
    (t) => t.enabledIn(widget.layer.effects),
    orElse: () => LayerStyleTab.stroke,
  );
  bool _historyPushed = false;

  LayerEffects get fx => widget.layer.effects;

  void _changed(VoidCallback edit) {
    if (!_historyPushed) {
      widget.controller.pushHistory();
      _historyPushed = true;
    }
    setState(edit);
    widget.controller.notifyLayerPropertyChanged();
  }

  Widget _tabChip(BuildContext context, LayerStyleTab t) {
    final p = GlassScope.paletteOf(context);
    final selected = t == _tab;
    final on = t.enabledIn(fx);
    // Enabled styles glow in the accent colour (with a dot), the selected
    // tab is filled.
    final fill = selected
        ? p.activeFill
        : on
        ? p.accent.withValues(alpha: 0.18)
        : p.glassFill;
    final fg = selected ? Colors.white : (on ? p.accent : p.text);
    return Tooltip(
      message: on ? '${t.label} (on)' : t.label,
      child: InkWell(
        key: ValueKey('styleTab.${t.name}'),
        borderRadius: BorderRadius.circular(18),
        onTap: () => setState(() => _tab = t),
        child: AnimatedContainer(
          duration: Motion.quick,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: on ? p.accent : p.glassBorder,
              width: on ? 1.4 : 1,
            ),
            boxShadow: on
                ? [
                    BoxShadow(
                      color: p.accent.withValues(alpha: 0.35),
                      blurRadius: 10,
                    ),
                  ]
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(t.icon, size: 16, color: fg),
              const SizedBox(width: 6),
              Text(
                t.label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: on || selected
                      ? FontWeight.w700
                      : FontWeight.w500,
                  color: fg,
                ),
              ),
              if (on) ...[
                const SizedBox(width: 6),
                Icon(
                  AppIcons.checkCircle,
                  size: 14,
                  color: selected ? Colors.white : p.accent,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _slider(
    String label,
    double value,
    double min,
    double max,
    ValueChanged<double> set, {
    String suffix = '',
  }) => LabeledSlider(
    label: label,
    value: value.clamp(min, max),
    min: min,
    max: max,
    editable: true,
    format: (v) => '${v.round()}$suffix',
    onChanged: (v) => _changed(() => set(v)),
  );

  Widget _opacity(double value, ValueChanged<double> set) =>
      _slider('Opacity', value * 100, 0, 100, (v) => set(v / 100), suffix: '%');

  Widget _color(String label, int argb, ValueChanged<int> set) => ColorField(
    label: label,
    argb: argb,
    onChanged: (v) => _changed(() => set(v)),
  );

  List<Widget> _settings(BuildContext context) {
    switch (_tab) {
      case LayerStyleTab.stroke:
        final s = fx.stroke;
        return [
          _slider('Size', s.size, 1, 60, (v) => s.size = v),
          _opacity(s.opacity, (v) => s.opacity = v),
          _color('Stroke colour', s.color, (v) => s.color = v),
          const SizedBox(height: 6),
          GlassSegmented<StrokePosition>(
            value: s.position,
            onChanged: (v) => _changed(() => s.position = v),
            items: [
              for (final pos in StrokePosition.values)
                (
                  value: pos,
                  icon: switch (pos) {
                    StrokePosition.inside => AppIcons.strokeInside,
                    StrokePosition.center => AppIcons.strokeCenter,
                    StrokePosition.outside => AppIcons.strokeOutside,
                  },
                  label: pos.label,
                  showLabel: true,
                ),
            ],
          ),
        ];
      case LayerStyleTab.shadow:
        final s = fx.shadow;
        return [
          _slider('Blur', s.blur, 0, 60, (v) => s.blur = v),
          _opacity(s.opacity, (v) => s.opacity = v),
          _slider('Offset X', s.offsetX, -60, 60, (v) => s.offsetX = v),
          _slider('Offset Y', s.offsetY, -60, 60, (v) => s.offsetY = v),
          _color('Shadow colour', s.color, (v) => s.color = v),
        ];
      case LayerStyleTab.outerGlow:
        final g = fx.outerGlow;
        return [
          _slider('Size', g.size, 1, 80, (v) => g.size = v),
          _opacity(g.opacity, (v) => g.opacity = v),
          _color('Glow colour', g.color, (v) => g.color = v),
        ];
      case LayerStyleTab.innerGlow:
        final g = fx.innerGlow;
        return [
          _slider('Size', g.size, 1, 80, (v) => g.size = v),
          _slider('Choke', g.choke, 0, 100, (v) => g.choke = v, suffix: '%'),
          _opacity(g.opacity, (v) => g.opacity = v),
          _color('Glow colour', g.color, (v) => g.color = v),
        ];
      case LayerStyleTab.bevel:
        final b = fx.bevel;
        return [
          _slider('Size', b.size, 1, 60, (v) => b.size = v),
          _slider('Depth', b.depth, 1, 300, (v) => b.depth = v, suffix: '%'),
          _slider(
            'Light angle',
            b.angle,
            -180,
            180,
            (v) => b.angle = v,
            suffix: '°',
          ),
          const SizedBox(height: 6),
          GlassSegmented<bool>(
            value: b.down,
            onChanged: (v) => _changed(() => b.down = v),
            items: const [
              (
                value: false,
                icon: AppIcons.arrowUp,
                label: 'Up',
                showLabel: true,
              ),
              (
                value: true,
                icon: AppIcons.arrowDown,
                label: 'Down',
                showLabel: true,
              ),
            ],
          ),
          const SizedBox(height: 6),
          _color('Highlight', b.highlightColor, (v) => b.highlightColor = v),
          _slider(
            'Highlight opacity',
            b.highlightOpacity * 100,
            0,
            100,
            (v) => b.highlightOpacity = v / 100,
            suffix: '%',
          ),
          const SizedBox(height: 6),
          _color('Shadow', b.shadowColor, (v) => b.shadowColor = v),
          _slider(
            'Shadow opacity',
            b.shadowOpacity * 100,
            0,
            100,
            (v) => b.shadowOpacity = v / 100,
            suffix: '%',
          ),
        ];
      case LayerStyleTab.colorOverlay:
        final o = fx.colorOverlay;
        return [
          _color('Overlay colour', o.color, (v) => o.color = v),
          _opacity(o.opacity, (v) => o.opacity = v),
        ];
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final on = _tab.enabledIn(fx);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final t in LayerStyleTab.values) _tabChip(context, t),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: Text(
                _tab.label,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: p.text,
                ),
              ),
            ),
            Switch(
              key: const ValueKey('styleEnabled'),
              value: on,
              activeThumbColor: p.accent,
              onChanged: (v) => _changed(() => _tab.setEnabled(fx, v)),
            ),
          ],
        ),
        // settings stay editable while off: turning a style on keeps them
        AnimatedOpacity(
          duration: Motion.quick,
          opacity: on ? 1 : 0.55,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: _settings(context),
          ),
        ),
      ],
    );
  }
}
