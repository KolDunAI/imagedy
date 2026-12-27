import 'package:material_ui/material_ui.dart';

import 'package:glass_ui/glass_ui.dart';

/// HSV colour picker: saturation/value square, hue strip, hex field and
/// a small swatch palette. Reports changes as ARGB ints.
class ColorPickerPanel extends StatefulWidget {
  const ColorPickerPanel({
    super.key,
    required this.argb,
    required this.onChanged,
  });

  final int argb;
  final ValueChanged<int> onChanged;

  @override
  State<ColorPickerPanel> createState() => _ColorPickerPanelState();
}

class _ColorPickerPanelState extends State<ColorPickerPanel> {
  late double _h, _s, _v, _a;
  late TextEditingController _hex;

  static const _swatches = <int>[
    0xFF000000,
    0xFFFFFFFF,
    0xFF8A8D93,
    0xFFC0392B,
    0xFFE67E22,
    0xFFF1C40F,
    0xFF27AE60,
    0xFF16A085,
    0xFF2980B9,
    0xFF2C3E70,
    0xFF8E44AD,
    0xFFE91E63,
    0xFFF5B85C,
    0xFF7FC8E8,
    0xFF1E4E8C,
    0xFF123563,
  ];

  @override
  void initState() {
    super.initState();
    final c = HSVColor.fromColor(Color(widget.argb));
    _h = c.hue;
    _s = c.saturation;
    _v = c.value;
    _a = (widget.argb >> 24 & 0xFF) / 255;
    _hex = TextEditingController(text: _hexText(widget.argb));
  }

  @override
  void didUpdateWidget(ColorPickerPanel old) {
    super.didUpdateWidget(old);
    if (old.argb != widget.argb) {
      final c = HSVColor.fromColor(Color(widget.argb));
      _h = c.hue;
      _s = c.saturation;
      _v = c.value;
      _a = (widget.argb >> 24 & 0xFF) / 255;
      final t = _hexText(widget.argb);
      if (_hex.text != t) _hex.text = t;
    }
  }

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  String _hexText(int argb) =>
      '#${argb.toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}';

  int get _argb {
    final c = HSVColor.fromAHSV(_a, _h, _s, _v).toColor();
    return c.toARGB32();
  }

  void _emit() {
    final v = _argb;
    _hex.text = _hexText(v);
    widget.onChanged(v);
  }

