import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:glass_ui/glass_ui.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import '../engine/adjustments.dart';
import '../engine/background.dart';
import '../io/open_image.dart';
import '../model/document.dart' show capSize;
import '../state/editor_controller.dart';
import 'controls.dart';
import 'app_icons.dart';

/// Chosen background: settings, and the picture for
/// [BackgroundKind.picture].
typedef BackgroundChoice = (BackgroundSettings, img.Image?);

/// "Replace background" with a live preview. [alpha] is what stays
/// ([EditorController.subjectAlpha]). Null when cancelled.
Future<BackgroundChoice?> showBackgroundDialog(
  BuildContext context,
  EditorController c,
  Uint8List alpha,
) => showDialog<BackgroundChoice>(
  context: context,
  builder: (_) => _BackgroundDialog(controller: c, alpha: alpha),
);

class _BackgroundDialog extends StatefulWidget {
  const _BackgroundDialog({required this.controller, required this.alpha});
  final EditorController controller;
  final Uint8List alpha;

  @override
  State<_BackgroundDialog> createState() => _BackgroundDialogState();
}

class _BackgroundDialogState extends State<_BackgroundDialog> {
  /// Longest side of the preview, in pixels.
  static const _side = 720;

  static const _colours = [
    0xFFFFFFFF,
    0xFFE9EDF2,
    0xFF9AA3AE,
    0xFF2B303B,
    0xFF000000,
    0xFF2F6FDE,
    0xFF2E9E6B,
    0xFFF2B84B,
    0xFFE4572E,
    0xFFC79BE0,
  ];

  BackgroundSettings _settings = const BackgroundSettings();
  img.Image? _picture;
  img.Image? _smallPicture;
  img.Image? _small;
  late Uint8List _smallAlpha;
  late double _scale;
  Uint8List? _shown;
  Timer? _debounce;
  int _run = 0;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> _prepare() async {
    final src = widget.controller.activeLayer!.image;
    _scale = math.min(1, _side / math.max(src.width, src.height));
    final (small, alpha) = await _reduce(src, widget.alpha, _scale);
    if (!mounted) return;
    _small = small;
    _smallAlpha = alpha;
    _refresh();
  }

  static Future<(img.Image, Uint8List)> _reduce(
    img.Image src,
    Uint8List alpha,
    double scale,
  ) => Isolate.run(() {
    final w = math.max(1, (src.width * scale).round());
    final h = math.max(1, (src.height * scale).round());
    final small = Uint8List(w * h);
    // box average, so thin hair does not vanish in the preview
    for (var y = 0; y < h; y++) {
      final y0 = y * src.height ~/ h;
      final y1 = math.max(y0 + 1, (y + 1) * src.height ~/ h);
      for (var x = 0; x < w; x++) {
        final x0 = x * src.width ~/ w;
        final x1 = math.max(x0 + 1, (x + 1) * src.width ~/ w);
        var sum = 0;
        for (var yy = y0; yy < y1; yy++) {
          for (var xx = x0; xx < x1; xx++) {
            sum += alpha[yy * src.width + xx];
          }
        }
        small[y * w + x] = sum ~/ ((y1 - y0) * (x1 - x0));
      }
    }
    return (
      img.copyResize(
        src,
        width: w,
        height: h,
        interpolation: img.Interpolation.average,
      ),
      small,
    );
  });

  static Future<Uint8List> _compose(
    img.Image src,
    Uint8List alpha,
    BackgroundSettings settings,
    img.Image? picture,
  ) => Isolate.run(() {
    final parts = replaceBackground(src, alpha, settings, picture: picture);
    final tone = ToneAdjustment()
      ..temperature = parts.temperature
      ..exposure = parts.exposure;
    final out = parts.background ?? _checkers(src.width, src.height);
    var i = 0;
    for (final p in out) {
      final a = alpha[i++] / 255;
      if (a == 0) continue;
      final s = parts.subject.getPixel(p.x, p.y);
      final c = tone.apply((
        r: s.r.toInt(),
        g: s.g.toInt(),
        b: s.b.toInt(),
        a: 255,
      ));
      p
        ..r = p.r + (c.r - p.r) * a
        ..g = p.g + (c.g - p.g) * a
        ..b = p.b + (c.b - p.b) * a;
    }
    return img.encodePng(out, level: 1);
  });

  static img.Image _checkers(int w, int h) {
    final out = img.Image(width: w, height: h, numChannels: 4);
    for (final p in out) {
      final v = ((p.x ~/ 12) + (p.y ~/ 12)).isEven ? 255 : 205;
      p.setRgba(v, v, v, 255);
    }
    return out;
  }

