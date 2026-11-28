import 'package:flutter_test/flutter_test.dart';
import 'package:sarthi_pilot/main.dart';

void main() {
  testWidgets(
    'Login screen validates input and does not expose demo credential buttons',
    (WidgetTester tester) async {
      await tester.pumpWidget(const SarthiPilotApp());
      await tester.pumpAndSettle();

      // Verify Login Screen Elements
      expect(find.text('SARTHI'), findsOneWidget);
      expect(find.text('PILOT'), findsOneWidget);
      expect(find.text('Sign In'), findsOneWidget);

      // Ensure no demo/auto-fill credential shortcuts exist in production
      expect(find.text('Auto-fill demo credentials'), findsNothing);
      expect(find.text('Auto-fill Bus Operator'), findsNothing);

      // Try signing in with empty fields -> shows validation errors
      await tester.tap(find.text('Sign In'));
      await tester.pumpAndSettle();
      expect(find.text('Please enter your email'), findsOneWidget);
      expect(find.text('Please enter your password'), findsOneWidget);
    },
  );

  testWidgets('SplashScreen displays branding elements properly', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const SarthiPilotApp());

    // Initially on splash screen before settling duration
    expect(find.text('SARTHI'), findsOneWidget);
    expect(find.text('Your campus. One easy ride.'), findsOneWidget);
    expect(find.text('EV Carts • Campus Shuttles'), findsOneWidget);
    expect(find.text('IIT ROPAR TRANSIT NETWORK'), findsOneWidget);

    // Let splash finish and navigate to login
    await tester.pumpAndSettle();
    expect(find.text('Sign In'), findsOneWidget);
  });
}
