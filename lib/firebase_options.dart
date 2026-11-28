// Firebase configuration loaded from compile-time `--dart-define` /
// `--dart-define-from-file=env.json` values (never commit real API keys).
// ignore_for_file: type=lint
import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;

/// Environment-backed [FirebaseOptions] for the Sarthi Pilot driver app.
class DefaultFirebaseOptions {
  static const _webApiKey = String.fromEnvironment('FIREBASE_WEB_API_KEY');
  static const _webAppId = String.fromEnvironment('FIREBASE_WEB_APP_ID');
  static const _webMeasurementId =
      String.fromEnvironment('FIREBASE_WEB_MEASUREMENT_ID');

  static const _androidApiKey =
      String.fromEnvironment('FIREBASE_ANDROID_API_KEY');
  static const _androidAppId =
      String.fromEnvironment('FIREBASE_ANDROID_APP_ID');

  static const _iosApiKey = String.fromEnvironment('FIREBASE_IOS_API_KEY');
  static const _iosAppId = String.fromEnvironment('FIREBASE_IOS_APP_ID');
  static const _iosClientId = String.fromEnvironment('FIREBASE_IOS_CLIENT_ID');
  static const _iosBundleId = String.fromEnvironment('FIREBASE_IOS_BUNDLE_ID');

  static const _projectId = String.fromEnvironment('FIREBASE_PROJECT_ID');
  static const _senderId =
      String.fromEnvironment('FIREBASE_MESSAGING_SENDER_ID');
  static const _authDomain = String.fromEnvironment('FIREBASE_AUTH_DOMAIN');
  static const _storageBucket =
      String.fromEnvironment('FIREBASE_STORAGE_BUCKET');

  /// Returns true when `--dart-define` Firebase options are configured for the
  /// current platform.
  static bool get isConfigured {
    if (kIsWeb) {
      return _webApiKey.isNotEmpty &&
          _webAppId.isNotEmpty &&
          _projectId.isNotEmpty;
    }
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return _androidApiKey.isNotEmpty &&
            _androidAppId.isNotEmpty &&
            _projectId.isNotEmpty;
      case TargetPlatform.iOS:
        return _iosApiKey.isNotEmpty &&
            _iosAppId.isNotEmpty &&
            _projectId.isNotEmpty;
      default:
        return false;
    }
  }

  static String _require(String value, String name) {
    if (value.isEmpty) {
      throw StateError(
        'Missing compile-time environment variable "$name". '
        'Pass --dart-define-from-file=env.json (see env.example.json).',
      );
    }
    return value;
  }

  static FirebaseOptions get currentPlatform {
    if (kIsWeb) {
      return web;
    }
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return android;
      case TargetPlatform.iOS:
        return ios;
      case TargetPlatform.macOS:
        throw UnsupportedError(
          'DefaultFirebaseOptions have not been configured for macos.',
        );
      case TargetPlatform.windows:
        throw UnsupportedError(
          'DefaultFirebaseOptions have not been configured for windows.',
        );
      case TargetPlatform.linux:
        throw UnsupportedError(
          'DefaultFirebaseOptions have not been configured for linux.',
        );
      default:
        throw UnsupportedError(
          'DefaultFirebaseOptions are not supported for this platform.',
        );
    }
  }

  static FirebaseOptions get web => FirebaseOptions(
    apiKey: _require(_webApiKey, 'FIREBASE_WEB_API_KEY'),
    appId: _require(_webAppId, 'FIREBASE_WEB_APP_ID'),
    messagingSenderId: _require(_senderId, 'FIREBASE_MESSAGING_SENDER_ID'),
    projectId: _require(_projectId, 'FIREBASE_PROJECT_ID'),
    authDomain: _authDomain.isNotEmpty ? _authDomain : null,
    storageBucket: _storageBucket.isNotEmpty ? _storageBucket : null,
    measurementId: _webMeasurementId.isNotEmpty ? _webMeasurementId : null,
  );

  static FirebaseOptions get android => FirebaseOptions(
    apiKey: _require(_androidApiKey, 'FIREBASE_ANDROID_API_KEY'),
    appId: _require(_androidAppId, 'FIREBASE_ANDROID_APP_ID'),
    messagingSenderId: _require(_senderId, 'FIREBASE_MESSAGING_SENDER_ID'),
    projectId: _require(_projectId, 'FIREBASE_PROJECT_ID'),
    storageBucket: _storageBucket.isNotEmpty ? _storageBucket : null,
  );

  static FirebaseOptions get ios => FirebaseOptions(
    apiKey: _require(_iosApiKey, 'FIREBASE_IOS_API_KEY'),
    appId: _require(_iosAppId, 'FIREBASE_IOS_APP_ID'),
    messagingSenderId: _require(_senderId, 'FIREBASE_MESSAGING_SENDER_ID'),
    projectId: _require(_projectId, 'FIREBASE_PROJECT_ID'),
    storageBucket: _storageBucket.isNotEmpty ? _storageBucket : null,
    iosClientId: _iosClientId.isNotEmpty ? _iosClientId : null,
    iosBundleId: _iosBundleId.isNotEmpty ? _iosBundleId : null,
  );
}
