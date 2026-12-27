import 'package:material_ui/material_ui.dart';

import '../engine/blend.dart';

import 'package:glass_ui/glass_ui.dart';

import 'color_picker.dart';

/// Labelled slider row used across tool/layer/adjust panels.
class LabeledSlider extends StatelessWidget {
  const LabeledSlider({
    super.key,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.format,
    this.divisions,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;
  final String Function(double)? format;
  final int? divisions;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          SizedBox(
            width: 92,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: p.textMuted,
              ),
            ),
          ),
          Expanded(
            child: GlassSlider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              divisions: divisions,
              onChanged: onChanged,
              magnetic: false,
            ),
          ),
          SizedBox(
            width: 52,
            child: Text(
              format?.call(value) ?? value.toStringAsFixed(0),
              textAlign: TextAlign.right,
              style: const TextStyle(
                fontSize: 12,
                fontFamily: kMonoFont,
                fontFamilyFallback: kMonoFallback,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Blend-mode dropdown (Photoshop mode list).
class BlendDropdown extends StatelessWidget {
  const BlendDropdown({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final BlendMode value;
  final ValueChanged<BlendMode> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    return Row(
      children: [
        SizedBox(
          width: 92,
          child: Text(
            'Blend',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: p.textMuted,
            ),
          ),
        ),
        Expanded(
          child: DropdownButtonHideUnderline(
            child: DropdownButton<BlendMode>(
              value: value,
              isExpanded: true,
              borderRadius: BorderRadius.circular(Dims.fieldRadius),
              dropdownColor: p.solidFill,
              style: TextStyle(color: p.text, fontSize: 13),
              items: [
                for (final m in BlendMode.values)
                  DropdownMenuItem(
                    value: m,
                    child: Text(m.label, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (m) {
                if (m != null) onChanged(m);
              },
            ),
          ),
        ),
      ],
    );
  }
}

/// A colour field: swatch + hex, tap opens the picker dialog.
class ColorField extends StatelessWidget {
  const ColorField({
    super.key,
    required this.label,
    required this.argb,
    required this.onChanged,
  });

  final String label;
  final int argb;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    return InkWell(
      borderRadius: BorderRadius.circular(Dims.fieldRadius),
      onTap: () async {
        final picked = await showArgbPickerDialog(context, argb, title: label);
        if (picked != null) onChanged(picked);
      },
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: p.glassFill,
          borderRadius: BorderRadius.circular(Dims.fieldRadius),
          border: Border.all(color: p.glassBorder),
        ),
        child: Row(
          children: [
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: Color(argb),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: p.glassBorder),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: p.text,
              ),
            ),
            const Spacer(),
            Text(
              '#${argb.toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}',
              style: const TextStyle(
                fontFamily: kMonoFont,
                fontFamilyFallback: kMonoFallback,
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Show the full colour picker in a glass dialog; returns ARGB or null.
Future<int?> showArgbPickerDialog(
  BuildContext context,
  int initial, {
  String title = 'Color',
}) async {
  var current = initial;
  final result = await showDialog<int>(
    context: context,
    builder: (ctx) => GlassDialog(
      title: Text(title),
      content: StatefulBuilder(
        builder: (ctx, setLocal) => ColorPickerPanel(
          argb: current,
          onChanged: (v) => setLocal(() => current = v),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(current),
          child: const Text('OK'),
        ),
      ],
    ),
  );
  return result;
}

/// Blend picker for groups: "Pass through" (default, the group is not
/// isolated) plus every regular blend mode (isolated group).
class GroupBlendDropdown extends StatelessWidget {
  const GroupBlendDropdown({
    super.key,
    required this.passThrough,
    required this.value,
    required this.onChanged,
  });

  final bool passThrough;
  final BlendMode value;
  final void Function(bool passThrough, BlendMode mode) onChanged;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    return Row(
      children: [
        SizedBox(
          width: 92,
          child: Text(
            'Blend',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: p.textMuted,
            ),
          ),
        ),
        Expanded(
          child: DropdownButtonHideUnderline(
            child: DropdownButton<BlendMode?>(
              value: passThrough ? null : value,
              isExpanded: true,
              borderRadius: BorderRadius.circular(Dims.fieldRadius),
              dropdownColor: p.solidFill,
              style: TextStyle(color: p.text, fontSize: 13),
              items: [
                const DropdownMenuItem<BlendMode?>(
                  value: null,
                  child: Text('Pass through'),
                ),
                for (final m in BlendMode.values)
                  DropdownMenuItem<BlendMode?>(
                    value: m,
                    child: Text(m.label, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (m) => onChanged(m == null, m ?? value),
            ),
          ),
        ),
      ],
    );
  }
}
