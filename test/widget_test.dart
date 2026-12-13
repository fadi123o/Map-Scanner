import 'package:flutter_test/flutter_test.dart';
import 'package:planmeter_offline/main.dart';

void main() {
  testWidgets('PlanMeterOfflineApp smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const PlanMeterOfflineApp());
    expect(find.text('PlanMeter Offline'), findsOneWidget);
    expect(find.text('100% أوف لاين'), findsOneWidget);
  });
}
