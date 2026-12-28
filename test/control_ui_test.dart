import 'dart:ui' show Offset, Size;

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:glass_ui/glass_ui.dart' show EditableName, GlassDialog;
import 'package:material_ui/material_ui.dart'
    show FilledButton, Scrollable, Switch, TextButton, TextField, ValueKey;
import 'package:multiedy/control/app_control.dart';
import 'package:multiedy/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  for (final size in const [Size(1400, 900), Size(412, 900)]) {
    final label = size.width < 600 ? 'phone' : 'desktop';

    Future<void> boot(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      AppControl.instance.forgetAgent();
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const MultiedyApp(editorOnly: true));
      await _settle(tester);
    }

    Future<void> menu(WidgetTester tester, String category, String item) async {
      final button = find.byKey(ValueKey('menu.$category'));
      await tester.ensureVisible(button);
      await _settle(tester);
      await tester.tap(button);
      await _settle(tester);
      if (find.text(item).evaluate().isEmpty) {
        await tester.scrollUntilVisible(
          find.text(item),
          80,
          scrollable: find.byType(Scrollable).last,
        );
      }
      final entry = find.text(item).last;
      await tester.ensureVisible(entry);
      await _settle(tester);
      await tester.tap(entry);
      await _settle(tester);
    }

    testWidgets('$label: Claude control is off, the chat opens and closes', (
      tester,
    ) async {
      await boot(tester);
      await tester.tap(find.byKey(const ValueKey('agentControl')));
      await _settle(tester);
      expect(find.text('Let Claude control Multiedy'), findsOneWidget);
      expect(tester.widget<Switch>(find.byType(Switch).last).value, isFalse);
      await tester.tap(find.byKey(const ValueKey('openAgentChat')));
      await _settle(tester);
      expect(find.byKey(const ValueKey('agentPanel')), findsOneWidget);
      // the settings of the chat are read from disk
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await _settle(tester);
      expect(find.text('По ключу API'), findsOneWidget);
      expect(tester.takeException(), isNull);
      for (final tip in ['История разговоров', 'Настройки агента']) {
        await tester.tap(find.byTooltip(tip));
        await _settle(tester);
        expect(find.byType(GlassDialog), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tapAt(const Offset(4, 4));
        await _settle(tester);
        expect(find.byType(GlassDialog), findsNothing);
      }
      await tester.tap(find.byTooltip('Закрыть панель'));
      await _settle(tester);
      expect(find.byKey(const ValueKey('agentPanel')), findsNothing);
    });

    testWidgets('$label: letters typed in a field are no tool keys', (
      tester,
    ) async {
      await boot(tester);
      final title = find.byType(EditableName);
      await tester.tap(title, buttons: kSecondaryButton);
      await _settle(tester);
      final field = find.descendant(
        of: title,
        matching: find.byType(TextField),
      );
      expect(field, findsOneWidget);
      await tester.tap(field);
      await _settle(tester);
      // E is the eraser: the editor must leave it to the text field
      expect(await tester.sendKeyEvent(LogicalKeyboardKey.keyE), isFalse);
    });

    testWidgets('$label: filters, canvas size, selection edge by touch', (
      tester,
    ) async {
      await boot(tester);
      for (final name in ['Blur', 'Reduce noise', 'Sharpen']) {
        await menu(tester, 'Image', '$name…');
        expect(find.byKey(const ValueKey('filterPreview')), findsOneWidget);
        expect(tester.takeException(), isNull, reason: name);
        await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
        await _settle(tester);
      }
      await menu(tester, 'Image', 'Canvas size…');
      expect(tester.takeException(), isNull);
      await tester.enterText(find.byType(TextField).at(0), '300');
      await tester.enterText(find.byType(TextField).at(1), '200');
      await tester.tap(find.byType(FilledButton).last);
      await _settle(tester);
      expect(find.text('Canvas 300×200'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await menu(tester, 'Select', 'Select all');
      await menu(tester, 'Select', 'Grow, shrink, soften edge…');
      await tester.tap(find.text('Shrink'));
      await _settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Apply'));
      await _settle(tester);
      expect(tester.takeException(), isNull);
      await menu(tester, 'Image', 'Replace background…');
      expect(find.byKey(const ValueKey('backgroundPreview')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('background.blurredPhoto')));
      await _settle(tester);
      expect(tester.takeException(), isNull);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await _settle(tester);
      expect(find.byKey(const ValueKey('backgroundPreview')), findsNothing);
      await menu(tester, 'Image', 'Generate picture…');
      expect(find.byKey(const ValueKey('generate.prompt')), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('generate.prompt')),
        'a red fox',
      );
      await _settle(tester);
      expect(tester.takeException(), isNull);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await _settle(tester);
      expect(find.byKey(const ValueKey('generate.prompt')), findsNothing);
    });
  }
}
