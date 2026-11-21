import 'package:flutter_test/flutter_test.dart';
import 'package:aetherdrop/main.dart';

void main() {
  testWidgets('AetherDrop smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const AetherDropApp());
    expect(find.text('AetherDrop'), findsOneWidget);
    expect(find.byType(AetherDropHomeScreen), findsOneWidget);
  });
}
