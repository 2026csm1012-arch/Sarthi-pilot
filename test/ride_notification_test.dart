import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sarthi_pilot/controllers/driver_controller.dart';
import 'package:sarthi_pilot/models/bus_ticket.dart';
import 'package:sarthi_pilot/models/driver_user.dart';
import 'package:sarthi_pilot/models/ride_request.dart';
import 'package:sarthi_pilot/models/vehicle_cart.dart';
import 'package:sarthi_pilot/services/device_location_service.dart';
import 'package:sarthi_pilot/services/driver_notification_service.dart';
import 'package:sarthi_pilot/services/pilot_firebase_service.dart';
import 'package:sarthi_pilot/views/driver_view.dart';

class _SpyNotificationService extends DriverNotificationService {
  final StreamController<String> _tapController =
      StreamController<String>.broadcast();
  final List<RideRequest> shownNotifications = [];
  final List<String> cancelledRideIds = [];
  bool permissionRequested = false;
  String? initialRideId;

  @override
  Stream<String> get onNotificationTap => _tapController.stream;

  void simulateTap(String rideId) {
    _tapController.add(rideId);
  }

  @override
  Future<void> initialize() async {}

  @override
  Future<bool> requestPermission() async {
    permissionRequested = true;
    return true;
  }

  @override
  Future<void> showRideRequestNotification(RideRequest request) async {
    shownNotifications.add(request);
  }

  @override
  Future<void> cancelRideNotification(String rideId) async {
    cancelledRideIds.add(rideId);
  }

  @override
  Future<String?> consumeInitialNotificationRideId() async {
    final id = initialRideId;
    initialRideId = null;
    return id;
  }

  @override
  void dispose() {
    _tapController.close();
  }
}

class _FakePilotFirebaseService extends PilotFirebaseService {
  final StreamController<List<RideRequest>> pendingController =
      StreamController<List<RideRequest>>.broadcast();
  final List<String> acceptedIds = [];
  final List<String> rejectedIds = [];

  @override
  Future<void> ensureDefaultCartsExist() async {}

  @override
  Stream<List<VehicleCart>> streamAvailableCarts() => const Stream.empty();

  @override
  Stream<List<RideRequest>> streamPendingRequests() => pendingController.stream;

  @override
  Stream<RideRequest?> streamRide(String rideId) => const Stream.empty();

  @override
  Future<RideRequest?> getRide(String rideId) async => null;

  @override
  Stream<List<RideRequest>> streamDriverRideHistory([
    String? driverId,
    String? uid,
  ]) => const Stream.empty();

  @override
  Stream<List<BusTicket>> streamTickets({String? busRoute}) =>
      const Stream.empty();

  @override
  Stream<List<Map<String, dynamic>>> streamBuses() => const Stream.empty();

  @override
  Stream<Map<String, dynamic>?> streamBusScheduleForDay(String dayId) =>
      const Stream.empty();

  @override
  Future<void> acceptRideRequest(
    String rideId,
    String cartId, {
    String? cartName,
    String? driverId,
    String? driverName,
  }) async {
    acceptedIds.add(rideId);
  }

  @override
  Future<void> rejectRideRequest(String rideId) async {
    rejectedIds.add(rideId);
  }
}

class _FakeLocationService extends DeviceLocationService {
  @override
  Future<bool> checkPermission() async => false;

  @override
  Future<bool> isLocationServiceEnabled() async => false;
}

