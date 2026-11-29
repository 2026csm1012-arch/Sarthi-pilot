import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:sarthi_pilot/models/ride_request.dart';

/// Native Android local notification helper for incoming EV cart ride requests.
class DriverNotificationService {
  static const MethodChannel _channel =
      MethodChannel('com.sarthi.pilot/notifications');
  static bool _initialized = false;

  static Future<void> initialize() async {
    if (_initialized || kIsWeb) return;
    try {
      await _channel.invokeMethod<bool>('initialize');
      _initialized = true;
    } catch (e) {
      debugPrint('DriverNotificationService init notice: $e');
    }
  }

  static Future<void> showRideAssignmentNotification(RideRequest req) async {
    if (kIsWeb) return;
    try {
      await initialize();
      final purposePart = req.formattedPurpose.isNotEmpty
          ? ' · Purpose: ${req.formattedPurpose}'
          : '';
      await _channel.invokeMethod<bool>('showNotification', {
        'id': req.numericId,
        'title': 'New Ride Assigned by Admin',
        'body': '${req.from} → ${req.to} · ${req.userName}$purposePart',
      });
    } catch (e) {
      debugPrint('DriverNotificationService assignment notice: $e');
    }
  }

  static Future<void> showRideRequestNotification(RideRequest req) async {
    if (kIsWeb) return;
    try {
      await initialize();
      final purposePart = req.formattedPurpose.isNotEmpty
          ? ' · Purpose: ${req.formattedPurpose}'
          : '';
      await _channel.invokeMethod<bool>('showNotification', {
        'id': req.numericId,
        'title': 'New EV Cart Request',
        'body': '${req.from} → ${req.to}$purposePart',
      });
    } catch (e) {
      debugPrint('DriverNotificationService show notice: $e');
    }
  }

  static Future<void> cancelRideNotification(String rideId) async {
    if (kIsWeb) return;
    try {
      await _channel.invokeMethod<bool>('cancelNotification', {
        'id': int.tryParse(rideId) ?? rideId.hashCode,
      });
    } catch (e) {
      debugPrint('DriverNotificationService cancel notice: $e');
    }
  }
}

