import 'dart:math' as math;

import 'package:glass_ui/glass_ui.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import '../engine/blend.dart' show Rgba;
import '../engine/color_grade.dart';

/// Colour of [image] around [at] (5×5 pixels, so that noise does not
/// decide), or null outside of it and where it is transparent.
Rgba? averageColor(img.Image image, Offset at) {
  final cx = at.dx.floor(), cy = at.dy.floor();
  if (cx < 0 || cy < 0 || cx >= image.width || cy >= image.height) return null;
  double r = 0, g = 0, b = 0, a = 0;
  for (var y = math.max(0, cy - 2); y <= cy + 2 && y < image.height; y++) {
    for (var x = math.max(0, cx - 2); x <= cx + 2 && x < image.width; x++) {
      final p = image.getPixel(x, y);
      r += p.r * p.a;
      g += p.g * p.a;
      b += p.b * p.a;
      a += p.a;
    }
  }
  if (a == 0) return null;
  return (r: (r / a).round(), g: (g / a).round(), b: (b / a).round(), a: 255);
}

/// Lies over the whole window while a colour group is picked in the picture.
/// The group under the finger is shown above it; letting go chooses it.
class ColorBandPicker extends StatefulWidget {
  const ColorBandPicker({
    super.key,
    required this.colorAt,
    required this.onDone,
  });

  /// Colour at a point of the window, null beside the picture.
  final Rgba? Function(Offset global) colorAt;

  /// The chosen group, or null when cancelled.
  final ValueChanged<ColorBand?> onDone;

  @override
  State<ColorBandPicker> createState() => _ColorBandPickerState();
}

class _ColorBandPickerState extends State<ColorBandPicker> {
  Offset? _at;
  Rgba? _color;
  int? _pointer;

  void _look(PointerEvent e) => setState(() {
    _at = e.localPosition;
    _color = widget.colorAt(e.position);
  });

  void _up(PointerUpEvent e) {
    if (e.pointer != _pointer) return;
    _pointer = null;
    final c = _color;
    final band = c == null ? null : ColorMixer.bandOf(c);
    // a grey or a miss: let the user try again
    if (band != null) widget.onDone(band);
  }

  @override
  Widget build(BuildContext context) {
    final c = _color;
    final at = _at;
    return LayoutBuilder(
      builder: (context, box) => Stack(
        children: [
          Positioned.fill(
            child: Listener(
              key: const ValueKey('colorBandPicker'),
              behavior: HitTestBehavior.opaque,
              onPointerDown: (e) {
                if (_pointer != null) return;
                _pointer = e.pointer;
                _look(e);
              },
              onPointerMove: (e) {
                if (e.pointer == _pointer) _look(e);
              },
              onPointerUp: _up,
              onPointerCancel: (e) {
                if (e.pointer == _pointer) _pointer = null;
              },
            ),
          ),
          if (at != null)
            Positioned(
              left: (at.dx - 80).clamp(8.0, math.max(8.0, box.maxWidth - 168)),
              top: math.max(8, at.dy - 96),
              width: 160,
              child: IgnorePointer(
                child: Center(
                  child: _Chip(
                    color: c,
                    text: c == null
                        ? 'Not the picture'
                        : ColorMixer.bandOf(c)?.label ?? 'Grey: no colour',
                  ),
                ),
              ),
            ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 24,
            child: SafeArea(
              child: Center(
                child: _Chip(
                  text: 'Tap a colour in the picture',
                  action: FilledButton(
                    onPressed: () => widget.onDone(null),
                    child: const Text('Cancel'),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.text, this.color, this.action});

  final String text;
  final Rgba? color;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final c = color;
    return Material(
      type: MaterialType.transparency,
      child: GlassCard(
        radius: 26,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (c != null) ...[
              Container(
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  color: Color.fromARGB(255, c.r, c.g, c.b),
                  shape: BoxShape.circle,
                  border: Border.all(color: p.glassBorder),
                ),
              ),
              const SizedBox(width: 8),
            ],
            Flexible(
              child: Text(
                text,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: p.text,
                ),
              ),
            ),
            if (action != null) ...[const SizedBox(width: 12), action!],
          ],
        ),
      ),
    );
  }
}
