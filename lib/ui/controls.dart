import 'package:material_ui/material_ui.dart';

import '../engine/blend.dart';

import 'package:glass_ui/glass_ui.dart';

import 'color_picker.dart';
import 'solo.dart';

/// Labelled slider row used across tool/layer/adjust panels. Inside a
/// [SoloHost] it stays on screen alone while it is dragged.
class LabeledSlider extends StatefulWidget {
  const LabeledSlider({
    super.key,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.format,
    this.divisions,
    this.stacked = false,
    this.editable = false,
    this.activeColor,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;
  final String Function(double)? format;
  final int? divisions;

  /// Label and value above the slider, which then gets the whole width.
  final bool stacked;

  /// The value can be typed in (tap it).
  final bool editable;

  /// Colour of the filled part of the track.
  final Color? activeColor;

  @override
  State<LabeledSlider> createState() => _LabeledSliderState();
}

class _LabeledSliderState extends State<LabeledSlider> {
  final _solo = GlobalKey<SoloState>();

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final w = widget;
    final text = w.format?.call(w.value) ?? w.value.toStringAsFixed(0);
    final label = Text(
      w.label,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: p.textMuted,
      ),
    );
    final slider = GlassSlider(
      value: w.value.clamp(w.min, w.max),
      min: w.min,
      max: w.max,
      divisions: w.divisions,
      activeColor: w.activeColor,
      onChanged: w.onChanged,
      onChangeStart: () => _solo.currentState?.begin(),
      onChangeEnd: () => _solo.currentState?.end(),
      magnetic: false,
    );
    final valueWidth = w.editable ? 60.0 : 52.0;
    final value = w.editable
        ? ValueField(
            label: w.label,
            text: text,
            onSubmitted: (v) => w.onChanged(v.clamp(w.min, w.max)),
          )
        : SizedBox(
            width: valueWidth,
            child: Text(text, textAlign: TextAlign.right, style: _valueStyle),
          );
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Solo(
        key: _solo,
        // alone over the picture: the slider and its value, no label
        copy: _layout(
          const SizedBox.shrink(),
          SoloShade(child: slider),
          SoloValue(text, width: valueWidth),
        ),
        child: _layout(label, slider, value),
      ),
    );
  }

  Widget _layout(Widget label, Widget slider, Widget value) => widget.stacked
      ? Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: label),
                value,
              ],
            ),
            slider,
          ],
        )
      : Row(
          children: [
            SizedBox(width: 92, child: label),
            Expanded(child: slider),
            value,
          ],
        );
}

const _valueStyle = TextStyle(
  fontSize: 12,
  fontFamily: kMonoFont,
  fontFamilyFallback: kMonoFallback,
);

/// A number that turns into a text field when tapped. Enter or a tap
/// elsewhere applies it; anything that is not a number is ignored.
class ValueField extends StatefulWidget {
  const ValueField({
    super.key,
    required this.label,
    required this.text,
    required this.onSubmitted,
  });

  final String label;
  final String text;
  final ValueChanged<double> onSubmitted;

  @override
  State<ValueField> createState() => _ValueFieldState();
}

class _ValueFieldState extends State<ValueField> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  bool _editing = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) _finish();
    });
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _start() {
    // "72%", "-15°" -> the number alone, selected
    final number = widget.text.replaceAll(RegExp(r'[^0-9.\-]'), '');
    _text.value = TextEditingValue(
      text: number,
      selection: TextSelection(baseOffset: 0, extentOffset: number.length),
    );
    setState(() => _editing = true);
    _focus.requestFocus();
  }

  void _finish() {
    if (!_editing || !mounted) return;
    setState(() => _editing = false);
    _focus.unfocus();
    final v = double.tryParse(_text.text.trim().replaceAll(',', '.'));
    if (v != null && v.isFinite) widget.onSubmitted(v);
  }

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final box = BoxDecoration(
      color: p.glassFill,
      borderRadius: BorderRadius.circular(9),
      border: Border.all(color: _editing ? p.accent : p.glassBorder),
    );
    return Container(
      key: ValueKey('value.${widget.label}'),
      width: 60,
      height: 32,
      alignment: Alignment.center,
      decoration: box,
      child: _editing
          ? TextField(
              controller: _text,
              focusNode: _focus,
              textAlign: TextAlign.center,
              style: _valueStyle.copyWith(color: p.text),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
                signed: true,
              ),
              textInputAction: TextInputAction.done,
              decoration: const InputDecoration.collapsed(hintText: ''),
              onSubmitted: (_) => _finish(),
              onTapOutside: (_) => _finish(),
            )
          : Semantics(
              button: true,
              label: '${widget.label}: type a value',
              child: InkWell(
                borderRadius: BorderRadius.circular(9),
                canRequestFocus: false,
                onTap: _start,
                child: Center(child: Text(widget.text, style: _valueStyle)),
              ),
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
