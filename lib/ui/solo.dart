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

  /// What to show above the hidden menu; [child] by default.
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
      rect: _rect.inflate(8),
      child: IgnorePointer(
        child: ExcludeSemantics(
          child: Material(
            type: MaterialType.transparency,
            child: GlassCard(
              key: const ValueKey('soloControl'),
              clear: true,
              radius: 16,
              padding: const EdgeInsets.all(8),
              child: widget.copy ?? widget.child,
            ),
          ),
        ),
      ),
    ),
    child: widget.child,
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
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Done'),
        ),
      ],
    ),
  ),
);
