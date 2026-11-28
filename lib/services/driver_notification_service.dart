import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:sarthi_pilot/models/ride_request.dart';

/// Service managing native local phone notifications for incoming EV cart ride
/// requests and handling notification-tap deep links into the request modal.
class DriverNotificationService {
  static const MethodChannel _methodChannel =
      MethodChannel('com.sarthi.pilot/notifications');
  static const EventChannel _eventChannel =
      EventChannel('com.sarthi.pilot/notification_taps');

  final StreamController<String> _tapController =
      StreamController<String>.broadcast();
  StreamSubscription<dynamic>? _nativeTapSub;
  String? _unconsumedTapRideId;
  bool _initialized = false;

  /// Broadcast stream of `rideId` emitted whenever the driver taps a phone
  /// notification for a ride request.
  Stream<String> get onNotificationTap => _tapController.stream;

  /// Initializes the Android high-priority notification channel and hooks up
  /// notification tap events.
  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    try {
      await _methodChannel.invokeMethod<void>('initialize');
    } catch (e) {
      debugPrint('DriverNotificationService initialize notice: $e');
    }

    try {
      _nativeTapSub = _eventChannel.receiveBroadcastStream().listen(
        (dynamic data) {
          if (data is String && data.trim().isNotEmpty) {
            final rideId = data.trim();
            if (_tapController.hasListener) {
              _tapController.add(rideId);
            } else {
              _unconsumedTapRideId = rideId;
            }
          }
        },
        onError: (dynamic err) {
          debugPrint('DriverNotificationService tap stream error: $err');
        },
      );
    } catch (e) {
      debugPrint('DriverNotificationService event stream notice: $e');
    }
  }

  /// Requests Android 13+ notification permission if needed.
  Future<bool> requestPermission() async {
    try {
      final granted =
          await _methodChannel.invokeMethod<bool>('requestPermission');
      return granted ?? true;
    } catch (e) {
      debugPrint('DriverNotificationService requestPermission notice: $e');
      return false;
    }
  }

  /// Displays a heads-up phone notification for an incoming EV cart request.
  Future<void> showRideRequestNotification(RideRequest request) async {
    await initialize();
    final purposeLine = request.formattedPurpose.isNotEmpty
        ? 'Purpose: ${request.formattedPurpose}'
        : 'Tap to review and accept or reject';
    final title = 'New EV Cart Request · ${request.userName}';
    final body = '${request.from} → ${request.to}\n$purposeLine';

    try {
      await _methodChannel.invokeMethod<void>('showRideRequestNotification', {
        'rideId': request.id,
        'title': title,
        'body': body,
        'pickup': request.from,
        'drop': request.to,
        'studentName': request.userName,
        'purpose': request.formattedPurpose,
      });
    } catch (e) {
      debugPrint('DriverNotificationService showRideRequest notice: $e');
    }
  }

  /// Dismisses the phone notification associated with [rideId].
  Future<void> cancelRideNotification(String rideId) async {
    try {
      await _methodChannel.invokeMethod<void>('cancelRideNotification', {
        'rideId': rideId,
      });
    } catch (e) {
      debugPrint('DriverNotificationService cancel notice: $e');
    }
  }

  /// Returns and clears any `rideId` that cold-launched the app from a
  /// notification tap.
  Future<String?> consumeInitialNotificationRideId() async {
    if (_unconsumedTapRideId != null) {
      final buffered = _unconsumedTapRideId;
      _unconsumedTapRideId = null;
      return buffered;
    }
    try {
      final rideId = await _methodChannel
          .invokeMethod<String?>('getInitialNotificationRideId');
      if (rideId != null && rideId.trim().isNotEmpty) {
        return rideId.trim();
      }
    } catch (e) {
      debugPrint('DriverNotificationService initialRideId notice: $e');
    }
    return null;
  }

  void dispose() {
    _nativeTapSub?.cancel();
    _nativeTapSub = null;
    if (!_tapController.isClosed) {
      _tapController.close();
    }
  }
}