void main() {
  group('Driver Ride Notifications & Purpose', () {
    test('RideRequest formats purpose cleanly', () {
      final luggage = RideRequest(
        id: 'r1',
        from: 'Main Gate',
        to: 'Satluj Hostel',
        time: 'Just now',
        purpose: 'Luggage',
      );
      expect(luggage.formattedPurpose, 'Luggage');

      final other = RideRequest(
        id: 'r2',
        from: 'Beas Hostel',
        to: 'Nalanda Library',
        time: 'Just now',
        purpose: 'Other',
        purposeDetails: 'Carrying projector',
      );
      expect(other.formattedPurpose, 'Other: Carrying projector');
    });

    test('DriverController notifies for new requests and cancels on decision', () async {
      final firebase = _FakePilotFirebaseService();
      final notifications = _SpyNotificationService();
      final controller = DriverController(
        driverUser: const DriverUser(
          uid: 'u1',
          email: 'driver@iitrpr.ac.in',
          name: 'Cart Driver',
        ),
        firebaseService: firebase,
        locationService: _FakeLocationService(),
        notificationService: notifications,
      );

      final req1 = RideRequest(
        id: 'req_1',
        from: 'Satluj Hostel',
        to: 'J.C. Bose Block',
        time: 'Just now',
        userName: 'Aarav',
        purpose: 'Disability',
        createdAt: DateTime.now(),
      );

      firebase.pendingController.add([req1]);
      await Future<void>.delayed(Duration.zero);

      expect(notifications.shownNotifications.length, 1);
      expect(notifications.shownNotifications.first.id, 'req_1');

      // Re-emitting same request does not duplicate notification
      firebase.pendingController.add([req1]);
      await Future<void>.delayed(Duration.zero);
      expect(notifications.shownNotifications.length, 1);

      // New request triggers another notification
      final req2 = RideRequest(
        id: 'req_2',
        from: 'Main Gate',
        to: 'Chenab Hostel',
        time: 'Just now',
        userName: 'Meera',
        purpose: 'Luggage',
        createdAt: DateTime.now(),
      );
      firebase.pendingController.add([req1, req2]);
      await Future<void>.delayed(Duration.zero);
      expect(notifications.shownNotifications.length, 2);
      expect(notifications.shownNotifications.last.id, 'req_2');

      // Rejecting cancels notification and updates Firebase
      controller.rejectRequest('req_2');
      expect(notifications.cancelledRideIds, contains('req_2'));
      expect(firebase.rejectedIds, contains('req_2'));

      controller.dispose();
    });

    testWidgets('Tapping notification opens request sheet for driver decision', (
      tester,
    ) async {
      final firebase = _FakePilotFirebaseService();
      final notifications = _SpyNotificationService();
      const driverUser = DriverUser(
        uid: 'u1',
        email: 'driver@iitrpr.ac.in',
        name: 'Cart Driver',
      );
      final controller = DriverController(
        driverUser: driverUser,
        firebaseService: firebase,
        locationService: _FakeLocationService(),
        notificationService: notifications,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: DriverView(driverUser: driverUser, controller: controller),
        ),
      );
      await tester.pump();
      expect(notifications.permissionRequested, isTrue);

      final req = RideRequest(
        id: 'req_notif_1',
        from: 'Satluj Hostel',
        to: 'Super Academic Building',
        time: 'Just now',
        userName: 'Kunal',
        purpose: 'Other',
        purposeDetails: 'Heavy luggage box',
        createdAt: DateTime.now(),
      );
      firebase.pendingController.add([req]);
      await tester.pumpAndSettle();

      // Purpose appears on the request card
      expect(find.text('Other: Heavy luggage box'), findsOneWidget);

      // Simulate tapping the phone notification
      notifications.simulateTap('req_notif_1');
      await tester.pumpAndSettle();

      // Request decision sheet opens with details & Accept / Reject actions
      expect(find.text('NEW EV CART REQUEST'), findsOneWidget);
      expect(find.text('Kunal'), findsOneWidget);
      expect(find.text('Accept Ride'), findsOneWidget);
      expect(find.text('Reject'), findsWidgets);

      // Driver decides to accept from the opened sheet
      await tester.tap(find.byKey(const ValueKey('sheet_accept_req_notif_1')));
      await tester.pumpAndSettle();

      expect(firebase.acceptedIds, contains('req_notif_1'));
      expect(controller.activeRide?.id, 'req_notif_1');
      expect(find.text('ACTIVE TRIP · ACCEPTED'), findsOneWidget);

      controller.dispose();
    });
  });
}
