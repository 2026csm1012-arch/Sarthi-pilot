import 'dart:async';
import 'dart:math';

import 'package:battery_plus/battery_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:sarthi_pilot/models/bus_schedule_model.dart';
import 'package:sarthi_pilot/models/bus_ticket.dart';
import 'package:sarthi_pilot/models/ride_request.dart';
import 'package:sarthi_pilot/models/vehicle_cart.dart';
import 'package:sarthi_pilot/services/device_location_service.dart';
import 'package:sarthi_pilot/services/driver_notification_service.dart';
import 'package:sarthi_pilot/services/pilot_firebase_service.dart';

import 'package:sarthi_pilot/models/driver_user.dart';

/// Controller handling driver dashboard operations, dispatch queue, live GPS telemetry,
/// and ticket validation (MVC architecture).
class DriverController extends ChangeNotifier {
  DriverController({
    this.driverUser,
    PilotFirebaseService? firebaseService,
    DeviceLocationService? locationService,
  }) : _firebaseService = firebaseService ?? PilotFirebaseService(),
       _locationService = locationService ?? DeviceLocationService() {
    _driverMode = driverUser?.role ?? 'cart';
    _initData();
  }

  final DriverUser? driverUser;
  final PilotFirebaseService _firebaseService;
  final DeviceLocationService _locationService;

  // Driver / Vehicle online duty status (defaults to offline until driver turns on duty)
  bool _isOnline = false;
  bool get isOnline => _isOnline;

  String get vehicleStatusText =>
      _isOnline ? 'Online · Vehicle Active' : 'Offline · Vehicle Inactive';

  // Active mode: strictly fixed by driver email ('cart' or 'bus')
  late String _driverMode;
  String get driverMode => driverUser?.role ?? _driverMode;
  bool get isBusMode => driverMode == 'bus';
  bool get isCartMode => driverMode == 'cart';

  // Selected cart in EV Cart mode (assigned exclusively by EV Cart Admin)
  String _selectedCart = '';
  String get selectedCart => _selectedCart;
  String get assignedCartId => _selectedCart;

  // Available carts fetched dynamically from Firebase database
  List<VehicleCart> _availableCarts = [];
  List<VehicleCart> get availableCarts => List.unmodifiable(_availableCarts);

  StreamSubscription<List<VehicleCart>>? _cartsSub;
  StreamSubscription<List<RideRequest>>? _ridesSub;
  StreamSubscription<RideRequest?>? _activeRideSub;
  StreamSubscription<List<RideRequest>>? _historySub;
  StreamSubscription<List<BusTicket>>? _ticketsSub;
  StreamSubscription<List<Map<String, dynamic>>>? _busesSub;
  StreamSubscription<Map<String, dynamic>?>? _dayScheduleSub;

  // Raw buses directly from Firestore "buses" collection
  List<Map<String, dynamic>> _rawFirestoreBuses = [];

  // Strictly locked to today's timetable day
  static String get todayDayId => OfficialBusScheduleData.dayIdForDate(DateTime.now());

  static String get todayName {
    const days = [
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
      'Sunday',
    ];
    return days[DateTime.now().weekday - 1];
  }

