import 'dart:io' show Platform;

import 'package:material_ui/material_ui.dart';

import '../engine/paint_ops.dart';
import '../engine/selection.dart';
import '../state/brush_prefs.dart';
import '../state/editor_controller.dart';

import 'package:glass_ui/glass_ui.dart';

import 'controls.dart';

/// Contextual options for the active tool, plus foreground colour and
/// selection actions. Shown in the right panel (wide) or bottom sheet
/// (narrow) per the design guide's adaptive layout.
class ToolOptionsPanel extends StatelessWidget {
  const ToolOptionsPanel({super.key, required this.controller});

  final EditorController controller;

  EditorController get c => controller;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    return GlassEdgeScroll(
      axis: Axis.vertical,
      edgeStable: false,
      // the scroll clips: keep room for glows / shadows inside it
      padding: const EdgeInsets.fromLTRB(6, 6, 8, 12),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: wrapEdgeBlocks([
          Text(
            c.tool.label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: p.textMuted,
            ),
          ),
          const SizedBox(height: 6),
          _toolSpecific(context),
          const SizedBox(height: 14),
          if (c.hasSelection) ...[
            Text(
              'Selection',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: p.textMuted,
              ),
            ),
            const SizedBox(height: 6),
            LabeledSlider(
              label: 'Refine edges: band',
              value: c.refineBand,
              min: 0,
              max: 120,
              format: (v) => v <= 0
                  ? 'auto (${c.effectiveRefineBand} px)'
                  : '${v.round()} px',
              onChanged: c.setRefineBand,
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                _actionBtn(
                  context,
                  Icons.content_cut,
                  'Cut to new layer',
                  c.cutSelectionToNewLayer,
                ),
                _actionBtn(
                  context,
                  Icons.copy,
                  'Copy to new layer',
                  c.copySelectionToNewLayer,
                ),
                _actionBtn(
                  context,
                  Icons.delete_outline,
                  'Delete',
                  c.deleteSelection,
                ),
                _actionBtn(
                  context,
                  Icons.format_color_fill,
                  'Fill',
                  c.fillSelectionWithForeground,
                ),
                _actionBtn(
                  context,
                  Icons.swap_horiz,
                  'Invert',
                  c.invertSelection,
                ),
                _actionBtn(
                  context,
                  Icons.deselect,
                  'Deselect',
                  c.clearSelection,
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Cut/Copy create a full-canvas layer containing only the selected pixels.',
              style: TextStyle(fontSize: 11, color: p.textMuted),
            ),
          ] else
            Text(
              'No selection. Use a select tool or Select all.',
              style: TextStyle(fontSize: 12, color: p.textMuted),
            ),
        ], enabled: false),
      ),
    );
  }

  Widget _hint(GlassPalette p, String text) => Padding(
    padding: const EdgeInsets.only(top: 4),
    child: Text(text, style: TextStyle(fontSize: 11, color: p.textMuted)),
  );

  Widget _actionBtn(
    BuildContext context,
    IconData icon,
    String label,
    VoidCallback onPressed,
  ) {
    return GlassButton(
      icon: icon,
      tooltip: label,
      label: label,
      small: true,
      onPressed: onPressed,
    );
  }

  Widget _switch(
    GlassPalette p,
    String label,
    bool value,
    ValueChanged<bool> onChanged, {
    String? key,
  }) => Row(
    children: [
      Expanded(
        child: Text(label, style: TextStyle(fontSize: 13, color: p.text)),
      ),
      Switch(
        key: key == null ? null : ValueKey(key),
        value: value,
        onChanged: onChanged,
      ),
    ],
  );

  Widget _hardness() => LabeledSlider(
    label: 'Hardness',
    value: c.brushHardness * 100,
    min: 0,
    max: 100,
    format: (v) => '${v.round()}%',
    onChanged: (v) {
      c.brushHardness = v / 100;
      c.poke();
    },
  );

  Widget _toolSpecific(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    switch (c.tool) {
      case ToolType.brush:
      case ToolType.eraser:
      case ToolType.cloneStamp:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LabeledSlider(
              label: 'Size',
              value: c.brushSize,
              min: 1,
              max: 300,
              format: (v) => '${v.round()}',
              onChanged: (v) {
                c.brushSize = v;
                c.poke();
              },
            ),
            LabeledSlider(
              label: 'Opacity',
              value: c.brushOpacity * 100,
              min: 1,
              max: 100,
              format: (v) => '${v.round()}%',
              onChanged: (v) {
                c.brushOpacity = v / 100;
                c.poke();
              },
            ),
            if (c.tool == ToolType.cloneStamp) _hardness(),
            if (c.tool == ToolType.brush) ...[
              _hardness(),
              BlendDropdown(
                value: c.brushBlend,
                onChanged: (m) {
                  c.brushBlend = m;
                  c.poke();
                },
              ),
            ],
            if (c.tool == ToolType.cloneStamp)
              _switch(
                p,
                'Brush above the finger',
                BrushPrefs.instance.aboveFinger,
                (v) => c.setBrushPrefs((b) => b.aboveFinger = v),
                key: 'aboveFinger',
              ),
            _switch(
              p,
              'Pen pressure: size',
              BrushPrefs.instance.pressureSize,
              (v) => c.setBrushPrefs((b) => b.pressureSize = v),
              key: 'pressureSize',
            ),
            _switch(
              p,
              'Pen pressure: opacity',
              BrushPrefs.instance.pressureOpacity,
              (v) => c.setBrushPrefs((b) => b.pressureOpacity = v),
              key: 'pressureOpacity',
            ),
            _switch(
              p,
              'Pen tilt: wider brush',
              BrushPrefs.instance.tiltWidth,
              (v) => c.setBrushPrefs((b) => b.tiltWidth = v),
              key: 'tiltWidth',
            ),
            _switch(
              p,
              'Only the pen paints',
              BrushPrefs.instance.penOnly,
              (v) => c.setBrushPrefs((b) => b.penOnly = v),
              key: 'penOnly',
            ),
            _hint(
              p,
              c.tool == ToolType.cloneStamp
                  ? 'The pen button takes a new sample. The palm is ignored '
                        'while the pen is down.'
                  : 'The pen button picks a colour, the other end of the pen '
                        'erases. The palm is ignored while the pen is down.',
            ),
          ],
        );
      case ToolType.gradient:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            GlassSegmented<GradientKind>(
              value: c.gradientKind,
              onChanged: (v) {
                c.gradientKind = v;
                c.poke();
              },
              items: const [
                (
                  value: GradientKind.linear,
                  icon: Icons.gradient,
                  label: 'Linear',
                  showLabel: true,
                ),
                (
                  value: GradientKind.radial,
                  icon: Icons.circle_outlined,
                  label: 'Radial',
                  showLabel: true,
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: Text(
                    c.gradientPreset.name,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: p.text,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                GlassButton(
                  icon: Icons.swap_horiz,
                  tooltip: 'Reverse gradient',
                  small: true,
                  flat: true,
                  active: c.gradientReversed,
                  onPressed: () => c.setGradientReversed(!c.gradientReversed),
                ),
              ],
            ),
            const SizedBox(height: 6),
            GradientPresetGrid(controller: c),
            const SizedBox(height: 8),
            LabeledSlider(
              label: 'Opacity',
              value: c.gradientOpacity * 100,
              min: 1,
              max: 100,
              format: (v) => '${v.round()}%',
              onChanged: (v) {
                c.gradientOpacity = v / 100;
                c.poke();
              },
            ),
            BlendDropdown(
              value: c.gradientBlend,
              onChanged: (m) {
                c.gradientBlend = m;
                c.poke();
              },
            ),
            _hint(
              p,
              'The first presets use your primary / secondary colours (set '
              'them at the bottom of the tools dock). Drag on the canvas from '
              'start to end.',
            ),
          ],
        );
      case ToolType.fill:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LabeledSlider(
              label: 'Tolerance',
              value: c.wandTolerance,
              min: 0,
              max: 200,
              format: (v) => '${v.round()}',
              onChanged: (v) {
                c.wandTolerance = v;
                c.poke();
              },
            ),
            LabeledSlider(
              label: 'Opacity',
              value: c.brushOpacity * 100,
              min: 1,
              max: 100,
              format: (v) => '${v.round()}%',
              onChanged: (v) {
                c.brushOpacity = v / 100;
                c.poke();
              },
            ),
            BlendDropdown(
              value: c.brushBlend,
              onChanged: (m) {
                c.brushBlend = m;
                c.poke();
              },
            ),
            Text(
              'Tap an area to fill it. With a selection active, the fill stays inside it.',
              style: TextStyle(fontSize: 11, color: p.textMuted),
            ),
          ],
        );
      case ToolType.rectSelect:
      case ToolType.ellipseSelect:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _selectionOptions(context, includeCombine: true),
            _hint(
              p,
              'Shift adds, Alt subtracts, Shift+Alt intersects with the '
              'current selection.',
            ),
          ],
        );
      case ToolType.lassoSelect:
      case ToolType.polygonLasso:
      case ToolType.magneticLasso:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            GlassSegmented<ToolType>(
              value: c.tool,
              onChanged: c.setTool,
              items: const [
                (
                  value: ToolType.lassoSelect,
                  icon: Icons.gesture,
                  label: 'Lasso',
                  showLabel: true,
                ),
                (
                  value: ToolType.polygonLasso,
                  icon: Icons.polyline_outlined,
                  label: 'Polygon',
                  showLabel: true,
                ),
                (
                  value: ToolType.magneticLasso,
                  icon: Icons.attractions_outlined,
                  label: 'Magnetic',
                  showLabel: true,
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (c.tool == ToolType.magneticLasso) ...[
              LabeledSlider(
                label: 'Width',
                value: c.magneticWidth.toDouble(),
                min: 1,
                max: 40,
                format: (v) => '${v.round()}px',
                onChanged: (v) {
                  c.magneticWidth = v.round();
                  c.poke();
                },
              ),
              LabeledSlider(
                label: 'Frequency',
                value: c.magneticFrequency.toDouble(),
                min: 10,
                max: 150,
                format: (v) => '${v.round()}px',
                onChanged: (v) {
                  c.magneticFrequency = v.round();
                  c.poke();
                },
              ),
            ],
            _selectionOptions(context, includeCombine: true),
            _hint(p, switch (c.tool) {
              ToolType.polygonLasso =>
                'Click/tap to place corners. Close on the first point, '
                    'double-click or Enter. Backspace removes the last '
                    'corner, Esc cancels.',
              ToolType.magneticLasso =>
                'Click/tap at an edge, then move (or drag) along it: the '
                    'line snaps to the contour and drops anchors itself. '
                    'Click adds an anchor; close on the first point, '
                    'double-click or Enter. Backspace / Esc as polygon.',
              _ => 'Drag around an area; releasing closes the loop.',
            }),
          ],
        );
      case ToolType.wandSelect:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LabeledSlider(
              label: 'Tolerance',
              value: c.wandTolerance,
              min: 0,
              max: 200,
              format: (v) => '${v.round()}',
              onChanged: (v) {
                c.wandTolerance = v;
                c.poke();
              },
            ),
            _selectionOptions(context, includeCombine: true),
            Text(
              'Tap a pixel: neighbouring similar colours (touch-friendly, no precision needed) become the selection.',
              style: TextStyle(fontSize: 11, color: p.textMuted),
            ),
          ],
        );
      case ToolType.aiSelect:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  c.aiBusy
                      ? Icons.hourglass_top
                      : (c.aiReady ? Icons.check_circle : Icons.info_outline),
                  size: 18,
                  color: p.textMuted,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    c.aiStatus,
                    style: TextStyle(fontSize: 12, color: p.textMuted),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            if (c.aiBusy) const LinearProgressIndicator(),
            const SizedBox(height: 6),
            LabeledSlider(
              label: 'Smart tolerance',
              value: c.smartTolerance,
              min: 4,
              max: 180,
              format: (v) => '${v.round()}',
              onChanged: (v) {
                c.smartTolerance = v;
                c.poke();
              },
            ),
            _selectionOptions(context, includeCombine: true),
            const SizedBox(height: 8),
            _modelSelector(context),
            Text(
              'Tap an object to select it with the chosen model (local ONNX). '
              'If the model cannot run, a built-in smart region-growing '
              'fallback is used.',
              style: TextStyle(fontSize: 11, color: p.textMuted),
            ),
          ],
        );
      case ToolType.text:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Tap the canvas to place text. A dialog lets you type the text, pick size and toggle bold/italic. '
              'Text becomes its own layer and can be re-edited from the Layers panel.',
              style: TextStyle(fontSize: 12, color: p.textMuted),
            ),
          ],
        );
      case ToolType.none:
        return Text(
          'No tool: drag to pan, pinch or wheel to zoom. Pick a tool in the '
          'quick tools or the menu at the top.',
          style: TextStyle(fontSize: 12, color: p.textMuted),
        );
      case ToolType.eyedropper:
        return Text(
          'Tap any pixel to pick it as the primary colour; Alt+click '
          'picks the secondary colour. Sampling uses the flattened document.',
          style: TextStyle(fontSize: 12, color: p.textMuted),
        );
      case ToolType.crop:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Drag the frame edges or corners; they snap to the filled '
              'pixels and the canvas edges. Drag past the canvas to extend '
              'it. Drag outside the frame to draw a new one. Enter or a double '
              'tap off the picture applies, '
              'Esc resets. Aspect ratios are in the quick tools.',
              style: TextStyle(fontSize: 12, color: p.textMuted),
            ),
            const SizedBox(height: 8),
            _switch(
              p,
              'Delete cropped pixels',
              c.cropDeletePixels,
              c.setCropDeletePixels,
              key: 'opt.cropDelete',
            ),
            _switch(
              p,
              'AI fill of new empty areas',
              c.cropFillEmpty,
              c.setCropFillEmpty,
              key: 'opt.cropFill',
            ),
            if (c.cropRect != null)
              Text(
                '${c.cropRect!.width.round()} × ${c.cropRect!.height.round()} px',
                style: TextStyle(fontSize: 12, color: p.textMuted),
              ),
          ],
        );
      case ToolType.aiFill:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Select an area, then tap inside it (or press "Fill selection '
              'with AI"). Choose how to fill:',
              style: TextStyle(fontSize: 12, color: p.textMuted),
            ),
            const SizedBox(height: 6),
            GlassSegmented<FillEngine>(
              value: c.fillEngine,
              onChanged: c.setFillEngine,
              items: const [
                (
                  value: FillEngine.none,
                  icon: Icons.auto_fix_off,
                  label: 'Built-in',
                  showLabel: true,
                ),
                (
                  value: FillEngine.lama,
                  icon: Icons.auto_fix_normal,
                  label: 'LaMa (текстура)',
                  showLabel: true,
                ),
                (
                  value: FillEngine.stableDiffusion,
                  icon: Icons.auto_awesome,
                  label: 'Генерация (SD)',
                  showLabel: true,
                ),
              ],
            ),
            if (c.fillEngine == FillEngine.stableDiffusion) ...[
              const SizedBox(height: 8),
              TextField(
                decoration: const InputDecoration(
                  labelText: 'Prompt (optional)',
                  hintText: 'e.g. blue eye, cloudy sky',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                maxLines: 1,
                onChanged: c.setSdPrompt,
                style: const TextStyle(fontSize: 12),
              ),
              if (c.sdInitError != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    c.sdInitError!,
                    style: TextStyle(fontSize: 11, color: p.textMuted),
                  ),
                ),
            ],
            const SizedBox(height: 8),
            Text(
              'LaMa continues texture (208 MB download). Stable Diffusion '
              'generates new content (~2 GB download; Android: quantized '
              'ONNX). Without a model a quick built-in fill is used.',
              style: TextStyle(fontSize: 11, color: p.textMuted),
            ),
            if (c.fillBusy)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: LinearProgressIndicator(value: c.fillProgress),
              ),
            const SizedBox(height: 8),
            _modelSelector(context),
            const SizedBox(height: 8),
            _edgeRefinementPanel(context),
            if (c.refineBusy) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(value: c.refineProgress),
              const SizedBox(height: 4),
              Text(
                c.refineStatus,
                style: TextStyle(fontSize: 11, color: p.textMuted),
              ),
            ],
            if (c.selectionModel == SelectionModel.sam2 &&
                (Platform.isAndroid || Platform.isIOS))
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'SAM 2 на мобильном может работать несколько минут — '
                  'если долго нет результата, смените на MobileSAM.',
                  style: TextStyle(
                    fontSize: 11,
                    color: p.textMuted,
                    fontStyle: FontStyle.italic,
                  ),
                ),
              ),
          ],
        );
      case ToolType.autoRefineSelect:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Рисуйте базовую фигуру, после чего края автоматически '
              'уточнятся выбранной моделью.',
              style: TextStyle(fontSize: 12, color: p.textMuted),
            ),
            const SizedBox(height: 6),
            GlassSegmented<ToolType>(
              value: c.autoRefineShape,
              onChanged: c.setAutoRefineShape,
              items: [
                (
                  value: ToolType.rectSelect,
                  icon: Icons.rectangle,
                  label: 'Прямоугольник',
                  showLabel: true,
                ),
                (
                  value: ToolType.ellipseSelect,
                  icon: Icons.radio_button_checked,
                  label: 'Овал',
                  showLabel: true,
                ),
                (
                  value: ToolType.lassoSelect,
                  icon: Icons.loop,
                  label: 'Лассо',
                  showLabel: true,
                ),
              ],
            ),
            const SizedBox(height: 8),
            _modelSelector(context),
            const SizedBox(height: 8),
            _edgeRefinementPanel(context),
          ],
        );
      case ToolType.move:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _switch(
              p,
              'Snap to edges',
              c.moveSnap,
              c.setMoveSnap,
              key: 'opt.moveSnap',
            ),
            _switch(
              p,
              'AI fill of the hole left behind',
              c.fillVoidsAfterTransform,
              c.setFillVoidsAfterTransform,
              key: 'opt.fillVoids',
            ),
            const SizedBox(height: 4),
            Text(
              'Drag inside the frame to move pixels (selection or whole '
              'layer), corners to scale, top handle to rotate. '
              'Space+drag pans the canvas.',
              style: TextStyle(fontSize: 12, color: p.textMuted),
            ),
            const SizedBox(height: 8),
            Text(
              'Perspective',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: p.textMuted,
              ),
            ),
            const SizedBox(height: 4),
            GlassSegmented<bool>(
              value: c.perspectiveEnabled,
              onChanged: (v) => c.setPerspectiveEnabled(v),
              items: [
                (
                  value: false,
                  icon: Icons.crop_free,
                  label: 'Off',
                  showLabel: true,
                ),
                (
                  value: true,
                  icon: Icons.change_history,
                  label: 'On',
                  showLabel: true,
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              c.perspectiveEnabled
                  ? 'Corner handles warp freely (perspective).'
                  : 'Corners scale the frame; enable Perspective to warp freely.',
              style: TextStyle(fontSize: 11, color: p.textMuted),
            ),
            if (c.transformActive) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: GlassButton(
                      icon: Icons.check,
                      tooltip: 'Apply transform',
                      label: 'Apply',
                      small: true,
                      expand: true,
                      primary: true,
                      onPressed: () => c.commitTransform(),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: GlassButton(
                      icon: Icons.close,
                      tooltip: 'Cancel transform',
                      label: 'Cancel',
                      small: true,
                      expand: true,
                      onPressed: () => c.cancelTransform(),
                    ),
                  ),
                ],
              ),
            ],
          ],
        );
    }
  }

  Widget _selectionOptions(
    BuildContext context, {
    bool includeCombine = false,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (includeCombine) ...[
          GlassSegmented<SelectionCombine>(
            value: c.selectionCombine,
            onChanged: c.setSelectionCombine,
            items: const [
              (
                value: SelectionCombine.replace,
                icon: Icons.border_all,
                label: 'New',
                showLabel: true,
              ),
              (
                value: SelectionCombine.add,
                icon: Icons.add,
                label: 'Add',
                showLabel: true,
              ),
              (
                value: SelectionCombine.subtract,
                icon: Icons.remove,
                label: 'Sub',
                showLabel: true,
              ),
              (
                value: SelectionCombine.intersect,
                icon: Icons.crop_free,
                label: 'Inter',
                showLabel: true,
              ),
            ],
          ),
          const SizedBox(height: 6),
        ],
        LabeledSlider(
          label: 'Feather',
          value: c.featherRadius.toDouble(),
          min: 0,
          max: 50,
          format: (v) => '${v.round()}px',
          onChanged: (v) {
            c.featherRadius = v.round();
            c.poke();
          },
        ),
      ],
    );
  }

  /// Download the SAM 2 components (one time), then switch the segmenter to
  /// the now-ready SAM 2 session. Shows a progress dialog while downloading.
  Future<void> _downloadSam2(BuildContext context) async {
    c.sam2Downloading = true;
    try {
      final progress = ValueNotifier<double>(0);
      final nav = Navigator.of(context);
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => GlassDialog(
          title: const Text('Загрузка модели SAM 2…'),
          content: ValueListenableBuilder<double>(
            valueListenable: progress,
            builder: (_, v, _) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                LinearProgressIndicator(value: v > 0 ? v : null),
                const SizedBox(height: 8),
                Text('${(v * 130).round()} / 130 МБ'),
              ],
            ),
          ),
        ),
      );
      await c.downloadSam2Models(
        onProgress: (v) {
          progress.value = v;
        },
      );
      nav.pop();
      if (!context.mounted) return;
      await c.ensureSam2Ready();
    } finally {
      c.sam2Downloading = false;
    }
  }

  /// Model choice for selection / edge refinement: MobileSAM (fast,
  /// bundled), SAM 2 (accurate, download), or none (built-in fallback).
  Widget _modelSelector(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final items = <({SelectionModel value, IconData icon, String label})>[
      (
        value: SelectionModel.mobileSam,
        icon: Icons.smartphone,
        label: 'MobileSAM (быстро)',
      ),
      (
        value: SelectionModel.sam2,
        icon: Icons.auto_awesome,
        label: 'SAM 2 (точно)',
      ),
      (
        value: SelectionModel.none,
        icon: Icons.auto_fix_off,
        label: 'Без модели',
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GlassSegmented<SelectionModel>(
          value: c.selectionModel,
          onChanged: c.setSelectionModel,
          items: items
              .map(
                (e) => (
                  value: e.value,
                  icon: e.icon,
                  label: e.label,
                  showLabel: true,
                ),
              )
              .toList(),
        ),
        if (c.selectionModel == SelectionModel.sam2 &&
            !c.sam2Ready &&
            !c.sam2Downloading)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: GlassButton(
              icon: Icons.cloud_download,
              label: 'Скачать SAM 2 (~130 МБ)',
              small: true,
              expand: true,
              tooltip:
                  'Скачать компоненты SAM 2 Hiera Base+ (один раз, '
                  'затем офлайн)',
              onPressed: () => _downloadSam2(context),
            ),
          ),
        if (c.sam2Downloading)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: LinearProgressIndicator(),
          ),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            c.sam2Status,
            style: TextStyle(fontSize: 11, color: p.textMuted),
          ),
        ),
      ],
    );
  }

  /// Edge refinement controls — shown first (prominently) for every
  /// selection tool.
  Widget _edgeRefinementPanel(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Уточнение краев',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: p.textMuted,
          ),
        ),
        const SizedBox(height: 6),
        LabeledSlider(
          label: 'Полоса уточнения',
          value: c.refineBand,
          min: 0,
          max: 120,
          format: (v) =>
              v <= 0 ? 'авто (${c.effectiveRefineBand} px)' : '${v.round()} px',
          onChanged: (v) {
            c.setRefineBand(v);
            c.poke();
          },
        ),
        const SizedBox(height: 8),
        if (c.hasSelection && !c.fillBusy && !c.refineBusy)
          GlassButton(
            icon: Icons.auto_fix_normal,
            tooltip:
                'Уточнить границы выделения через ${c.selectionModel == SelectionModel.sam2 ? 'SAM 2' : 'MobileSAM'}',
            label: 'Уточнить края',
            small: true,
            expand: true,
            onPressed: c.aiRefineSelection,
          ),
        if (c.refineLastEngine != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              'Готово: ${c.refineLastEngine}',
              style: TextStyle(fontSize: 11, color: p.textMuted),
            ),
          ),
        if (c.refineBusy) ...[
          const SizedBox(height: 8),
          LinearProgressIndicator(value: c.refineProgress),
          const SizedBox(height: 4),
          Text(
            c.refineStatus,
            style: TextStyle(fontSize: 11, color: p.textMuted),
          ),
        ],
      ],
    );
  }
}

