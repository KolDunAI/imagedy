import 'package:material_ui/material_ui.dart';

import '../state/editor_controller.dart';

import 'package:glass_ui/glass_ui.dart';

import 'color_picker.dart';
import 'app_icons.dart';
import 'controls.dart' show showArgbPickerDialog;

/// Photoshop-style two-colour swatch pinned at the bottom of the tools
/// dock: primary (front, top-left) over secondary (back, bottom-right),
/// a swap arrow (X) and a reset-to-black/white control (D).
///
/// Touch friendly: tap a swatch = picker for that colour, double tap =
/// swap the colours, press and hold = one picker with Primary / Secondary
/// tabs.
class ColorSwatches extends StatelessWidget {
  const ColorSwatches({super.key, required this.controller});

  final EditorController controller;

  static const double width = 44;
  static const double height = 50;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final c = controller;
    Widget swatch(int argb, String tip, VoidCallback onTap, bool primary) =>
        Tooltip(
          message: tip,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            onDoubleTap: c.swapColors,
            onLongPress: () => _pickBoth(context, primary ? 0 : 1),
            child: Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                color: Color(argb),
                borderRadius: BorderRadius.circular(7),
                border: Border.all(
                  color: p.text.withValues(alpha: 0.55),
                  width: 1.4,
                ),
                boxShadow: const [
                  BoxShadow(color: Color(0x33000000), blurRadius: 3),
                ],
              ),
            ),
          ),
        );

    Future<void> pick(bool primary) async {
      final current = primary ? c.foregroundArgb : c.backgroundArgb;
      final picked = await showArgbPickerDialog(
        context,
        current,
        title: primary ? 'Primary colour' : 'Secondary colour',
      );
      if (picked == null) return;
      if (primary) {
        c.setPrimaryColor(picked);
      } else {
        c.setSecondaryColor(picked);
      }
    }

    return SizedBox(
      width: width,
      height: height,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // Secondary (behind).
          Positioned(
            left: 16,
            top: 20,
            child: swatch(
              c.backgroundArgb,
              'Secondary colour — tap: change · double tap: swap · '
              'hold: both colours',
              () => pick(false),
              false,
            ),
          ),
          // Primary (front).
          Positioned(
            left: 2,
            top: 6,
            child: swatch(
              c.foregroundArgb,
              'Primary colour — tap: change · double tap: swap · '
              'hold: both colours',
              () => pick(true),
              true,
            ),
          ),
          // Swap (X).
          Positioned(
            right: -2,
            top: -2,
            child: _MiniButton(
              tooltip: 'Swap colours',
              onTap: c.swapColors,
              child: Icon(AppIcons.swap, size: 15, color: p.text),
            ),
          ),
          // Reset to black / white (D).
          Positioned(
            left: -2,
            bottom: -2,
            child: _MiniButton(
              tooltip: 'Default black / white',
              onTap: c.colorsAreDefault ? null : c.resetColors,
              child: SizedBox(
                width: 13,
                height: 13,
                child: Stack(
                  children: [
                    Positioned(
                      right: 0,
                      bottom: 0,
                      child: _mini(const Color(0xFFFFFFFF), p),
                    ),
                    Positioned(
                      left: 0,
                      top: 0,
                      child: _mini(const Color(0xFF000000), p),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _pickBoth(BuildContext context, int tab) async {
    final c = controller;
    final r = await showDualColorPicker(
      context,
      primary: c.foregroundArgb,
      secondary: c.backgroundArgb,
      initialTab: tab,
    );
    if (r == null) return;
    c.setPrimaryColor(r.$1);
    c.setSecondaryColor(r.$2);
  }

  Widget _mini(Color color, GlassPalette p) => Container(
    width: 8,
    height: 8,
    decoration: BoxDecoration(
      color: color,
      border: Border.all(color: p.textMuted, width: 0.8),
    ),
  );
}

class _MiniButton extends StatelessWidget {
  const _MiniButton({
    required this.tooltip,
    required this.onTap,
    required this.child,
  });

  final String tooltip;
  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        canRequestFocus: false,
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Opacity(
          opacity: onTap == null ? 0.45 : 1,
          child: Padding(padding: const EdgeInsets.all(3), child: child),
        ),
      ),
    );
  }
}

/// Picker for both colours at once: tabs "Primary" / "Secondary" over one
/// HSV picker. Returns (primary, secondary) or null when cancelled.
Future<(int, int)?> showDualColorPicker(
  BuildContext context, {
  required int primary,
  required int secondary,
  int initialTab = 0,
}) {
  var colors = [primary, secondary];
  var tab = initialTab;
  return showDialog<(int, int)>(
    context: context,
    builder: (ctx) => GlassDialog(
      title: const Text('Colours'),
      content: StatefulBuilder(
        builder: (ctx, setLocal) {
          final p = GlassScope.paletteOf(ctx);
          Widget dot(int argb) => Container(
            width: 14,
            height: 14,
            decoration: BoxDecoration(
              color: Color(argb),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: p.text.withValues(alpha: 0.5)),
            ),
          );
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: GlassSegmented<int>(
                      value: tab,
                      onChanged: (v) => setLocal(() => tab = v),
                      items: const [
                        (
                          value: 0,
                          icon: AppIcons.solidSquare,
                          label: 'Primary',
                          showLabel: true,
                        ),
                        (
                          value: 1,
                          icon: AppIcons.outlineSquare,
                          label: 'Secondary',
                          showLabel: true,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  dot(colors[0]),
                  const SizedBox(width: 4),
                  dot(colors[1]),
                  GlassButton(
                    icon: AppIcons.swap,
                    tooltip: 'Swap colours',
                    small: true,
                    flat: true,
                    onPressed: () =>
                        setLocal(() => colors = [colors[1], colors[0]]),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ColorPickerPanel(
                // new picker state per tab / swap
                key: ValueKey('dual$tab${colors[tab]}'),
                argb: colors[tab],
                onChanged: (v) => colors[tab] = v,
              ),
            ],
          );
        },
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop((colors[0], colors[1])),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}