  void _applyHex(String raw) {
    var t = raw.trim().replaceAll('#', '');
    if (t.length == 6) t = 'FF$t';
    if (t.length != 8) return;
    final v = int.tryParse(t, radix: 16);
    if (v == null) return;
    final c = HSVColor.fromColor(Color(v));
    setState(() {
      _h = c.hue;
      _s = c.saturation;
      _v = c.value;
      _a = (v >> 24 & 0xFF) / 255;
    });
    widget.onChanged(v);
  }

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final hueColor = HSVColor.fromAHSV(1, _h, 1, 1).toColor();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Saturation (x) / value (y) square.
        LayoutBuilder(
          builder: (ctx, box) {
            final size = Size(box.maxWidth, 140);
            return GestureDetector(
              onPanDown: (d) => _svAt(d.localPosition, size),
              onPanUpdate: (d) => _svAt(d.localPosition, size),
              child: CustomPaint(size: size, painter: _SvPainter(_h, _s, _v)),
            );
          },
        ),
        const SizedBox(height: 10),
        // Hue strip.
        LayoutBuilder(
          builder: (ctx, box) {
            final size = Size(box.maxWidth, 22);
            return GestureDetector(
              onPanDown: (d) => _hueAt(d.localPosition, size),
              onPanUpdate: (d) => _hueAt(d.localPosition, size),
              child: CustomPaint(size: size, painter: _HuePainter(_h)),
            );
          },
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: HSVColor.fromAHSV(_a, _h, _s, _v).toColor(),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: p.glassBorder),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: _hex,
                onSubmitted: _applyHex,
                style: const TextStyle(
                  fontFamily: kMonoFont,
                  fontFamilyFallback: kMonoFallback,
                  fontSize: 13,
                ),
                decoration: const InputDecoration(
                  labelText: 'HEX',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: 10),
            SizedBox(
              width: 110,
              child: Text(
                'A ${(_a * 100).round()}%',
                style: TextStyle(
                  fontSize: 12,
                  fontFamily: kMonoFont,
                  fontFamilyFallback: kMonoFallback,
                  color: p.textMuted,
                ),
              ),
            ),
          ],
        ),
        GlassSlider(
          value: _a,
          min: 0,
          max: 1,
          activeColor: hueColor,
          onChanged: (v) => setState(() {
            _a = v;
            _emit();
          }),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final s in _swatches)
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () {
                  final c = HSVColor.fromColor(Color(s));
                  setState(() {
                    _h = c.hue;
                    _s = c.saturation;
                    _v = c.value;
                    _a = 1;
                  });
                  _emit();
                },
                child: Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: Color(s),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: p.glassBorder),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'H ${(_h).round()}°  S ${(_s * 100).round()}%  V ${(_v * 100).round()}%',
          style: TextStyle(
            fontSize: 12,
            color: p.textMuted,
            fontFamily: kMonoFont,
            fontFamilyFallback: kMonoFallback,
          ),
        ),
      ],
    );
  }

  void _svAt(Offset pos, Size size) {
    setState(() {
      _s = (pos.dx / size.width).clamp(0.0, 1.0);
      _v = 1 - (pos.dy / size.height).clamp(0.0, 1.0);
    });
    _emit();
  }

  void _hueAt(Offset pos, Size size) {
    setState(() {
      _h = ((pos.dx / size.width) * 360) % 360;
    });
    _emit();
  }
}

class _SvPainter extends CustomPainter {
  _SvPainter(this.hue, this.saturation, this.value);
  final double hue;
  final double saturation;
  final double value;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final hueColor = HSVColor.fromAHSV(1, hue, 1, 1).toColor();
    // Horizontal: white -> hue. Vertical overlay: transparent -> black.
    final g1 = LinearGradient(colors: [Colors.white, hueColor])
        .createShader(rect);
    canvas.drawRect(rect, Paint()..shader = g1);
    final g2 = const LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [Colors.transparent, Colors.black],
    ).createShader(rect);
    canvas.drawRect(rect, Paint()..shader = g2);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(10)),
      Paint()
        ..style = PaintingStyle.stroke
        ..color = Colors.white.withValues(alpha: 0.5)
        ..strokeWidth = 1,
    );
    // Selection marker.
    final c = Offset(saturation * size.width, (1 - value) * size.height);
    canvas.drawCircle(c, 9, Paint()..color = Colors.white);
    canvas.drawCircle(
      c,
      9,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = Colors.black.withValues(alpha: 0.55),
    );
  }

  @override
  bool shouldRepaint(_SvPainter old) =>
      old.hue != hue || old.value != value || old.saturation != saturation;
}

class _HuePainter extends CustomPainter {
  _HuePainter(this.hue);
  final double hue;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final shader = const LinearGradient(
      colors: [
        Color(0xFFFF0000),
        Color(0xFFFFFF00),
        Color(0xFF00FF00),
        Color(0xFF00FFFF),
        Color(0xFF0000FF),
        Color(0xFFFF00FF),
        Color(0xFFFF0000),
      ],
    ).createShader(rect);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(10)),
      Paint()..shader = shader,
    );
    // Thumb.
    final x = (hue / 360) * size.width;
    final thumb = Rect.fromCenter(
      center: Offset(x, size.height / 2),
      width: 4,
      height: size.height + 4,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(thumb, const Radius.circular(3)),
      Paint()..color = Colors.white,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(thumb, const Radius.circular(3)),
      Paint()
        ..style = PaintingStyle.stroke
        ..color = Colors.black.withValues(alpha: 0.45),
    );
  }

  @override
  bool shouldRepaint(_HuePainter old) => old.hue != hue;
}