/// Grid of gradient preset swatches; the dynamic ones are rendered with
/// the current primary / secondary colours.
class GradientPresetGrid extends StatelessWidget {
  const GradientPresetGrid({super.key, required this.controller});

  final EditorController controller;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final c = controller;
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (var i = 0; i < EditorController.gradientPresets.length; i++)
          Builder(
            builder: (context) {
              final preset = EditorController.gradientPresets[i];
              final selected = i == c.gradientPresetIndex;
              final stops = c.stopsFor(preset, reversed: false);
              return Tooltip(
                message: preset.name,
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => c.setGradientPreset(i),
                  child: Container(
                    width: 52,
                    height: 30,
                    padding: const EdgeInsets.all(2),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: selected ? p.accent : p.glassBorder,
                        width: selected ? 2 : 1,
                      ),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(7),
                      child: CustomPaint(painter: GradientSwatchPainter(stops)),
                    ),
                  ),
                ),
              );
            },
          ),
      ],
    );
  }
}

/// Paints a horizontal gradient preview over a checkerboard.
class GradientSwatchPainter extends CustomPainter {
  GradientSwatchPainter(this.stops);
  final List<GradientStop> stops;

  @override
  void paint(Canvas canvas, Size size) {
    const cell = 5.0;
    final light = Paint()..color = const Color(0xFFD5D9DE);
    final dark = Paint()..color = const Color(0xFFA9AFB7);
    for (var y = 0.0; y < size.height; y += cell) {
      for (var x = 0.0; x < size.width; x += cell) {
        final even = ((x / cell).floor() + (y / cell).floor()).isEven;
        canvas.drawRect(Rect.fromLTWH(x, y, cell, cell), even ? light : dark);
      }
    }
    final sorted = List<GradientStop>.of(stops)
      ..sort((a, b) => a.pos.compareTo(b.pos));
    if (sorted.isEmpty) return;
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          colors: [for (final s in sorted) Color(s.argb)],
          stops: [for (final s in sorted) s.pos.clamp(0.0, 1.0)],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(GradientSwatchPainter old) {
    if (old.stops.length != stops.length) return true;
    for (var i = 0; i < stops.length; i++) {
      if (old.stops[i] != stops[i]) return true;
    }
    return false;
  }
}
