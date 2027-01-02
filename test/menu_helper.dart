import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:multiedy/state/editor_controller.dart';
import 'package:multiedy/ui/layer_dock.dart';
import 'package:multiedy/ui/tools_menu.dart';

EditorController editorOf(WidgetTester tester) =>
    tester.widget<LayerDock>(find.byType(LayerDock)).controller;

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Opens the tools panel with the button in the header if it is closed.
Future<void> openTools(WidgetTester tester) async {
  if (find.byType(ToolsMenuBar).evaluate().isNotEmpty) return;
  await tester.tap(find.byKey(const ValueKey('toolbarToggle')));
  await _settle(tester);
}

/// Brings the entry [label] of the tools panel into view: its button, or on
/// the ribbon its row in the menu of the group.
Future<Finder> showMenuEntry(WidgetTester tester, String label) async {
  await openTools(tester);
  final button = find.byKey(ValueKey('menu.$label'));
  if (button.evaluate().isNotEmpty) {
    await tester.ensureVisible(button);
    await _settle(tester);
    return button;
  }
  final titles = find.byWidgetPredicate(
    (w) =>
        w.key is ValueKey<String> &&
        (w.key! as ValueKey<String>).value.startsWith('menuGroup.'),
  );
  for (var i = 0; i < titles.evaluate().length; i++) {
    await tester.ensureVisible(titles.at(i));
    await tester.pump();
    await tester.tap(titles.at(i));
    await _settle(tester);
    final row = find.text(label);
    final list = find.ancestor(
      of: find.byType(InkWell),
      matching: find.byType(ListView),
    );
    if (row.evaluate().isEmpty && list.evaluate().isNotEmpty) {
      await tester.drag(list.last, const Offset(0, -600));
      await _settle(tester);
    }
    if (row.evaluate().isNotEmpty) {
      await tester.ensureVisible(row.last);
      await tester.pump();
      return row.last;
    }
    await tester.tapAt(const Offset(2, 2)); // closes the menu
    await _settle(tester);
  }
  fail('No entry "$label" in the tools panel');
}

/// Uses the entry [label] of the tools panel.
Future<void> tapMenuEntry(WidgetTester tester, String label) async {
  await tester.tap(await showMenuEntry(tester, label));
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}
