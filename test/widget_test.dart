import 'package:flutter_test/flutter_test.dart';
import 'package:planmeter_offline/main.dart';

void main() {
  testWidgets('ScannerMapApp welcome screen smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const ScannerMapApp());
    expect(find.text('Scanner Map'), findsOneWidget);
    expect(find.text('ابدأ العمل الآن'), findsOneWidget);
  });
}
