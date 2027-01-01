import 'dart:ui' show Size;

import 'package:flutter/rendering.dart' show RenderBox;
import 'package:flutter_test/flutter_test.dart';
import 'package:glass_ui/glass_ui.dart' show StretchDock;
import 'package:material_ui/material_ui.dart'
    show
        Icons,
        Scrollable,
        ScrollableState,
        ValueKey,
        Clip,
        SingleChildScrollView;
import 'package:multiedy/main.dart';
import 'package:multiedy/ui/editor_screen.dart';

void main() {
  testWidgets('editor shell builds with header, menu, docks', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MultiedyApp(editorOnly: true));
    // The ONNX warm-up runs in the background; do not block on it.
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(EditorScreen), findsOneWidget);
    expect(find.byIcon(Icons.brush), findsWidgets);
    // tools dock (left) + layer dock (right)
    expect(find.byType(StretchDock), findsNWidgets(2));
    expect(find.byKey(const ValueKey('menu.Move / Pan')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('editor fits narrow width without overflow errors', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(480, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MultiedyApp(editorOnly: true));
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(EditorScreen), findsOneWidget);
    expect(find.byKey(const ValueKey('toolStrip')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('scrolling containers clip their content', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MultiedyApp(editorOnly: true));
    await tester.pump(const Duration(milliseconds: 400));
    for (final e in find.byType(SingleChildScrollView).evaluate()) {
      final w = e.widget as SingleChildScrollView;
      expect(w.clipBehavior, isNot(Clip.none));
    }
  });

  testWidgets('tool dock scrolls when it does not fit', (tester) async {
    tester.view.physicalSize = const Size(1400, 520);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MultiedyApp(editorOnly: true));
    await tester.pump(const Duration(milliseconds: 400));
    final dock = find.byKey(const ValueKey('toolDock'));
    final scroll = find.descendant(of: dock, matching: find.byType(Scrollable));
    final box = tester.renderObject<RenderBox>(scroll.first);
    final at = box.localToGlobal(box.size.center(const Offset(0, 0)));
    await tester.dragFrom(Offset(at.dx - 10, at.dy), const Offset(0, -120));
    await tester.pump();
    expect(
      tester.state<ScrollableState>(scroll.first).position.pixels,
      greaterThan(0),
    );
    expect(tester.takeException(), isNull);
  });
}
