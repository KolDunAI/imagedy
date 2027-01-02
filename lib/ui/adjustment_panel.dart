import 'package:material_ui/material_ui.dart';

import '../engine/adjustments.dart';
import '../engine/color_grade.dart';
import '../model/document.dart';
import '../state/editor_controller.dart';

import 'package:glass_ui/glass_ui.dart';

import 'color_band_picker.dart';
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

enum _Section {
  tone('Tone', 'Light and colour of the whole picture', AppIcons.tone),
  colors('Colors', 'Each colour on its own', AppIcons.colorMix),
  grading(
    'Grading',
    'Colour of shadows, midtones and highlights',
    AppIcons.colorGrading,
  ),
  levels('Levels', 'Black and white points', AppIcons.levels),
  curves('Curves', 'Tone curve', AppIcons.curves);

  const _Section(this.label, this.tooltip, this.icon);
  final String label;
  final String tooltip;
  final IconData icon;

  bool changed(AdjustmentSettings s) => switch (this) {
    tone => !s.tone.isIdentity,
    colors => !s.colors.isIdentity,
    grading => !s.grading.isIdentity,
    levels => !s.levelsIdentity,
    curves => !s.curvesIdentity,
  };
}

/// Inline properties of an adjustment layer (replaces the old Adjust tab):
/// one layer type that carries every colour correction — tone, single
/// colours, grading by tonal range, levels and curves — and recolours all layers below it. Edits are live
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
  _Section _section = _Section.tone;
  ColorBand _band = ColorBand.red;
  OverlayEntry? _picker;
  ToneRange _range = ToneRange.shadows;
  CurvesAdjustment _curves = CurvesAdjustment();
  bool _draggingCurve = false;

  EditorController get c => widget.controller;

  /// Undo replaces the layer objects, so look the layer up again.
  PhotoLayer get layer => c.doc.layerById(widget.layer.id) ?? widget.layer;
  AdjustmentSettings get s => layer.adjustment!;

  void _edit(void Function(AdjustmentSettings s) fn) =>
      c.editAdjustment(layer, fn);

  @override
  void dispose() {
    _picker?.remove();
    super.dispose();
  }

  /// Hides the menu until a colour of the picture is tapped and then opens
  /// the group this colour belongs to.
  void _pickBand() {
    final below = compositeBelow(c.doc, layer.id);
    final toDoc = c.globalToDoc;
    if (below == null || toDoc == null || _picker != null) return;
    final tone = s.tone.clone();
    final hide = SoloHost.hiderOf(context);
    final entry = _picker = OverlayEntry(
      builder: (_) => ColorBandPicker(
        // the colours as they arrive at this step: tone comes first
        colorAt: (global) {
          final c = averageColor(below, toDoc(global));
          return c == null ? null : tone.apply(c);
        },
        onDone: (band) {
          _picker?.remove();
          _picker = null;
          hide?.call(false);
          if (band != null) setState(() => _band = band);
        },
      ),
    );
    hide?.call(true);
    Overlay.of(context).insert(entry);
  }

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
        Row(
          children: [
            for (final t in _Section.values)
              Expanded(
                child: _SectionTab(
                  key: ValueKey('adjustmentTab.${t.name}'),
                  section: t,
                  selected: t == _section,
                  changed: t.changed(s),
                  onTap: () => setState(() => _section = t),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        switch (_section) {
          _Section.tone => _tone(),
          _Section.colors => _colors(),
          _Section.grading => _grading(),
          _Section.levels => _levels(),
          _Section.curves => _curvesSection(),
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
    Color? color,
  }) => LabeledSlider(
    label: label,
    value: value,
    min: min,
    max: max,
    editable: true,
    activeColor: color,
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
          'Highlights',
          t.highlights,
          -1,
          1,
          (s, v) => s.tone.highlights = v,
        ),
        _slider('Shadows', t.shadows, -1, 1, (s, v) => s.tone.shadows = v),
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

  static Color _hueColor(double hue) {
    final (r, g, b) = hueToRgb(hue);
    return Color.from(alpha: 1, red: r, green: g, blue: b);
  }

  Widget _colors() {
    final p = GlassScope.paletteOf(context);
    final v = s.colors[_band];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            for (final b in ColorBand.values)
              Expanded(
                child: _ColorDot(
                  key: ValueKey('colorBand.${b.name}'),
                  label: b.label,
                  color: _hueColor(b.hue),
                  selected: b == _band,
                  changed: !s.colors[b].isIdentity,
                  onTap: () => setState(() => _band = b),
                ),
              ),
          ],
        ),
        _partHeader(
          _band.label,
          action: GlassButton(
            key: const ValueKey('pickColorBand'),
            icon: AppIcons.eyedropper,
            tooltip: 'Find the group of a colour in the picture',
            small: true,
            flat: true,
            onPressed: _pickBand,
          ),
          onReset: v.isIdentity
              ? null
              : () => _edit((s) => s.colors.bands[_band.index] = ColorShift()),
        ),
        _slider(
          'Hue',
          v.hue,
          -180,
          180,
          (s, x) => s.colors[_band].hue = x,
          decimals: 0,
          color: _hueColor((_band.hue + v.hue) % 360),
        ),
        _slider(
          'Saturation',
          v.saturation,
          0,
          2,
          (s, x) => s.colors[_band].saturation = x,
        ),
        _slider(
          'Brightness',
          v.brightness,
          -1,
          1,
          (s, x) => s.colors[_band].brightness = x,
        ),
        _slider(
          'Contrast',
          v.contrast,
          -1,
          1,
          (s, x) => s.colors[_band].contrast = x,
        ),
        Text(
          'Changes all ${_band.label.toLowerCase()} of the picture together.',
          style: TextStyle(fontSize: 11, color: p.textMuted),
        ),
      ],
    );
  }

  Widget _grading() {
    final p = GlassScope.paletteOf(context);
    final v = s.grading[_range];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            for (final r in ToneRange.values)
              Expanded(
                child: _ColorDot(
                  key: ValueKey('toneRange.${r.name}'),
                  label: r.label,
                  showLabel: true,
                  color: Color.lerp(
                    const [
                      Color(0xFF303030),
                      Color(0xFF808080),
                      Color(0xFFE8E8E8),
                    ][r.index],
                    _hueColor(s.grading[r].hue),
                    s.grading[r].saturation,
                  )!,
                  selected: r == _range,
                  changed: !s.grading[r].isIdentity,
                  onTap: () => setState(() => _range = r),
                ),
              ),
          ],
        ),
        _partHeader(
          _range.label,
          onReset: v.isIdentity
              ? null
              : () =>
                    _edit((s) => s.grading.ranges[_range.index] = RangeGrade()),
        ),
        _slider(
          'Hue',
          v.hue,
          0,
          360,
          (s, x) => s.grading[_range].hue = x,
          decimals: 0,
          color: _hueColor(v.hue % 360),
        ),
        _slider(
          'Saturation',
          v.saturation,
          0,
          1,
          (s, x) => s.grading[_range].saturation = x,
        ),
        _slider(
          'Brightness',
          v.brightness,
          -1,
          1,
          (s, x) => s.grading[_range].brightness = x,
        ),
        Text(
          'Hue is the colour of the tint, Saturation is how strong it is.',
          style: TextStyle(fontSize: 11, color: p.textMuted),
        ),
      ],
    );
  }

  Widget _partHeader(
    String text, {
    required VoidCallback? onReset,
    Widget? action,
  }) => Row(
    children: [
      Expanded(
        child: Text(
          text,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: GlassScope.paletteOf(context).text,
          ),
        ),
      ),
      ?action,
      GlassButton(
        icon: AppIcons.reset,
        tooltip: 'Reset $text',
        small: true,
        flat: true,
        onPressed: onReset,
      ),
    ],
  );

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