  void _refresh() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 120), () async {
      final small = _small;
      if (small == null) return;
      if (_settings.kind == BackgroundKind.picture && _smallPicture == null) {
        return;
      }
      final run = ++_run;
      final png = await _compose(
        small,
        _smallAlpha,
        _settings.copyWith(blur: _settings.blur * _scale),
        _smallPicture,
      );
      if (!mounted || run != _run) return;
      setState(() => _shown = png);
    });
  }

  void _set(BackgroundSettings s) {
    setState(() => _settings = s);
    _refresh();
  }

  Future<void> _choose(BackgroundKind kind) async {
    _error = null;
    if (kind == BackgroundKind.picture) return _pickPicture();
    // a blurred photo needs some blur to start with
    final blur = kind == BackgroundKind.blurredPhoto && _settings.blur < 1
        ? 18.0
        : _settings.blur;
    _set(_settings.copyWith(kind: kind, blur: blur));
  }

  Future<void> _pickPicture() async {
    setState(() => _loading = true);
    try {
      final doc = await pickImageDocument(maxSide: 4096);
      if (doc == null || !mounted) return;
      final picture = doc.layers.first.image;
      final small = await _shrink(picture);
      if (!mounted) return;
      _picture = picture;
      _smallPicture = small;
      // the blur meant for the own photo would hide the picked one
      final blur = _settings.kind == BackgroundKind.blurredPhoto
          ? 0.0
          : _settings.blur;
      // a plain colour is no light source, a photographed place is
      final match = _settings.match == 0 ? 0.5 : _settings.match;
      _set(
        _settings.copyWith(
          kind: BackgroundKind.picture,
          blur: blur,
          match: match,
        ),
      );
    } catch (_) {
      if (mounted) setState(() => _error = 'This picture could not be opened');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  static Future<img.Image> _shrink(img.Image picture) =>
      Isolate.run(() => capSize(picture, _side * 2));

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final s = _settings;
    final own = widget.controller.foregroundArgb | 0xFF000000;
    return GlassDialog(
      title: const Text('Replace background'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            key: const ValueKey('backgroundPreview'),
            height: 260,
            child: _shown == null
                ? const Center(child: CircularProgressIndicator())
                : InteractiveViewer(
                    maxScale: 6,
                    child: Center(
                      child: Image.memory(
                        _shown!,
                        fit: BoxFit.contain,
                        gaplessPlayback: true,
                      ),
                    ),
                  ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (kind, label, icon) in const [
                (BackgroundKind.color, 'Colour', AppIcons.fill),
                (BackgroundKind.picture, 'Picture', AppIcons.image),
                (
                  BackgroundKind.blurredPhoto,
                  'Blur photo',
                  AppIcons.blurredPhoto,
                ),
                (BackgroundKind.transparent, 'None', AppIcons.transparent),
              ])
                GlassButton(
                  key: ValueKey('background.${kind.name}'),
                  icon: icon,
                  label: label,
                  tooltip: label,
                  small: true,
                  active: s.kind == kind,
                  onPressed: _loading ? null : () => _choose(kind),
                ),
            ],
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _error!,
                style: TextStyle(fontSize: 12.5, color: p.textMuted),
              ),
            ),
          const SizedBox(height: 10),
          if (s.kind == BackgroundKind.color)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final argb in {own, ..._colours})
                  Semantics(
                    button: true,
                    label: 'Colour ${hexOf(argb)}',
                    child: GestureDetector(
                      key: ValueKey('background.${hexOf(argb)}'),
                      onTap: () => _set(s.copyWith(argb: argb)),
                      child: Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: Color(argb),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: s.argb == argb ? p.accent : p.textMuted,
                            width: s.argb == argb ? 3 : 1,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          if (s.kind == BackgroundKind.picture ||
              s.kind == BackgroundKind.blurredPhoto)
            LabeledSlider(
              label: 'Blur',
              value: s.blur,
              min: 0,
              max: 80,
              format: (v) => '${v.round()}',
              onChanged: (v) => _set(s.copyWith(blur: v)),
            ),
          if (s.kind == BackgroundKind.picture ||
              s.kind == BackgroundKind.color)
            LabeledSlider(
              label: 'Match light',
              value: s.match * 100,
              min: 0,
              max: 100,
              format: (v) => '${v.round()}%',
              onChanged: (v) => _set(s.copyWith(match: v / 100)),
            ),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Clean hair and edges',
                  style: TextStyle(fontSize: 13, color: p.text),
                ),
              ),
              Switch(
                key: const ValueKey('background.clean'),
                value: s.cleanEdges,
                onChanged: (v) => _set(s.copyWith(cleanEdges: v)),
              ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _loading
              ? null
              : () => Navigator.pop(context, (
                  s,
                  s.kind == BackgroundKind.picture ? _picture : null,
                )),
          child: const Text('Apply'),
        ),
      ],
    );
  }
}

String hexOf(int argb) =>
    '#${(argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
