import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:glass_ui/glass_ui.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import '../engine/filters.dart';
import '../engine/selection.dart';
import '../model/document.dart' show cropWindow;
import '../state/editor_controller.dart';
import 'controls.dart';
import 'app_icons.dart';

/// Settings of a filter with a live preview. Returns the settings to apply,
/// or null when cancelled.
Future<FilterSettings?> showFilterDialog(
  BuildContext context,
  EditorController c,
  FilterKind kind,
) => showDialog<FilterSettings>(
  context: context,
  builder: (_) => _FilterDialog(controller: c, kind: kind),
);

/// Radius for frequency separation, with a preview of the tone layer.
Future<double?> showSeparationDialog(
  BuildContext context,
  EditorController c,
) async => (await showDialog<FilterSettings>(
  context: context,
  builder: (_) => _FilterDialog(
    controller: c,
    kind: FilterKind.blur,
    title: 'Frequency separation',
    hint:
        'The preview shows the Tone layer. Raise the radius until skin '
        'texture is gone but shapes are still clear. The detail goes to the '
        'Texture layer.',
    maxRadius: 40,
    wholeLayer: true,
  ),
))?.radius;

class _FilterDialog extends StatefulWidget {
  const _FilterDialog({
    required this.controller,
    required this.kind,
    this.title,
    this.hint,
    this.maxRadius = 80,
    this.wholeLayer = false,
  });
  final String? title;
  final String? hint;
  final double maxRadius;
  final bool wholeLayer;
  final EditorController controller;
  final FilterKind kind;

  @override
  State<_FilterDialog> createState() => _FilterDialogState();
}

class _FilterDialogState extends State<_FilterDialog> {
  /// Side of the previewed part, in document pixels: shown 1:1 or larger, as
  /// noise and sharpness cannot be judged on a reduced picture.
  static const _side = 320;

  late FilterSettings _settings = switch (widget.kind) {
    FilterKind.blur => const FilterSettings(kind: FilterKind.blur),
    FilterKind.denoise => const FilterSettings(kind: FilterKind.denoise),
    FilterKind.sharpen => const FilterSettings(
      kind: FilterKind.sharpen,
      radius: 2,
    ),
  };

  late final Size _doc;
  late Offset _centre;
  late img.Image _part;
  SelectionMask? _partSelection;
  Uint8List? _before, _after;
  bool _showBefore = false;
  Timer? _debounce;
  int _run = 0;

