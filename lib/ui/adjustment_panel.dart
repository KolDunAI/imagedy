import 'package:material_ui/material_ui.dart';

import '../engine/adjustments.dart';
import '../model/document.dart';
import '../state/editor_controller.dart';

import 'package:glass_ui/glass_ui.dart';

import 'controls.dart';
import 'curves_editor.dart';
import 'solo.dart';
import 'app_icons.dart';

/// Opens the settings of an adjustment layer over the picture.
Future<void> showAdjustmentDialog(
  BuildContext context,
  EditorController c,
  PhotoLayer layer,
) => showLiveSettingsDialog(
  context,
  c,
  title: layer.name,
  content: AdjustmentProperties(controller: c, layer: layer),
);

/// Inline properties of an adjustment layer (replaces the old Adjust tab):
/// one layer type that carries every colour correction — tone/colour,
/// levels and curves — and recolours all layers below it. Edits are live
/// and undoable (one history step per editing session).
class AdjustmentProperties extends StatefulWidget {
  const AdjustmentProperties({
    super.key,
    required this.controller,
    required this.layer,
    this.compact = false,
  });

  final EditorController controller;
  final PhotoLayer layer;

  /// Narrow layout: shorter curve box.
  final bool compact;

  @override
  State<AdjustmentProperties> createState() => _AdjustmentPropertiesState();
}

class _AdjustmentPropertiesState extends State<AdjustmentProperties> {
  int _section = 0; // 0 tone, 1 levels, 2 curves
  CurvesAdjustment _curves = CurvesAdjustment();
  bool _draggingCurve = false;

  EditorController get c => widget.controller;

  /// Undo replaces the layer objects, so look the layer up again.
  PhotoLayer get layer => c.doc.layerById(widget.layer.id) ?? widget.layer;
  AdjustmentSettings get s => layer.adjustment!;

  void _edit(void Function(AdjustmentSettings s) fn) =>
      c.editAdjustment(layer, fn);

  /// Follows the controller: in a dialog nothing else rebuilds it.
  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: c, builder: (context, _) => _body(context));

  Widget _body(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    if (layer.adjustment == null) return const SizedBox.shrink();
    // The curve editor works on a private copy (it mutates its points);
    // re-sync from the layer whenever no drag is running (undo, reset…).
    if (!_draggingCurve) _curves = s.curves.clone();
    String sectionLabel(String text, bool changed) =>
        changed ? '$text •' : text;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Icon(AppIcons.adjustment, size: 18, color: p.accent),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                'Adjustment · affects all layers below',
                style: TextStyle(fontSize: 12, color: p.textMuted),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            GlassButton(
              icon: AppIcons.reset,
              tooltip: 'Reset all corrections',
              small: true,
              flat: true,
              onPressed: s.isIdentity ? null : () => c.resetAdjustment(layer),
            ),
          ],
        ),
        const SizedBox(height: 6),
        GlassSegmented<int>(
          value: _section,
          onChanged: (v) => setState(() => _section = v),
          items: [
            (
              value: 0,
              icon: AppIcons.tone,
              label: sectionLabel('Tone', !s.tone.isIdentity),
              showLabel: true,
            ),
            (
              value: 1,
              icon: AppIcons.levels,
              label: sectionLabel('Levels', !s.levelsIdentity),
              showLabel: true,
            ),
            (
              value: 2,
              icon: AppIcons.curves,
              label: sectionLabel('Curves', !s.curvesIdentity),
              showLabel: true,
            ),
          ],
        ),
        const SizedBox(height: 8),
        switch (_section) {
          0 => _tone(),
          1 => _levels(),
          _ => _curvesSection(),
        },
      ],
    );
  }

  Widget _slider(
    String label,
    double value,
    double min,
    double max,
    void Function(AdjustmentSettings s, double v) apply, {
    int decimals = 2,
  }) => LabeledSlider(
    label: label,
    value: value,
    min: min,
    max: max,
    editable: true,
    format: (v) => decimals == 0 ? '${v.round()}' : v.toStringAsFixed(decimals),
    onChanged: (v) => _edit((s) => apply(s, v)),
  );

  Widget _tone() {
    final t = s.tone;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _slider('Exposure', t.exposure, -2, 2, (s, v) => s.tone.exposure = v),
        _slider(
          'Brightness',
          t.brightness,
          -1,
          1,
          (s, v) => s.tone.brightness = v,
        ),
        _slider('Contrast', t.contrast, -1, 1, (s, v) => s.tone.contrast = v),
        _slider(
          'Saturation',
          t.saturation,
          0,
          2,
          (s, v) => s.tone.saturation = v,
        ),
        _slider('Hue', t.hue, -180, 180, (s, v) => s.tone.hue = v, decimals: 0),
        _slider(
          'Temperature',
          t.temperature,
          -1,
          1,
          (s, v) => s.tone.temperature = v,
        ),
        _slider('Tint', t.tint, -1, 1, (s, v) => s.tone.tint = v),
      ],
    );
  }

  Widget _levels() {
    final l = s.levels;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _slider('Input black', l.inBlack.toDouble(), 0, 250, (s, v) {
          s.levels.inBlack = v.round().clamp(0, 250);
          if (s.levels.inWhite <= s.levels.inBlack) {
            s.levels.inWhite = s.levels.inBlack + 1;
          }
        }, decimals: 0),
        _slider('Input white', l.inWhite.toDouble(), 5, 255, (s, v) {
          s.levels.inWhite = v.round().clamp(s.levels.inBlack + 1, 255);
        }, decimals: 0),
        _slider('Gamma', l.gamma, 0.1, 3, (s, v) => s.levels.gamma = v),
      ],
    );
  }

  Widget _curvesSection() {
    final p = GlassScope.paletteOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: widget.compact ? 150 : 200,
          child: CurvesEditor(
            value: _curves,
            onChanged: () => _edit((s) => s.curves = _curves.clone()),
            onDragActiveChanged: (v) => _draggingCurve = v,
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final name in const [
              'S-Curve',
              'Contrast',
              'Fade',
              'Lift shadows',
              'Linear',
            ])
              GlassButton(
                icon: AppIcons.curves,
                tooltip: 'Curve preset: $name',
                label: name,
                small: true,
                onPressed: () =>
                    _edit((s) => s.curves = CurvesAdjustment.preset(name)),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'Tap to add a point, drag to move, double-tap a point to remove it.',
          style: TextStyle(fontSize: 11, color: p.textMuted),
        ),
      ],
    );
  }
}