/// One kind of correction: icon with its name below, so that all of them fit
/// in one row on a phone. Sections that change the picture have a dot.
class _SectionTab extends StatelessWidget {
  const _SectionTab({
    super.key,
    required this.section,
    required this.selected,
    required this.changed,
    required this.onTap,
  });

  final _Section section;
  final bool selected;
  final bool changed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final ink = selected ? Colors.white : p.text;
    return Semantics(
      button: true,
      selected: selected,
      label: changed ? '${section.label}, changed' : section.label,
      excludeSemantics: true,
      onTap: onTap,
      child: Tooltip(
        message: section.tooltip,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: AnimatedContainer(
            duration: Motion.quick,
            height: 56,
            padding: const EdgeInsets.symmetric(horizontal: 2),
            decoration: BoxDecoration(
              color: selected
                  ? p.activeFill
                  : p.activeFill.withValues(alpha: 0),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(section.icon, size: 20, color: ink),
                const SizedBox(height: 2),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    section.label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: ink,
                    ),
                  ),
                ),
                const SizedBox(height: 3),
                Container(
                  width: 5,
                  height: 5,
                  decoration: BoxDecoration(
                    color: !changed
                        ? Colors.transparent
                        : selected
                        ? Colors.white
                        : p.accent,
                    shape: BoxShape.circle,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A round colour to choose what the sliders below change.
class _ColorDot extends StatelessWidget {
  const _ColorDot({
    super.key,
    required this.label,
    required this.color,
    required this.selected,
    required this.changed,
    required this.onTap,
    this.showLabel = false,
  });

  final String label;
  final bool showLabel;
  final Color color;
  final bool selected;

  /// Has settings of its own: marked with a dot below.
  final bool changed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    return Semantics(
      button: true,
      selected: selected,
      label: changed ? '$label, changed' : label,
      excludeSemantics: true,
      onTap: onTap,
      child: Tooltip(
        message: label,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: SizedBox(
            height: showLabel ? 62 : 48,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                AnimatedContainer(
                  duration: Motion.quick,
                  width: 30,
                  height: 30,
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: selected ? p.accent : Colors.transparent,
                      width: 2.5,
                    ),
                  ),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                      border: Border.all(color: p.glassBorder),
                    ),
                  ),
                ),
                if (showLabel)
                  Text(
                    label,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: selected ? p.text : p.textMuted,
                    ),
                  ),
                const SizedBox(height: 3),
                Container(
                  width: 5,
                  height: 5,
                  decoration: BoxDecoration(
                    color: changed ? p.accent : Colors.transparent,
                    shape: BoxShape.circle,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
