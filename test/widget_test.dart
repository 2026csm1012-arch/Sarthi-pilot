import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sarthi_pilot/controllers/auth_controller.dart';
import 'package:sarthi_pilot/main.dart';
import 'package:sarthi_pilot/services/pilot_firebase_service.dart';
import 'package:sarthi_pilot/views/login_view.dart';

class _FakeDemoFirebaseService extends PilotFirebaseService {
  _FakeDemoFirebaseService(this.result);
  final DemoCredentialsFetchResult result;

  @override
  Future<DemoCredentialsFetchResult> fetchDemoCredentials() async => result;
}

void main() {
  testWidgets(
    'Login screen validates input and exposes database-backed demo option',
    (WidgetTester tester) async {
      await tester.pumpWidget(const SarthiPilotApp());
      await tester.pumpAndSettle();

      // Verify Login Screen Elements
      expect(find.text('SARTHI'), findsOneWidget);
      expect(find.text('PILOT'), findsOneWidget);
      expect(find.text('Sign In'), findsOneWidget);

      // Without Firebase in test, fallback button allows fetching demo creds from DB
      expect(find.text('Use Demo Credentials'), findsOneWidget);

      // Try signing in with empty fields -> shows validation errors
      await tester.tap(find.text('Sign In'));
      await tester.pumpAndSettle();
      expect(find.text('Please enter your email'), findsOneWidget);
      expect(find.text('Please enter your password'), findsOneWidget);
    },
  );

  testWidgets(
    'LoginView loads demo credentials from database and fills form on tap',
    (WidgetTester tester) async {
      final fakeService = _FakeDemoFirebaseService(
        const DemoCredentialsFetchResult(
          credentials: [
            DemoDriverCredential(
              label: 'EV Cart Pilot Demo',
              email: 'cart.pilot@iitrpr.ac.in',
              password: 'db-fetched-password',
              role: 'cart',
            ),
            DemoDriverCredential(
              label: 'Bus Operator Demo',
              email: 'bus.pilot@iitrpr.ac.in',
              password: 'db-bus-password',
              role: 'bus',
            ),
          ],
        ),
      );
      final authController = AuthController(firebaseService: fakeService);

      await tester.pumpWidget(
        MaterialApp(home: LoginView(authController: authController)),
      );
      await tester.pumpAndSettle();

      expect(find.text('EV Cart Pilot Demo'), findsOneWidget);
      expect(find.text('Bus Operator Demo'), findsOneWidget);

      await tester.tap(find.text('EV Cart Pilot Demo'));
      await tester.pumpAndSettle();

      expect(find.text('cart.pilot@iitrpr.ac.in'), findsOneWidget);
      expect(find.text('db-fetched-password'), findsOneWidget);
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
