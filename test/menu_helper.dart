import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:multiedy/ui/tools_menu.dart';

/// Scrolls the top menu to the entry [label] and returns its button. The list
/// is lazy, so the button may not exist before.
Future<Finder> showMenuEntry(WidgetTester tester, String label) async {
  final button = find.byKey(ValueKey('menu.$label'));
  final list = find.descendant(
    of: find.byType(ToolsMenuBar),
    matching: find.byType(Scrollable),
  );
  tester.state<ScrollableState>(list).position.jumpTo(0);
  await tester.pump();
  await tester.scrollUntilVisible(
    button,
    150,
    scrollable: list,
    maxScrolls: 200,
  );
  // near the edge the button may still be coming out of it
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  return button;
}

/// Taps the entry [label] of the top menu.
Future<void> tapMenuEntry(WidgetTester tester, String label) async {
  await tester.tap(await showMenuEntry(tester, label));
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}
