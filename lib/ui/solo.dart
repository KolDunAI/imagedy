import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:material_ui/material_ui.dart';

import 'package:glass_ui/glass_ui.dart';

import '../state/editor_controller.dart';

/// A menu that gets out of the way while one of its controls is dragged:
/// everything inside turns invisible, only the dragged [Solo] stays on
/// screen, so the picture can be judged while the value changes.
class SoloHost extends StatefulWidget {
  const SoloHost({super.key, required this.child, this.onChanged});

  final Widget child;

  /// True when a control starts being dragged, false when it is released.
  final ValueChanged<bool>? onChanged;

  /// Hides (true) or shows the menu around [context] without a control that
  /// stays; null outside of a menu.
  static ValueChanged<bool>? hiderOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_SoloScope>()?.host._set;

  @override
  State<SoloHost> createState() => _SoloHostState();
}

class _SoloHostState extends State<SoloHost> {
  bool _solo = false;

  void _set(bool v) {
    if (!mounted || _solo == v) return;
    setState(() => _solo = v);
    widget.onChanged?.call(v);
  }

  @override
  void dispose() {
    if (_solo) {
      final done = widget.onChanged;
      SchedulerBinding.instance.addPostFrameCallback((_) => done?.call(false));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _SoloScope(
    host: this,
    child: AnimatedOpacity(
      key: const ValueKey('soloFade'),
      duration: Motion.quick,
      opacity: _solo ? 0 : 1,
      child: widget.child,
    ),
  );
}

class _SoloScope extends InheritedWidget {
  const _SoloScope({required this.host, required super.child});

  final _SoloHostState host;

  @override
  bool updateShouldNotify(_SoloScope old) => old.host != host;
}

/// One control of a [SoloHost]. Between [SoloState.begin] and
/// [SoloState.end] a copy of it is shown at the same place above the
/// hidden menu; the control itself keeps receiving the drag. Outside a
/// [SoloHost] nothing happens.
class Solo extends StatefulWidget {
  const Solo({super.key, required this.child, this.copy});

  final Widget child;

  /// What to show above the hidden menu, in the same box as [child] and
  /// right over the picture: no panel behind it. [child] by default.
  final Widget? copy;

  @override
  State<Solo> createState() => SoloState();
}

class SoloState extends State<Solo> {
  final _portal = OverlayPortalController();
  _SoloHostState? _host;
  Rect _rect = Rect.zero;

  void begin() {
    if (_host != null) return;
    final host = context.getInheritedWidgetOfExactType<_SoloScope>()?.host;
    final box = context.findRenderObject();
    final overlay = Overlay.maybeOf(context)?.context.findRenderObject();
    if (host == null || box is! RenderBox || overlay == null) return;
    _host = host;
    _rect = box.localToGlobal(Offset.zero, ancestor: overlay) & box.size;
    _portal.show();
    host._set(true);
  }

  void end() {
    final host = _host;
    if (host == null) return;
    _host = null;
    _portal.hide();
    host._set(false);
  }

  @override
  void dispose() {
    final host = _host;
    if (host != null) {
      SchedulerBinding.instance.addPostFrameCallback((_) => host._set(false));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => OverlayPortal(
    controller: _portal,
    overlayChildBuilder: (context) => Positioned.fromRect(
      rect: _rect,
      child: IgnorePointer(
        child: ExcludeSemantics(
          child: Material(
            key: const ValueKey('soloControl'),
            type: MaterialType.transparency,
            // in the tree this is still inside the hidden panel, but it
            // lies on the picture: text takes its colour from that alone
            child: GlassSurface(
              fill: Colors.transparent,
              child: widget.copy ?? widget.child,
            ),
          ),
        ),
      ),
    ),
    child: widget.child,
  );
}

/// A soft dark edge around [child], in its own shape: white and coloured
/// lines stay visible on a light picture without a panel behind them.
class SoloShade extends StatelessWidget {
  const SoloShade({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.passthrough,
    children: [
      Positioned.fill(
        child: ImageFiltered(
          imageFilter: ui.ImageFilter.blur(sigmaX: 2.5, sigmaY: 2.5),
          child: ColorFiltered(
            colorFilter: const ColorFilter.mode(
              Color(0xB3000000),
              BlendMode.srcIn,
            ),
            child: child,
          ),
        ),
      ),
      child,
    ],
  );
}

/// The current value on a small piece of clear glass. Like a button, the
/// glass and its text switch between light and dark with the picture below.
class SoloValue extends StatelessWidget {
  const SoloValue(this.text, {super.key, required this.width});

  static const height = 32.0;

  final String text;
  final double width;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    height: height,
    child: AdaptiveInk(
      fill: GlassScope.paletteOf(context).solidFill
          .withValues(alpha: Dims.clearFill),
      builder: (context, p) => GlassScope(
        palette: p,
        light: GlassScope.lightOf(context),
        child: GlassCard(
          key: const ValueKey('soloValue'),
          clear: true,
          radius: height / 2,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                text,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  fontFamily: kMonoFont,
                  fontFamilyFallback: kMonoFallback,
                  color: p.text,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Settings that change the picture live, over the editor: see-through
/// glass, nothing dimmed behind it, and the whole dialog disappears while
/// a slider or curve in it is dragged.
Future<void> showLiveSettingsDialog(
  BuildContext context,
  EditorController c, {
  required String title,
  required Widget content,
  double maxWidth = 460,
}) => showDialog<void>(
  context: context,
  barrierColor: Colors.transparent,
  builder: (ctx) => SoloHost(
    onChanged: c.setLiveEdit,
    child: GlassDialog(
      clear: true,
      title: Text(title),
      maxWidth: maxWidth,
      content: content,
      actions: [
        GlassTextButton(
          primary: true,
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Done'),
        ),
      ],
    ),
  ),
);
