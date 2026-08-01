import 'package:flutter_test/flutter_test.dart';
import 'package:satbridge_discovery/main.dart';

void main() {
  testWidgets('App bootstrap smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const DiscoveryApp());
    expect(find.byType(DiscoveryApp), findsOneWidget);
  });
}