  static String get formattedTodayDate {
    final now = DateTime.now();
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    ];
    return '$todayName, ${now.day} ${months[now.month - 1]}';
  }

  String get todayScheduleTitle =>
      OfficialBusScheduleData.dayTitleForId(todayDayId);

  // Available buses for the selected day schedule (defaults to today only)
  List<Map<String, dynamic>> _availableBuses = [];
  List<Map<String, dynamic>> get availableBuses =>
      List.unmodifiable(_availableBuses);
  String? _gpsErrorMessage;
  String? get gpsErrorMessage => _gpsErrorMessage;

  String _selectedBusId = '';
  String get selectedBusId => _selectedBusId;
  void setSelectedBusId(String id) {
    _selectedBusId = id;
    _currentStopIndex = 0;
    _autoUpdateOccupancy();
    notifyListeners();
  }

  Map<String, dynamic>? get selectedBus {
    if (_availableBuses.isEmpty) return null;
    return _availableBuses.firstWhere(
      (b) => b['id'] == _selectedBusId,
      orElse: () => _availableBuses.first,
    );
  }

  /// Formats a clean, concise bus route name (never showing raw IDs or redundant suffixes).
  static String formatRouteDisplay(Map<String, dynamic> bus) {
    String raw = (bus['route'] as String? ?? bus['title'] as String? ?? '').trim();
    final reg = (bus['registrationNumber'] as String? ?? '').trim();

    if (reg.isNotEmpty) {
      raw = raw.replaceAll('($reg)', '').trim();
    }

    // Detect raw document/schedule IDs like "sched_monday_1" or "bus_01"
    final looksLikeRawId = raw.isEmpty ||
        (!raw.contains(' ') && (raw.contains('_') || raw.startsWith('sched')));
    if (looksLikeRawId) {
      final stops = bus['stops'];
      if (stops is List && stops.length >= 2) {
        final first = stops.first is Map
            ? (stops.first['stopName'] ?? stops.first['name'] ?? '').toString()
            : stops.first.toString();
        final last = stops.last is Map
            ? (stops.last['stopName'] ?? stops.last['name'] ?? '').toString()
            : stops.last.toString();
        if (first.isNotEmpty && last.isNotEmpty) {
          return '$first → $last';
        }
      }
      return 'Campus Shuttle';
    }
    return raw;
  }

  String get currentBusRoute {
    final bus = selectedBus;
    return bus != null ? formatRouteDisplay(bus) : '';
  }

  String get currentBusRegistration {
    final bus = selectedBus;
    return bus != null ? (bus['registrationNumber'] as String? ?? '') : '';
  }

  String get currentRouteTitle {
    final bus = selectedBus;
    if (bus == null) return 'Campus Bus';
    return formatRouteDisplay(bus);
  }

  // Bus stops along the current route
  int _currentStopIndex = 0;
  int get currentStopIndex => _currentStopIndex;

  List<String> get currentBusStops {
    final bus = selectedBus;
    final List<String> list = [];
    void addStop(String s) {
      final trimmed = s.trim();
      if (trimmed.isNotEmpty &&
          !list.any((existing) => existing.toLowerCase() == trimmed.toLowerCase())) {
        list.add(trimmed);
      }
    }

    if (bus != null && bus['stops'] is List && (bus['stops'] as List).isNotEmpty) {
      for (final s in bus['stops'] as List) {
        if (s is Map) {
          final stopName = (s['name'] ?? s['stopName'] ?? '').toString();
          addStop(stopName);
        } else if (s != null) {
          addStop(s.toString());
        }
      }
    } else if (bus != null) {
      final route = bus['route'] as String? ?? '';
      if (route.contains('→')) {
        for (final s in route.split('→')) {
          addStop(s);
        }
      } else if (route.contains('->')) {
        for (final s in route.split('->')) {
          addStop(s);
        }
      }
    }

    // Also include any stops booked in current bus tickets
    for (final t in currentBusTickets) {
      if (t.pickup.trim().isNotEmpty) addStop(t.pickup);
      if (t.drop.trim().isNotEmpty) addStop(t.drop);
    }

    if (list.isEmpty) {
      return ['Main Campus', 'IIT Main Gate', 'Rupnagar City Centre'];
    }
    return list;
  }

  String get currentReachedStop {
    final stops = currentBusStops;
    if (stops.isEmpty) return 'Campus Stop';
    if (_currentStopIndex < 0 || _currentStopIndex >= stops.length) {
      _currentStopIndex = 0;
    }
    return stops[_currentStopIndex];
  }

  /// Hardcoded GPS coordinates for the IIT Ropar ↔ Rupnagar bus route stops.
  static const Map<String, ({double lat, double lng})> busStopCoordinates = {
    'main campus': (lat: 30.971321, lng: 76.473160),
    'main camps': (lat: 30.971321, lng: 76.473160),
    'main gate': (lat: 30.971321, lng: 76.473160),
    'g s resort': (lat: 30.970800, lng: 76.498200),
    'gs resort': (lat: 30.970800, lng: 76.498200),
    'hmt': (lat: 30.970800, lng: 76.498200),
    'over bridge': (lat: 30.970100, lng: 76.512500),
    'overbridge': (lat: 30.970100, lng: 76.512500),
    'bela chowk': (lat: 30.968200, lng: 76.519400),
    'surjit hospital': (lat: 30.966500, lng: 76.522800),
    'new bus stand': (lat: 30.964700, lng: 76.526700),
    'old bus stand': (lat: 30.966800, lng: 76.533200),
    'railway station': (lat: 30.966800, lng: 76.533200),
    'police lines': (lat: 30.962500, lng: 76.529000),
  };

  ({double lat, double lng})? _resolveBusStopCoord(String stopName) {
    final clean = stopName.trim().toLowerCase();
    if (clean.isEmpty) return null;
    if (busStopCoordinates.containsKey(clean)) {
      return busStopCoordinates[clean];
    }
    for (final entry in busStopCoordinates.entries) {
      if (clean.contains(entry.key) || entry.key.contains(clean)) {
        return entry.value;
      }
    }
    return null;
  }

  static double _haversineMeters(
    double lat1,
    double lng1,
    double lat2,
    double lng2,
  ) {
    const r = 6371000.0;
    final dLat = (lat2 - lat1) * pi / 180.0;
    final dLng = (lng2 - lng1) * pi / 180.0;
    final a = sin(dLat / 2) * sin(dLat / 2) +
        cos(lat1 * pi / 180.0) *
            cos(lat2 * pi / 180.0) *
            sin(dLng / 2) *
            sin(dLng / 2);
    return r * 2 * atan2(sqrt(a), sqrt(1 - a));
  }

  /// Fractional progress (0.0..1.0) from [currentReachedStop] toward [nextStopName]
  /// computed from hardcoded stop coordinates and live device GPS.
  double get currentStopProgress {
    final stops = currentBusStops;
    if (!_isBusTripActive ||
        !_hasRealGpsFix ||
        stops.length < 2 ||
        _currentStopIndex < 0 ||
        _currentStopIndex >= stops.length - 1) {
      return 0.0;
    }
    final coordA = _resolveBusStopCoord(stops[_currentStopIndex]);
    final coordB = _resolveBusStopCoord(stops[_currentStopIndex + 1]);
    if (coordA == null || coordB == null) return 0.0;

    final dA = _haversineMeters(_latitude, _longitude, coordA.lat, coordA.lng);
    final dB = _haversineMeters(_latitude, _longitude, coordB.lat, coordB.lng);
    final total = dA + dB;
    if (total <= 0.0) return 0.0;
    return (dA / total).clamp(0.0, 1.0);
  }

  /// Pushes live bus stop progress, current stop index, active stop names,
  /// GPS coordinates, and seat count directly to the Firestore "buses" collection.
  /// This ensures all user/student apps tracking this bus see the live stop status in real-time.
  void syncBusStopToFirestore({bool isCompleted = false}) {
    final bus = selectedBus;
    final bId = bus?['id'] as String? ?? _selectedBusId;
    final bRoute = bus?['route'] as String? ?? '';
    final bReg = bus?['registrationNumber'] as String? ?? '';
    _firebaseService.syncBusStopProgress(
      busId: bId,
      busRoute: bRoute,
      busRegistration: bReg,
      currentStopIndex: _currentStopIndex,
      currentStopName: currentReachedStop,
      nextStopName: nextStopName,
      allStopNames: currentBusStops,
      onboardedCount: onboardedCount,
      speed: _isBusTripActive ? '32 km/h' : '0 km/h',
      latitude: _latitude,
      longitude: _longitude,
      stopProgress: currentStopProgress,
      boardingCode: _busBoardingCode.isNotEmpty ? _busBoardingCode : null,
      boardingCodeActive: _isBusTripActive,
      isCompleted: isCompleted || isFinalStop,
    );
  }

  void setReachedStopIndex(int index) {
    final stops = currentBusStops;
    if (index >= 0 && index < stops.length) {
      _currentStopIndex = index;
      syncBusStopToFirestore();
      notifyListeners();
    }
  }

  void nextStop() {
    final stops = currentBusStops;
    if (stops.isNotEmpty && _currentStopIndex < stops.length - 1) {
      _currentStopIndex++;
      syncBusStopToFirestore();
      notifyListeners();
    }
  }

  void previousStop() {
    if (_currentStopIndex > 0) {
      _currentStopIndex--;
      syncBusStopToFirestore();
      notifyListeners();
    }
  }

  bool get hasNextStop {
    final stops = currentBusStops;
    return stops.isNotEmpty && _currentStopIndex < stops.length - 1;
  }

  bool get hasPreviousStop => _currentStopIndex > 0;

  bool get isFinalStop {
    final stops = currentBusStops;
    return stops.isNotEmpty && _currentStopIndex >= stops.length - 1;
  }

  String get nextStopName {
    final stops = currentBusStops;
    if (hasNextStop) {
      return stops[_currentStopIndex + 1];
    }
    return '';
  }

  String get previousStopName {
    final stops = currentBusStops;
    if (hasPreviousStop) {
      return stops[_currentStopIndex - 1];
    }
    return '';
  }

  int get currentStopUnscannedPickupsCount =>
      currentStopPickups.where((t) => !t.isConfirmed).length;

  int get currentStopBoardedPickupsCount =>
      currentStopPickups.where((t) => t.isConfirmed).length;

  static bool _stopsMatch(String s1, String s2) {
    final n1 = s1.trim().toLowerCase();
    final n2 = s2.trim().toLowerCase();
    if (n1.isEmpty || n2.isEmpty) return false;
    return n1 == n2 || n1.contains(n2) || n2.contains(n1);
  }

  /// Students holding tickets dropping off at the specified stop.
  List<BusTicket> getStudentsDroppingOffAt(String stop) {
    return currentBusTickets.where((t) => _stopsMatch(t.drop, stop)).toList();
  }

  /// Students holding tickets boarding at the specified stop.
  List<BusTicket> getStudentsBoardingAt(String stop) {
    return currentBusTickets.where((t) => _stopsMatch(t.pickup, stop)).toList();
  }

  /// All students with tickets dropping off at the currently reached stop.
  List<BusTicket> get currentStopDropOffs =>
      getStudentsDroppingOffAt(currentReachedStop);

  /// All students with tickets boarding at the currently reached stop.
  List<BusTicket> get currentStopPickups =>
      getStudentsBoardingAt(currentReachedStop);

  List<BusTicket> get currentBusTickets {
    final bus = selectedBus;
    final bId = bus?['id'] as String? ?? _selectedBusId;
    final bRoute = bus?['route'] as String? ?? '';
    final bDepTime = bus?['departureTime'] as String? ?? '';
    final bReg = bus?['registrationNumber'] as String? ?? '';

    if (bId.isEmpty && bRoute.isEmpty) return _tickets;

    return _tickets.where((t) {
      return isTicketMatchingBus(
        t,
        busId: bId,
        route: bRoute,
        depTime: bDepTime,
        busRegistration: bReg,
      );
    }).toList();
  }

  /// All currently onboarded passengers (confirmed/scanned) on this bus.
  List<BusTicket> get currentBusOnboardedTickets =>
      currentBusTickets.where((t) => t.isConfirmed).toList();

  /// Checks whether a ticket matches a specific bus route and departure time.
  static bool isTicketMatchingBus(
    BusTicket t, {
    required String busId,
    required String route,
    required String depTime,
    String? busRegistration,
  }) {
    // 1. Direct Bus ID Match
    if (t.busId.isNotEmpty && busId.isNotEmpty) {
      if (t.busId == busId ||
          PilotFirebaseService.normalizeStr(t.busId) ==
              PilotFirebaseService.normalizeStr(busId) ||
          PilotFirebaseService.normalizeStr(busId)
              .contains(PilotFirebaseService.normalizeStr(t.busId)) ||
          PilotFirebaseService.normalizeStr(t.busId)
              .contains(PilotFirebaseService.normalizeStr(busId))) {
        return true;
      }
    }

    // 2. Departure Time Conflict Check
    // If both specify departure times and they clearly conflict, reject
    if (t.time.isNotEmpty && depTime.isNotEmpty) {
      if (PilotFirebaseService.isTimeConflict(t.time, depTime)) {
        return false;
      }
    }

    // 3. Route string match (normalized route title or route destination)
    if (t.route.isNotEmpty && route.isNotEmpty) {
      final tRouteNorm = PilotFirebaseService.cleanRoute(t.route);
      final bRouteNorm = PilotFirebaseService.cleanRoute(route);

      if (tRouteNorm == bRouteNorm ||
          tRouteNorm.contains(bRouteNorm) ||
          bRouteNorm.contains(tRouteNorm)) {
        return true;
      }

      final tDest = PilotFirebaseService.cleanRoute(
          PilotFirebaseService.extractDestination(t.route));
      final bDest = PilotFirebaseService.cleanRoute(
          PilotFirebaseService.extractDestination(route));

      if (tDest.isNotEmpty && bDest.isNotEmpty && tDest == bDest) {
        return true;
      }
    }

    // 4. Registration number match if route destination does not conflict
    if (busRegistration != null &&
        busRegistration.isNotEmpty &&
        t.busNo.isNotEmpty) {
      if (PilotFirebaseService.normalizeStr(t.busNo) ==
          PilotFirebaseService.normalizeStr(busRegistration)) {
        final tDest = PilotFirebaseService.cleanRoute(
            PilotFirebaseService.extractDestination(t.route));
        final bDest = PilotFirebaseService.cleanRoute(
            PilotFirebaseService.extractDestination(route));
        if (tDest.isEmpty || bDest.isEmpty || tDest == bDest) {
          return true;
        }
      }
    }

    return false;
  }

  // Ride History collection associated with this driver ID
  final List<RideRequest> _rideHistory = [];
  List<RideRequest> get rideHistory => List.unmodifiable(_rideHistory);

  // Capacity status: 'Empty', 'Filling', 'Full'
  String _occupancy = 'Empty';
  String get occupancy => _occupancy;

  // Ticket scan verification results
  String _scanResultText = 'Ready to scan incoming passengers...';
  String get scanResultText => _scanResultText;

  String _scanResultType = 'idle'; // 'idle', 'success', 'warning', 'error'
  String get scanResultType => _scanResultType;

  String? _lastScannedTicketId;
  String? get lastScannedTicketId => _lastScannedTicketId;

  // In-memory data collections
  final List<RideRequest> _requests = [];
  List<RideRequest> get requests => List.unmodifiable(_requests);

  final List<BusTicket> _tickets = [];
  List<BusTicket> get tickets => List.unmodifiable(_tickets);

  // Active accepted trip
  RideRequest? _activeRide;
  RideRequest? get activeRide => _activeRide;

  // Cancellation notice from passenger
  String? _cancellationNotice;
  String? get cancellationNotice => _cancellationNotice;
  void clearCancellationNotice() {
    _cancellationNotice = null;
    notifyListeners();
  }

  // Live GPS Telemetry state with 6-digit decimal precision
  bool _isBroadcasting = false;
  bool get isBroadcasting => _isBroadcasting;

  // Default campus starting coordinates (6 decimal precision: ~0.1m accuracy)
  double _latitude = 30.969205;
  double get latitude => _latitude;

  double _longitude = 76.468457;
  double get longitude => _longitude;

  double _heading = 45.0;
  double get heading => _heading;

  // Real mobile device battery state
  final Battery _batteryPlugin = Battery();
  StreamSubscription<BatteryState>? _batteryStateSub;
  int _battery = 100;
  int get battery => _battery;
  bool _isCharging = false;
  bool get isCharging => _isCharging;

  String _currentWaypointName = 'Satluj Hostel';
  String get currentWaypointName => _currentWaypointName;

  bool _hasRealGpsFix = false;
  bool get hasRealGpsFix => _hasRealGpsFix;

  Timer? _heartbeatTimer;
  int _waypointIndex = 0;

  // High-precision (6 decimal places, ~0.1m accuracy) campus landmark reference points
  static const List<Map<String, dynamic>> _campusWaypoints = [
    {
      'name': 'Satluj Hostel',
      'lat': 30.969205,
      'lng': 76.468457,
      'heading': 45.0,
    },
    {
      'name': 'Beas Hostel',
      'lat': 30.969055,
      'lng': 76.466919,
      'heading': 85.0,
    },
    {
      'name': 'Chenab Hostel',
      'lat': 30.969049,
      'lng': 76.465750,
      'heading': 110.0,
    },
    {
      'name': 'Brahmaputra Boys Hostel',
      'lat': 30.966980,
      'lng': 76.466956,
      'heading': 135.0,
    },
    {
      'name': 'Annapurna Mess',
      'lat': 30.967113,
      'lng': 76.467860,
      'heading': 160.0,
    },
    {
      'name': 'Chintpurni Hostel',
      'lat': 30.967394,
      'lng': 76.468531,
      'heading': 180.0,
    },
    {
      'name': 'Ravi Hostel & Utility Block',
      'lat': 30.966900,
      'lng': 76.469900,
      'heading': 210.0,
    },
    {
      'name': 'S. Bhatnagar Academic Block',
      'lat': 30.969016,
      'lng': 76.470604,
      'heading': 240.0,
    },
    {
      'name': 'Satish Dhawan Block',
      'lat': 30.968875,
      'lng': 76.471732,
      'heading': 270.0,
    },
    {
      'name': 'Nalanda Library Junction',
      'lat': 30.967083,
      'lng': 76.473196,
      'heading': 295.0,
    },
    {
      'name': 'M. Visvesvaraya Admin Block',
      'lat': 30.968648,
      'lng': 76.473274,
      'heading': 320.0,
    },
    {
      'name': 'J.C. Bose Block',
      'lat': 30.968850,
      'lng': 76.474774,
      'heading': 340.0,
    },
    {
      'name': 'Main Gate Campus Entrance',
      'lat': 30.971321,
      'lng': 76.473160,
      'heading': 15.0,
    },
  ];

  int get totalSeats => 32;
  int get onboardedCount =>
      currentBusTickets.where((t) => t.isConfirmed).length;

  final Set<String> _notifiedRequestIds = {};
  bool _hasInitializedRequestNotifications = false;

  void _initData() {
    DriverNotificationService.initialize();

    // Ensure database carts exist
    _firebaseService.ensureDefaultCartsExist();

    // Stream vehicles dynamically from the database and bind ONLY the Admin-assigned cart
    _cartsSub = _firebaseService.streamAvailableCarts().listen((carts) {
      _availableCarts = carts;
      final myName = (driverUser?.name ?? '').trim().toLowerCase();
      final myEmail = (driverUser?.email ?? '').trim().toLowerCase();
      final myId = (driverUser?.driverId ?? '').trim().toLowerCase();

      VehicleCart? matchedCart;
      for (final cart in carts) {
        final cName = (cart.driverName ?? '').trim().toLowerCase();
        final cEmail = (cart.driverEmail ?? '').trim().toLowerCase();
        final cId = (cart.driverId ?? '').trim().toLowerCase();
        final matchesId = myId.isNotEmpty && cId.isNotEmpty && cId == myId;
        final matchesEmail =
            myEmail.isNotEmpty && cEmail.isNotEmpty && cEmail == myEmail;
        final matchesName =
            myName.isNotEmpty && cName.isNotEmpty && cName == myName;
        if (matchesId || matchesEmail || matchesName) {
          matchedCart = cart;
          break;
        }
      }

      final nextCartId = matchedCart?.id ?? '';
      if (nextCartId != _selectedCart) {
        if (_isOnline && _selectedCart.isNotEmpty) {
          _firebaseService.setVehicleOffline(_selectedCart);
        }
        _selectedCart = nextCartId;
        _subscribeToAssignedRides();
        if (_isOnline && _selectedCart.isNotEmpty) {
          _syncLocationToFirebase();
        }
      }
      notifyListeners();
    });

    // Stream ONLY rides assigned by EV Admin to this cart (no unassigned requests)
    _subscribeToAssignedRides();

    _initDeviceBattery();

    // Stream real-time ride history dynamically from Firebase for this driver
    final effectiveDriverId = driverUser?.driverId ?? '4A8F10CD';

    // Stream real-time completed ride history from Firebase
    _historySub = _firebaseService
        .streamDriverRideHistory(effectiveDriverId, driverUser?.uid)
        .listen((liveHistory) {
          _rideHistory.clear();
          _rideHistory.addAll(liveHistory);
          notifyListeners();
        });

    // Stream real-time passenger tickets from Firebase
    _ticketsSub = _firebaseService.streamTickets().listen((liveTickets) {
      _tickets.clear();
      _tickets.addAll(liveTickets);
      _autoUpdateOccupancy();
      notifyListeners();
    });

    // Initialize day timetable and stream scheduled buses from Firestore
    _updateAvailableBuses();
    _resubscribeDaySchedule();

    _busesSub = _firebaseService.streamBuses().listen((buses) {
      _rawFirestoreBuses = buses;
      _updateAvailableBuses();
      notifyListeners();
    });

    // Probe hardware GPS for initial phone location
    _checkInitialDeviceLocation();
  }

  /// Opens the phone's native location settings screen.
  Future<void> openLocationSettings() async {
    await _locationService.openLocationSettings();
  }

  /// Checks whether native location provider / GPS is enabled on the device.
  Future<bool> checkLocationEnabled() async {
    return await _locationService.isLocationServiceEnabled();
  }

  /// Checks whether location permission is granted.
  Future<bool> checkLocationPermission() async {
    return await _locationService.checkPermission();
  }

  /// Determines if a departure time string (e.g. "08:15 AM", "03:10 PM", "14:30") has passed today.
  /// A buffer of 15 minutes is added so that boarding / departing buses are not abruptly hidden.
  static bool isDepartureTimeGone(String timeStr, {int bufferMinutes = 15}) {
    if (timeStr.trim().isEmpty) return false;
    final now = DateTime.now();
    try {
      final t = timeStr.trim().toUpperCase();
      final isPm = t.endsWith('PM');
      final isAm = t.endsWith('AM');
      final clean = t.replaceAll('AM', '').replaceAll('PM', '').trim();
      final parts = clean.split(':');
      if (parts.length >= 2) {
        int hour = int.parse(parts[0].trim());
        final minute = int.parse(parts[1].trim());
        if (isPm && hour < 12) hour += 12;
        if (isAm && hour == 12) hour = 0;
        final dep = DateTime(now.year, now.month, now.day, hour, minute);
        return now.isAfter(dep.add(Duration(minutes: bufferMinutes)));
      }
    } catch (e) {
      debugPrint('Error parsing departure time "$timeStr": $e');
    }
    return false;
  }

  /// Filters available buses strictly for today's schedule only.
  void _updateAvailableBuses() {
    final currentDay = todayDayId;

    // 1. Filter raw Firestore buses by today
    final dayFilteredFirestore = _rawFirestoreBuses.where((b) {
      final sDayId = b['scheduleDayId'] as String?;
      if (sDayId != null && sDayId.trim().isNotEmpty) {
        return sDayId.trim().toLowerCase() == currentDay.toLowerCase();
      }
      final day = b['day'] as String?;
      if (day != null && day.trim().isNotEmpty) {
        final dLower = day.trim().toLowerCase();
        return dLower == currentDay.toLowerCase() ||
               dLower == todayName.toLowerCase();
      }
      final days = b['days'];
      if (days is List && days.isNotEmpty) {
        return days.any((d) {
          final dStr = d.toString().trim().toLowerCase();
          return dStr == currentDay.toLowerCase() ||
                 dStr == todayName.toLowerCase();
        });
      }
      final opDays = b['operatingDays'];
      if (opDays is List && opDays.isNotEmpty) {
        return opDays.any((d) {
          final dStr = d.toString().trim().toLowerCase();
          return dStr == currentDay.toLowerCase() ||
                 dStr == todayName.toLowerCase();
        });
      }
      // If no day constraint is specified and isActive is not false, it's a daily campus shuttle
      return b['isActive'] != false;
    }).toList();

    if (dayFilteredFirestore.isNotEmpty) {
      _availableBuses = dayFilteredFirestore;
    } else {
      // 2. Fallback to Official timetable dataset strictly for today
      final daySchedule =
          OfficialBusScheduleData.allDefaultSchedules[currentDay] ??
              OfficialBusScheduleData.mondaySchedule;
      _availableBuses = daySchedule.trips.where((t) => t.isActive).map((trip) {
        return {
          'id': 'sched_${currentDay}_${trip.id}',
          'route': trip.title,
          'departureTime': trip.departureTime,
          'arrivalTime': trip.arrivalTime,
          'totalSeats': trip.totalSeats,
          'availableSeats': trip.availableSeats,
          'registrationNumber': trip.registrationNumber,
          'scheduleDayId': currentDay,
          'tripNumber': trip.tripNumber,
          'stops': trip.stops.map((s) => s.stopName).toList(),
          'note': trip.note,
          'isOfficial': true,
        };
      }).toList();
    }

    // 3. Filter to ONLY the bus(es) assigned to this driver by Bus Admin
    final myName = (driverUser?.name ?? '').trim().toLowerCase();
    final assignedBuses = _availableBuses.where((b) {
      if (myName.isEmpty) return false;
      final bDriver = (b['driverName'] ?? '').toString().trim().toLowerCase();
      return bDriver.isNotEmpty && bDriver == myName;
    }).toList();

    // 4. Filter out buses whose departure time has already passed today
    final upcomingBuses = assignedBuses.where((b) {
      // If this bus is already selected by the driver, keep it so active trip isn't broken
      if (b['id'] == _selectedBusId && _selectedBusId.isNotEmpty) {
        return true;
      }
      final dep = b['departureTime'] as String? ?? '';
      return !isDepartureTimeGone(dep);
    }).toList();

    _availableBuses = upcomingBuses;

    // Keep selection valid
    if (!_availableBuses.any((b) => b['id'] == _selectedBusId)) {
      _selectedBusId = _availableBuses.isNotEmpty
          ? (_availableBuses.first['id'] as String? ?? '')
          : '';
      _currentStopIndex = 0;
    }

    _autoUpdateOccupancy();
  }

  /// Listens to live customized day bus schedule updates from "bus_schedules" Firestore collection.
  void _resubscribeDaySchedule() {
    _dayScheduleSub?.cancel();
    _dayScheduleSub = _firebaseService
        .streamBusScheduleForDay(todayDayId)
        .listen((data) {
      if (data != null && data['trips'] is List && (data['trips'] as List).isNotEmpty) {
        final List<Map<String, dynamic>> customTrips = [];
        for (final item in data['trips'] as List) {
          if (item is Map) {
            final tMap = Map<String, dynamic>.from(item);
            if (tMap['isActive'] == false) continue;
            final stopsRaw = tMap['stops'];
            final List<String> stopsList = [];
            if (stopsRaw is List) {
              for (final s in stopsRaw) {
                if (s is Map && s['stopName'] != null) {
                  stopsList.add(s['stopName'].toString());
                } else if (s != null) {
                  stopsList.add(s.toString());
                }
              }
            }
            customTrips.add({
              'id': tMap['id'] ?? 'custom_${tMap['tripNumber']}',
              'route': tMap['title'] ?? 'Custom Bus Route',
              'departureTime': tMap['departureTime'] ?? '',
              'arrivalTime': tMap['arrivalTime'] ?? '',
              'totalSeats': tMap['totalSeats'] ?? 35,
              'availableSeats': tMap['availableSeats'] ?? 35,
              'registrationNumber': tMap['registrationNumber'] ?? 'PB-12-Bus-01',
              'driverName': tMap['driverName'],
              'driverPhone': tMap['driverPhone'],
              'scheduleDayId': todayDayId,
              'tripNumber': tMap['tripNumber'] ?? 1,
              'stops': stopsList,
              'note': tMap['note'],
            });
          }
        }
        if (customTrips.isNotEmpty) {
          final myName = (driverUser?.name ?? '').trim().toLowerCase();
          final assignedCustom = customTrips.where((b) {
            if (myName.isEmpty) return false;
            final bDriver =
                (b['driverName'] ?? '').toString().trim().toLowerCase();
            return bDriver.isNotEmpty && bDriver == myName;
          }).toList();
          final filtered = assignedCustom.where((b) {
            if (b['id'] == _selectedBusId && _selectedBusId.isNotEmpty) {
              return true;
            }
            final dep = b['departureTime'] as String? ?? '';
            return !isDepartureTimeGone(dep);
          }).toList();
          _availableBuses = filtered;
          if (!_availableBuses.any((b) => b['id'] == _selectedBusId)) {
            _selectedBusId = _availableBuses.isNotEmpty
                ? (_availableBuses.first['id'] as String? ?? '')
                : '';
            _currentStopIndex = 0;
          }
          notifyListeners();
        }
      }
    });
  }

  /// Checks if location permission is already available and reads phone GPS location.
  Future<void> _checkInitialDeviceLocation() async {
    try {
      final hasPerm = await _locationService.checkPermission();
      final isEnabled = await _locationService.isLocationServiceEnabled();
      if (hasPerm && isEnabled) {
        final loc = await _locationService.getCurrentLocation();
        if (loc != null) {
          _applyDeviceLocation(
            lat: loc['latitude']!,
            lng: loc['longitude']!,
            head: loc['heading'] ?? 0.0,
          );
        }
      }
    } catch (e) {
      debugPrint('DriverController checkInitialDeviceLocation notice: $e');
    }
  }

  /// Initializes device battery monitoring from the mobile hardware.
  Future<void> _initDeviceBattery() async {
    try {
      final level = await _batteryPlugin.batteryLevel;
      _battery = level.clamp(0, 100);
      final state = await _batteryPlugin.batteryState;
      _isCharging =
          state == BatteryState.charging || state == BatteryState.full;
      notifyListeners();
    } catch (e) {
      debugPrint('Device battery read notice: $e');
    }

    try {
      _batteryStateSub = _batteryPlugin.onBatteryStateChanged.listen((
        state,
      ) async {
        _isCharging =
            state == BatteryState.charging || state == BatteryState.full;
        try {
          final level = await _batteryPlugin.batteryLevel;
          _battery = level.clamp(0, 100);
        } catch (_) {}
        notifyListeners();
      });
    } catch (e) {
      debugPrint('Battery state stream notice: $e');
    }
  }

  /// Manually reads and updates the latest mobile device battery level.
  Future<void> refreshDeviceBattery() async {
    try {
      final level = await _batteryPlugin.batteryLevel;
      _battery = level.clamp(0, 100);
      final state = await _batteryPlugin.batteryState;
      _isCharging =
          state == BatteryState.charging || state == BatteryState.full;
      notifyListeners();
    } catch (_) {}
  }

  /// Switches mode between 'cart' and 'bus' if not strictly bound to driver email.
  void setDriverMode(String mode) {
    if (driverUser != null) {
      // Role is fixed strictly by driver email. Cannot switch.
      _driverMode = driverUser!.role;
      return;
    }
    if (_driverMode != mode) {
      _driverMode = mode;
      notifyListeners();
    }
  }

  String get selectedCartName {
    if (_selectedCart.isEmpty) return 'No Cart Assigned';
    final match = _availableCarts
        .where((c) => c.id == _selectedCart)
        .firstOrNull;
    if (match != null) return match.name;
    switch (_selectedCart) {
      case 'cart-1':
        return 'EV Cart #1 (Satlej-Academic Loop)';
      case 'cart-2':
        return 'EV Cart #2 (Hostel Shuttle)';
      case 'cart-3':
        return 'EV Cart #3 (Main Gate Express)';
      default:
        return 'EV Cart ($_selectedCart)';
    }
  }

  /// Resolves the nearest named IIT Ropar campus landmark based on current GPS coordinates.
  String _resolveNearestLandmark(double lat, double lng) {
    String closestName = 'IIT Ropar Campus';
    double minSqDist = double.infinity;

    for (final wp in _campusWaypoints) {
      final wpLat = wp['lat'] as double;
      final wpLng = wp['lng'] as double;
      final dLat = (lat - wpLat).abs();
      final dLng = (lng - wpLng).abs();
      final sqDist = (dLat * dLat) + (dLng * dLng);

      if (sqDist < minSqDist) {
        minSqDist = sqDist;
        closestName = wp['name'] as String;
      }
    }

    // ~150m threshold (0.00000225 deg^2)
    if (minSqDist < 0.000005) {
      return closestName;
    } else if (minSqDist < 0.000025) {
      return 'Near $closestName';
    }
    return closestName;
  }

  void _autoAdvanceStopFromGps() {
    final stops = currentBusStops;
    if (!_isBusTripActive || !_hasRealGpsFix || stops.length < 2) return;
    for (var i = _currentStopIndex + 1; i < stops.length; i++) {
      final coord = _resolveBusStopCoord(stops[i]);
      if (coord == null) continue;
      final dist = _haversineMeters(_latitude, _longitude, coord.lat, coord.lng);
      if (dist <= 120.0) {
        _currentStopIndex = i;
      }
    }
  }

  /// Updates local state with real GPS coordinates (6-decimal precision).
  void _applyDeviceLocation({
    required double lat,
    required double lng,
    required double head,
  }) {
    _hasRealGpsFix = true;
    _latitude = double.parse(lat.toStringAsFixed(6));
    _longitude = double.parse(lng.toStringAsFixed(6));
    _heading = double.parse(head.toStringAsFixed(1));
    _currentWaypointName = _resolveNearestLandmark(_latitude, _longitude);
    if (_isBusTripActive) {
      _autoAdvanceStopFromGps();
      syncBusStopToFirestore();
    }
    notifyListeners();
  }

  /// Immediately pushes current 6-decimal coordinates and online status to Firebase "locations".
  void _syncLocationToFirebase() {
    if (_selectedCart.isEmpty) return;
    _firebaseService.updateVehicleLocation(
      cartId: _selectedCart,
      cartName: selectedCartName,
      latitude: double.parse(_latitude.toStringAsFixed(6)),
      longitude: double.parse(_longitude.toStringAsFixed(6)),
      heading: _heading,
      batteryLevel: _battery,
      isOnline: _isOnline,
    );
    if (_isBusTripActive) {
      syncBusStopToFirestore();
    }
  }

  void _subscribeToAssignedRides() {
    _ridesSub?.cancel();
    _requests.clear();
    _ridesSub = _firebaseService
        .streamAssignedRidesForCart(_selectedCart)
        .listen((assignedList) {
      _requests.clear();

      if (assignedList.isNotEmpty) {
        final sorted = List<RideRequest>.from(assignedList)
          ..sort((a, b) {
            final at = a.createdAt ?? DateTime(2000);
            final bt = b.createdAt ?? DateTime(2000);
            return bt.compareTo(at);
          });
        final assigned = sorted.first;

        if (!hasActiveRide || _activeRide?.id == assigned.id) {
          final isNewAssignment = _activeRide?.id != assigned.id;
          _activeRide = assigned;
          _cancellationNotice = null;
          if (isNewAssignment) {
            _listenToActiveRide(assigned.id);
          }
        }

        if (isCartMode && !_notifiedRequestIds.contains(assigned.id)) {
          final now = DateTime.now();
          final isRecent = assigned.createdAt == null ||
              now.difference(assigned.createdAt!).inMinutes < 60;
          if (_hasInitializedRequestNotifications || isRecent) {
            DriverNotificationService.showRideAssignmentNotification(assigned);
          }
          _notifiedRequestIds.add(assigned.id);
        }
      }

      _hasInitializedRequestNotifications = true;
      notifyListeners();
    });
  }

  /// Updates selected cart assignment.
  void setSelectedCart(String cart) {
    if (_selectedCart != cart) {
      if (_isOnline) {
        _firebaseService.setVehicleOffline(_selectedCart);
      }
      _selectedCart = cart;
      _subscribeToAssignedRides();
      if (_isOnline) {
        _syncLocationToFirebase();
      }
      notifyListeners();
    }
  }

  /// Updates cart occupancy status ('Empty', 'Filling', 'Full').
  void setOccupancy(String status) {
    _occupancy = status;
    notifyListeners();
  }

  /// Toggles driver on-duty availability and active vehicle status.
  /// Strictly requires real device GPS to be enabled and location permission granted.
  /// If GPS is off or no real GPS fix is available, prevents the vehicle from going online
  /// and returns false with a descriptive error in [gpsErrorMessage].
  Future<bool> toggleOnlineStatus() async {
    if (_isOnline) {
      _isOnline = false;
      _isBroadcasting = false;
      _locationService.stopListening();
      _heartbeatTimer?.cancel();
      _heartbeatTimer = null;
      _gpsErrorMessage = null;
      await _firebaseService.setVehicleOffline(_selectedCart);
      notifyListeners();
      return true;
    }

    // 1. Check and request location permission
    bool granted = await _locationService.checkPermission();
    if (!granted) {
      granted = await _locationService.requestPermission();
    }
    if (!granted) {
      _isOnline = false;
      _isBroadcasting = false;
      _gpsErrorMessage =
          'Location permission denied. Please grant location permission to go online.';
      notifyListeners();
      return false;
    }

    // 2. Check if device location service (GPS) is turned ON
    final isGpsEnabled = await _locationService.isLocationServiceEnabled();
    if (!isGpsEnabled) {
      _isOnline = false;
      _isBroadcasting = false;
      _gpsErrorMessage =
          'Device GPS is turned OFF. Please turn on Location in phone settings to go online.';
      notifyListeners();
      return false;
    }

    // 3. Acquire real hardware GPS fix (do not go online without real coordinates)
    final loc = await _locationService.getRealGpsFix();
    if (loc == null) {
      _isOnline = false;
      _isBroadcasting = false;
      _gpsErrorMessage =
          'Cannot acquire real GPS fix. Ensure device location is active and you have a GPS signal.';
      notifyListeners();
      return false;
    }

    // 4. Real GPS fix acquired successfully
    _gpsErrorMessage = null;
    _applyDeviceLocation(
      lat: loc['latitude']!,
      lng: loc['longitude']!,
      head: loc['heading'] ?? 0.0,
    );

    _isOnline = true;
    _isBroadcasting = true;

    // 5. Start continuous real-time hardware GPS listener
    _locationService.startListening(
      onUpdate: (lat, lng, head) {
        _applyDeviceLocation(lat: lat, lng: lng, head: head);
        if (_isOnline) {
          _syncLocationToFirebase();
        }
      },
      onLocationDisabled: () {
        debugPrint('Location service disabled detected via native event. Taking vehicle offline.');
        handleLocationDisabledWhileOnline();
      },
    );

    // 6. Start heartbeat timer
    _startHeartbeatTimer();

    // 7. Immediately sync to Firebase "locations"
    _syncLocationToFirebase();
    notifyListeners();
    return true;
  }

  // Bus trip active state & dynamic boarding QR/code
  bool _isBusTripActive = false;
  bool get isBusTripActive => _isBusTripActive;

  String _busBoardingCode = '';
  String get busBoardingCode => _busBoardingCode;
  String get busQrPayload =>
      _busBoardingCode.isNotEmpty ? 'SARTHI:$_busBoardingCode' : '';

  String _generateBoardingCode() {
    final digits = 100000 + Random().nextInt(900000);
    return 'SB-$digits';
  }

  /// Starts the bus trip: verifies location is enabled, enables live online broadcast,
  /// generates a boarding QR code, sets trip active, and resets stop to Stop 1.
  Future<bool> startBusTrip() async {
    final isGpsOn = await checkLocationEnabled();
    if (!isGpsOn) {
      _gpsErrorMessage =
          'Device location is turned OFF. Please turn on Location in settings to start trip.';
      notifyListeners();
      return false;
    }

    if (!_isOnline) {
      final success = await toggleOnlineStatus();
      if (!success) return false;
    }

    _busBoardingCode = _generateBoardingCode();
    _isBusTripActive = true;
    _currentStopIndex = 0;
    _gpsErrorMessage = null;
    syncBusStopToFirestore();
    notifyListeners();
    return true;
  }

  /// Ends the active bus trip and takes vehicle offline.
  Future<void> endBusTrip() async {
    _isBusTripActive = false;
    syncBusStopToFirestore(isCompleted: true);
    _busBoardingCode = '';
    if (_isOnline) {
      await toggleOnlineStatus();
    }
    notifyListeners();
  }

  /// Immediately sets vehicle offline when app closes, detaches, or pauses.
  void setOfflineImmediate() {
    if (_isOnline || _isBusTripActive) {
      _isOnline = false;
      _isBusTripActive = false;
      _isBroadcasting = false;
      _locationService.stopListening();
      _heartbeatTimer?.cancel();
      _heartbeatTimer = null;
      _firebaseService.setVehicleOffline(_selectedCart);
      notifyListeners();
    }
  }

  /// Automatically triggered whenever the device's location service (GPS) is turned OFF
  /// while the driver is online. Takes vehicle offline immediately and notifies listeners.
  void handleLocationDisabledWhileOnline() {
    if (!_isOnline && !_isBusTripActive) return;

    debugPrint('Device location turned off. Taking driver offline immediately.');
    _isOnline = false;
    _isBusTripActive = false;
    _isBroadcasting = false;
    _hasRealGpsFix = false;
    _locationService.stopListening();
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _gpsErrorMessage =
        'Device location was turned off. Vehicle is now offline.';
    _firebaseService.setVehicleOffline(_selectedCart);
    notifyListeners();
  }

  /// Alias for duty toggle to maintain backward compatibility.
  Future<bool> toggleLocationBroadcast() {
    return toggleOnlineStatus();
  }

  /// Periodic heartbeat timer to keep Firebase 'updatedAt' fresh while online.
  /// Also continuously verifies that device location service remains ON.
  void _startHeartbeatTimer() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 3), (_) async {
      if (!_isOnline) return;

      // Continuously verify that the phone's location service is still turned ON
      final isLocationEnabled = await _locationService.isLocationServiceEnabled();
      if (!isLocationEnabled) {
        debugPrint('Location service disabled detected in periodic heartbeat.');
        handleLocationDisabledWhileOnline();
        return;
      }

      // Periodically refresh device battery stats
      refreshDeviceBattery();

      // Only sync real hardware location
      if (_hasRealGpsFix) {
        _syncLocationToFirebase();
      }
      notifyListeners();
    });
  }

  bool get hasActiveRide =>
      _activeRide != null &&
      _activeRide!.status != 'completed' &&
      _activeRide!.status != 'cancelled';

  /// Accepts a student ride request from the queue and sets it as the active trip.
  /// Only 1 active request is allowed at a time until cancelled or completed.
  void acceptRequest(dynamic id) {
    if (hasActiveRide) return;
    final idx = _requests.indexWhere((req) => req.matchesId(id));
    if (idx != -1) {
      final req = _requests.removeAt(idx);
      req.status = 'accepted';
      _activeRide = req;
      _cancellationNotice = null;
      DriverNotificationService.cancelRideNotification(req.id);

      // Update Firestore so passenger app receives the accepted status immediately
      _firebaseService.acceptRideRequest(
        req.id,
        _selectedCart,
        cartName: selectedCartName,
        driverId: driverUser?.driverId ?? '4A8F10CD',
        driverName: driverUser?.name ?? 'DRIVER',
      );

      // Listen for passenger cancellation or status changes in real-time
      _listenToActiveRide(req.id);

      // Auto-enable online status when responding to a ride hail
      notifyListeners();
      if (!_isOnline) {
        toggleOnlineStatus();
      }
    }
  }

  /// Listens to the accepted ride document in Firestore for passenger cancellation.
  void _listenToActiveRide(String rideId) {
    _activeRideSub?.cancel();
    _activeRideSub = _firebaseService
        .streamRide(rideId)
        .listen(
          (ride) {
            if (ride == null) return;

            if (ride.status == 'cancelled') {
              final passenger = _activeRide?.userName ?? 'Passenger';
              final from = _activeRide?.from ?? ride.from;
              final to = _activeRide?.to ?? ride.to;
              _activeRide = null;
              _activeRideSub?.cancel();
              _activeRideSub = null;
              _cancellationNotice =
                  '$passenger cancelled the ride ($from → $to).';
              notifyListeners();
            } else if (ride.status == 'completed' ||
                ride.status == 'rejected') {
              _activeRide = null;
              _activeRideSub?.cancel();
              _activeRideSub = null;
              notifyListeners();
            } else {
              _activeRide = ride;
              notifyListeners();
            }
          },
          onError: (err) {
            debugPrint('Error listening to active ride: $err');
          },
        );
  }

  /// Requests the student on the active EV cart ride to share their live GPS location.
  Future<void> requestActiveRideUserLocation() async {
    final ride = _activeRide;
    if (ride == null) return;
    await _firebaseService.requestUserLocation(ride.id);
  }

  /// Rejects a student ride request from the queue and updates Firestore.
  void rejectRequest(dynamic id) {
    final idx = _requests.indexWhere((req) => req.matchesId(id));
    if (idx != -1) {
      final req = _requests.removeAt(idx);
      _firebaseService.rejectRideRequest(req.id);
      notifyListeners();
    }
  }

  /// Advances the status of the currently active ride.
  void advanceRideStatus() {
    if (_activeRide == null) return;

    if (_activeRide!.status == 'accepted') {
      _activeRide!.status = 'arriving';
      _firebaseService.updateRideStatus(
        _activeRide!.id,
        'arriving',
        driverId: driverUser?.driverId ?? '4A8F10CD',
        driverName: driverUser?.name ?? 'DRIVER',
      );
    } else if (_activeRide!.status == 'arriving') {
      _activeRide!.status = 'in_progress';
      _firebaseService.updateRideStatus(
        _activeRide!.id,
        'in_progress',
        driverId: driverUser?.driverId ?? '4A8F10CD',
        driverName: driverUser?.name ?? 'DRIVER',
      );
    } else if (_activeRide!.status == 'in_progress') {
      _activeRide!.status = 'completed';
      final completedTrip = _activeRide!;
      _firebaseService.updateRideStatus(
        completedTrip.id,
        'completed',
        driverId: driverUser?.driverId ?? '4A8F10CD',
        driverName: driverUser?.name ?? 'DRIVER',
        cartId: _selectedCart,
      );
      final historyEntry = RideRequest(
        id: completedTrip.id,
        from: completedTrip.from,
        to: completedTrip.to,
        time: 'Just now',
        status: 'completed',
        userName: completedTrip.userName,
        driverId: driverUser?.driverId ?? '4A8F10CD',
        driverName: driverUser?.name ?? 'DRIVER',
        assignedCartId: _selectedCart,
        completedAt: DateTime.now(),
      );
      _rideHistory.removeWhere((r) => r.id == historyEntry.id);
      _rideHistory.insert(0, historyEntry);

      _activeRideSub?.cancel();
      _activeRideSub = null;
      _activeRide = null; // trip finished
    }
    notifyListeners();
  }

  /// Cancels the active ride.
  void cancelActiveRide() {
    _activeRideSub?.cancel();
    _activeRideSub = null;
    if (_activeRide != null) {
      _firebaseService.updateRideStatus(
        _activeRide!.id,
        'cancelled',
        cartId: _selectedCart,
      );
    }
    _activeRide = null;
    notifyListeners();
  }

  /// Extracts ticket code from potential QR contents (plain, JSON, or URL).
  String _parseTicketCode(String raw) {
    final trimmed = raw.trim();
    if (trimmed.startsWith('{') && trimmed.contains('id')) {
      final idMatch = RegExp(r'"id"\s*:\s*"([^"]+)"').firstMatch(trimmed);
      if (idMatch != null) {
        return idMatch.group(1)!.trim().toUpperCase();
      }
    }

    final regExp = RegExp(r'TKT-\d+', caseSensitive: false);
    final match = regExp.firstMatch(trimmed);
    if (match != null) {
      return match.group(0)!.toUpperCase();
    }
    return trimmed.toUpperCase();
  }

  /// Verifies a ticket code directly against Firestore database and updates confirmation.
  /// Strict verification: ticket MUST belong to the driver's current bus / route!
  Future<bool> verifyTicket(String? code) async {
    if (code == null) return false;
    final cleanCode = _parseTicketCode(code);
    if (cleanCode.isEmpty) {
      _scanResultType = 'error';
      _scanResultText = '✕ Empty or unreadable barcode data.';
      notifyListeners();
      return false;
    }

    _lastScannedTicketId = cleanCode;

    final currentBus = selectedBus;
    final expectedBusId = currentBus?['id'] as String? ?? _selectedBusId;
    final expectedRoute = currentBus?['route'] as String?;
    final expectedBusReg = currentBus?['registrationNumber'] as String?;
    final expectedDepTime = currentBus?['departureTime'] as String?;

    // Verify directly in Firestore database with bus matching validation
    final result = await _firebaseService.verifyAndConfirmTicket(
      ticketId: cleanCode,
      driverId: driverUser?.uid,
      driverName: driverUser?.name,
      expectedBusId: expectedBusId,
      expectedRoute: expectedRoute,
      expectedBusRegistration: expectedBusReg,
      expectedDepartureTime: expectedDepTime,
    );

    if (result['wrongBus'] == true) {
      final reason = result['reason'] as String?;
      _scanResultType = 'error';
      _scanResultText = reason != null && reason.isNotEmpty
          ? '⛔ $reason'
          : '⛔ WRONG BUS / ROUTE!\nTicket $cleanCode is for another bus and cannot be scanned on this trip ($currentRouteTitle).';
      notifyListeners();
      return false;
    }

    if (result['success'] == true) {
      final passenger = result['userName'] as String? ?? 'Student';
      final route = result['route'] as String? ?? currentBusRoute;
      final busNo = result['busNo'] as String? ?? currentBusRegistration;
      final depTime = result['departureTime'] as String? ?? (expectedDepTime ?? '');
      final pickup = result['pickup'] as String? ?? '';
      final destination = result['destination'] as String? ?? '';

      final dynamicTicket = BusTicket(
        id: cleanCode,
        route: route,
        time: depTime.isNotEmpty ? depTime : 'Today',
        busNo: busNo,
        busId: expectedBusId,
        status: 'Used (Onboarded)',
        passengerName: passenger,
        pickup: pickup,
        drop: destination,
        verifiedAt: DateTime.now(),
      );
      _tickets.removeWhere((t) => t.id == cleanCode);
      _tickets.insert(0, dynamicTicket);

      _scanResultType = 'success';
      _scanResultText =
          '✓ Ticket $cleanCode Verified Successfully!\nPassenger: $passenger ($pickup ➔ $destination)';
      _autoUpdateOccupancy();
      syncBusStopToFirestore();
      notifyListeners();
      return true;
    } else if (result['alreadyUsed'] == true) {
      final isComp = result['isCompleted'] == true;
      _scanResultType = isComp ? 'error' : 'warning';
      _scanResultText = isComp
          ? '⛔ Ticket $cleanCode has ALREADY BEEN COMPLETED / CONSUMED and cannot be used again!'
          : '⚠ Ticket $cleanCode was ALREADY USED (Onboarded)!';
      notifyListeners();
      return false;
    } else if (result['reason'] == 'Firestore database connection not available.') {
      // Safe offline/test development fallback when native Firebase is not initialized
      final localIdx = _tickets.indexWhere((t) => t.id == cleanCode);
      if (localIdx != -1) {
        final t = _tickets[localIdx];
        if (t.isCompleted) {
          _scanResultType = 'error';
          _scanResultText =
              '⛔ Ticket $cleanCode has ALREADY BEEN COMPLETED / CONSUMED and cannot be used again!';
          notifyListeners();
          return false;
        }
        if (t.isConfirmed) {
          _scanResultType = 'warning';
          _scanResultText = '⚠ Ticket $cleanCode was ALREADY USED (Onboarded)!';
          notifyListeners();
          return false;
        }

        final matches = isTicketMatchingBus(
          t,
          busId: expectedBusId,
          route: expectedRoute ?? '',
          depTime: expectedDepTime ?? '',
          busRegistration: expectedBusReg,
        );

        if (!matches) {
          _scanResultType = 'error';
          _scanResultText =
              '⛔ WRONG BUS / ROUTE!\nTicket $cleanCode is for:\n👉 ${t.route}${t.time.isNotEmpty ? " (${t.time})" : ""}\n\nIt CANNOT be scanned on this bus ($currentRouteTitle).';
          notifyListeners();
          return false;
        }

        t.status = 'Used (Onboarded)';
        _scanResultType = 'success';
        _scanResultText =
            '✓ Ticket $cleanCode Verified Successfully!\nPassenger: ${t.passengerName}';
        _autoUpdateOccupancy();
        syncBusStopToFirestore();
        notifyListeners();
        return true;
      } else {
        _scanResultType = 'error';
        _scanResultText = '✕ Invalid Ticket ID ($cleanCode).';
        notifyListeners();
        return false;
      }
    } else {
      _scanResultType = 'error';
      _scanResultText =
          '✕ ${result['reason'] ?? 'Invalid Ticket ID ($cleanCode).'}';
      notifyListeners();
      return false;
    }
  }

  /// Manually unboards a passenger: marks ticket status in Firestore as 'Completed' (isUsed: true, isCompleted: true).
  /// This consumes the ticket so it cannot be used further, decrements onboarded passenger count,
  /// and updates available seats across all student apps.
  Future<bool> unboardTicket(String? ticketId) async {
    if (ticketId == null) return false;
    final cleanCode = _parseTicketCode(ticketId);
    if (cleanCode.isEmpty) return false;

    final success = await _firebaseService.unboardTicket(ticketId: cleanCode);

    // Update local ticket list
    final idx = _tickets.indexWhere(
      (t) => t.id.trim().toUpperCase() == cleanCode.trim().toUpperCase(),
    );
    if (idx != -1) {
      _tickets[idx].status = 'Completed';
    }

    _scanResultType = 'success';
    _scanResultText = '✓ Passenger $cleanCode unboarded. Ticket marked as Completed.';
    _lastScannedTicketId = null;
    _autoUpdateOccupancy();
    syncBusStopToFirestore();
    notifyListeners();
    return success;
  }

  void _autoUpdateOccupancy() {
    final count = onboardedCount;
    if (count == 0) {
      _occupancy = 'Empty';
    } else if (count >= 24) {
      _occupancy = 'Full';
    } else {
      _occupancy = 'Filling';
    }
  }

  @override
  void dispose() {
    _batteryStateSub?.cancel();
    _cartsSub?.cancel();
    _ridesSub?.cancel();
    _activeRideSub?.cancel();
    _historySub?.cancel();
    _ticketsSub?.cancel();
    _busesSub?.cancel();
    _dayScheduleSub?.cancel();
    _locationService.stopListening();
    _heartbeatTimer?.cancel();
    if (_isOnline) {
      _firebaseService.setVehicleOffline(_selectedCart);
    }
    super.dispose();
  }
}
