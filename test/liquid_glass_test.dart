import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:glass_ui/glass_ui.dart';

void main() {
  testWidgets('LiquidGlassBackdrop builds over busy backdrop', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Stack(
          children: [
            const Positioned.fill(child: ColoredBox(color: Color(0xFF7A4FD0))),
            Center(
              child: LiquidGlassBackdrop(
                radius: 24,
                child: const SizedBox(
                  width: 200,
                  height: 120,
                  child: Center(child: Text('glass')),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    expect(find.text('glass'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
