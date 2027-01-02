// TEMPORARY: where the time of a frame goes while the canvas is panned.
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:glass_ui/glass_ui.dart';

import '../acp/mcp_server.dart';
import '../state/editor_controller.dart';

Future<McpToolResult> panBenchmark(
  EditorController c,
  Map<String, dynamic> args,
) async {
  final modes = [
    for (final m in (args['modes'] as List?) ??
        const [0, 4, 32, 1, 17, 2, 21, 29, 31, 0])
      (m as num).toInt(),
  ];
  final seconds = (args['seconds'] as num? ?? 3).toDouble();
  final start = c.viewOffset;
  final out = <Map<String, Object>>[];
  void repaint(RenderObject o) {
    o.markNeedsPaint();
    o.visitChildren(repaint);
  }

  Future<void> pan(double s, void Function(List<FrameTiming>) on) async {
    final done = Completer<void>();
    SchedulerBinding.instance.addTimingsCallback(on);
    Duration? first;
    void tick(Duration t) {
      first ??= t;
      final x = (t - first!).inMicroseconds / 1e6;
      if (x >= s) return done.complete();
      c.viewOffset = start + Offset(math.sin(x * 4) * 120, math.sin(x * 3) * 60);
      c.pingView();
      SchedulerBinding.instance.scheduleFrameCallback(tick);
    }

    SchedulerBinding.instance.scheduleFrameCallback(tick);
    await done.future;
    // the engine reports timings in batches
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    SchedulerBinding.instance.removeTimingsCallback(on);
  }

  try {
    for (final m in modes) {
      glassProbe = m;
      for (final v in RendererBinding.instance.renderViews) {
        repaint(v);
      }
      await pan(0.7, (_) {});
      final all = <FrameTiming>[];
      await pan(seconds, all.addAll);
      if (all.isEmpty) continue;
      Map<String, double> stat(Duration Function(FrameTiming) of) {
        final v = [for (final f in all) of(f).inMicroseconds / 1000]..sort();
        double r(double x) => (x * 10).round() / 10;
        return {
          'avg': r(v.reduce((a, b) => a + b) / v.length),
          'p50': r(v[v.length ~/ 2]),
          'p90': r(v[v.length * 9 ~/ 10]),
        };
      }

      out.add({
        'mode': m,
        'fps': (all.length / seconds).round(),
        'build': stat((f) => f.buildDuration),
        'raster': stat((f) => f.rasterDuration),
        'snapshots': RenderLiquidSurface.debugSnapshots,
      });
    }
  } finally {
    glassProbe = 0;
    for (final v in RendererBinding.instance.renderViews) {
      repaint(v);
    }
    c.viewOffset = start;
    c.pingView();
  }
  return McpToolResult.json(out);
}