  @override
  void initState() {
    super.initState();
    final c = widget.controller;
    _doc = Size(c.doc.width.toDouble(), c.doc.height.toDouble());
    _centre = c.selection?.bounds?.center ?? _doc.center(Offset.zero);
    _cut();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  /// Takes the previewed part around [_centre] out of the layer.
  void _cut() {
    final c = widget.controller;
    final w = math.min(_side, c.doc.width), h = math.min(_side, c.doc.height);
    final x = (_centre.dx - w / 2).round().clamp(0, c.doc.width - w);
    final y = (_centre.dy - h / 2).round().clamp(0, c.doc.height - h);
    _centre = Offset(x + w / 2, y + h / 2);
    _part = cropWindow(c.activeLayer!.image, 0, 0, x, y, w, h);
    _partSelection = null;
    if (c.hasSelection && !widget.wholeLayer) {
      final mask = SelectionMask(w, h);
      for (var yy = 0; yy < h; yy++) {
        for (var xx = 0; xx < w; xx++) {
          mask.alpha[yy * w + xx] = c.selection!.alphaAt(x + xx, y + yy);
        }
      }
      _partSelection = mask;
    }
    _before = img.encodePng(_part, level: 1);
    _after = null;
    _refresh();
  }

  void _refresh() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 120), () async {
      final run = ++_run;
      final result = await applyFilterInBackground(
        _part,
        _settings,
        selection: _partSelection,
      );
      if (!mounted || run != _run) return;
      setState(() => _after = img.encodePng(result, level: 1));
    });
  }

  void _set(FilterSettings s) {
    setState(() => _settings = s);
    _refresh();
  }

  Widget _slider(
    String label,
    double value,
    double min,
    double max,
    FilterSettings Function(double) change, {
    bool percent = false,
  }) => LabeledSlider(
    label: label,
    value: value,
    min: min,
    max: max,
    format: (v) =>
        percent ? '${(v * 100).round()}%' : v.toStringAsFixed(v < 10 ? 1 : 0),
    onChanged: (v) => _set(change(v)),
  );

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final s = _settings;
    final shown = _showBefore ? _before : _after ?? _before;
    return GlassDialog(
      title: Text(widget.title ?? filterTitle(widget.kind)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: SizedBox.square(
              dimension: 260,
              child: GestureDetector(
                key: const ValueKey('filterPreview'),
                onPanUpdate: (d) => _centre -= d.delta,
                onPanEnd: (_) => setState(_cut),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: Image.memory(
                    shown!,
                    fit: BoxFit.contain,
                    gaplessPlayback: true,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  widget.hint != null
                      ? widget.hint!
                      : widget.controller.hasSelection
                      ? 'Acts inside the selection. Drag to look elsewhere.'
                      : 'Acts on the whole layer. Drag to look elsewhere.',
                  style: TextStyle(fontSize: 12.5, color: p.textMuted),
                ),
              ),
              GlassButton(
                icon: AppIcons.compare,
                label: 'Before',
                tooltip: 'Show the picture without the filter',
                small: true,
                active: _showBefore,
                onPressed: () => setState(() => _showBefore = !_showBefore),
              ),
            ],
          ),
          const SizedBox(height: 10),
          switch (widget.kind) {
            FilterKind.blur => _slider(
              'Radius',
              s.radius,
              0.5,
              widget.maxRadius,
              (v) => s.copyWith(radius: v),
            ),
            FilterKind.sharpen => Column(
              children: [
                _slider(
                  'Amount',
                  s.amount,
                  0,
                  1,
                  (v) => s.copyWith(amount: v),
                  percent: true,
                ),
                _slider(
                  'Radius',
                  s.radius,
                  0.5,
                  20,
                  (v) => s.copyWith(radius: v),
                ),
              ],
            ),
            FilterKind.denoise => Column(
              children: [
                _slider(
                  'Grain',
                  s.amount,
                  0,
                  1,
                  (v) => s.copyWith(amount: v),
                  percent: true,
                ),
                _slider(
                  'Colour specks',
                  s.colorAmount,
                  0,
                  1,
                  (v) => s.copyWith(colorAmount: v),
                  percent: true,
                ),
              ],
            ),
          },
        ],
      ),
      actions: [
        GlassTextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        GlassTextButton(
          primary: true,
          onPressed: () => Navigator.pop(context, _settings),
          child: const Text('Apply'),
        ),
      ],
    );
  }
}

String filterTitle(FilterKind kind) => switch (kind) {
  FilterKind.blur => 'Blur',
  FilterKind.denoise => 'Reduce noise',
  FilterKind.sharpen => 'Sharpen',
};

/// Grow, shrink or soften the selection by a number of pixels.
Future<(SelectionChange, int)?> showSelectionEdgeDialog(BuildContext context) {
  var change = SelectionChange.grow;
  var amount = 6.0;
  return showDialog<(SelectionChange, int)>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => GlassDialog(
        title: const Text('Selection edge'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (value, label, icon) in const [
                  (SelectionChange.grow, 'Grow', AppIcons.selectionGrow),
                  (SelectionChange.shrink, 'Shrink', AppIcons.selectionShrink),
                  (SelectionChange.feather, 'Soften', AppIcons.selectionSoften),
                  (
                    SelectionChange.closeGaps,
                    'Close gaps',
                    AppIcons.selectionCloseGaps,
                  ),
                ])
                  GlassButton(
                    icon: icon,
                    label: label,
                    tooltip: label,
                    small: true,
                    active: change == value,
                    onPressed: () => setState(() => change = value),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            LabeledSlider(
              label: 'Pixels',
              value: amount,
              min: 1,
              max: 60,
              format: (v) => '${v.round()}',
              onChanged: (v) => setState(() => amount = v),
            ),
          ],
        ),
        actions: [
          GlassTextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          GlassTextButton(
            primary: true,
            onPressed: () => Navigator.pop(context, (change, amount.round())),
            child: const Text('Apply'),
          ),
        ],
      ),
    ),
  );
}
