package com.example.sarthi_pilot

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.os.Build
import android.os.Bundle
import android.os.Looper
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity(), LocationListener {
    private val METHOD_CHANNEL = "com.sarthi.pilot/location"
    private val EVENT_CHANNEL = "com.sarthi.pilot/location_stream"
    private val NOTIFICATION_METHOD_CHANNEL = "com.sarthi.pilot/notifications"
    private val NOTIFICATION_EVENT_CHANNEL = "com.sarthi.pilot/notification_taps"
    private val PERMISSION_REQUEST_CODE = 5001
    private val NOTIFICATION_PERMISSION_REQUEST_CODE = 5002
    private val NOTIFICATION_CHANNEL_ID = "sarthi_pilot_ride_requests"
    private val EXTRA_RIDE_ID = "rideId"

    private var locationManager: LocationManager? = null
    private var eventSink: EventChannel.EventSink? = null
    private var notificationTapSink: EventChannel.EventSink? = null
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingNotificationPermissionResult: MethodChannel.Result? = null
    private var pendingNotificationRideId: String? = null
    private var lastLocation: Location? = null
    private var providersReceiver: BroadcastReceiver? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val initialRideId = intent?.getStringExtra(EXTRA_RIDE_ID)
        if (!initialRideId.isNullOrBlank()) {
            pendingNotificationRideId = initialRideId
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val rideId = intent.getStringExtra(EXTRA_RIDE_ID)
        if (!rideId.isNullOrBlank()) {
            val sink = notificationTapSink
            if (sink != null) {
                runOnUiThread { sink.success(rideId) }
            } else {
                pendingNotificationRideId = rideId
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        locationManager = getSystemService(Context.LOCATION_SERVICE) as LocationManager

        val filter = IntentFilter(LocationManager.PROVIDERS_CHANGED_ACTION)
        providersReceiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                notifyLocationStatus()
            }
        }
        try {
            registerReceiver(providersReceiver, filter)
        } catch (e: Exception) {
            e.printStackTrace()
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, METHOD_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "requestPermission" -> {
                    if (hasPermission()) {
                        result.success(true)
                    } else {
                        pendingPermissionResult = result
                        ActivityCompat.requestPermissions(
                            this,
                            arrayOf(
                                Manifest.permission.ACCESS_FINE_LOCATION,
                                Manifest.permission.ACCESS_COARSE_LOCATION
                            ),
                            PERMISSION_REQUEST_CODE
                        )
                    }
                }
                "checkPermission" -> {
                    result.success(hasPermission())
                }
                "isLocationEnabled" -> {
                    val lm = locationManager ?: (getSystemService(Context.LOCATION_SERVICE) as LocationManager)
                    val gps = try { lm.isProviderEnabled(LocationManager.GPS_PROVIDER) } catch (e: Exception) { false }
                    val net = try { lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER) } catch (e: Exception) { false }
                    result.success(gps || net)
                }
                "openLocationSettings" -> {
                    try {
                        val intent = android.content.Intent(android.provider.Settings.ACTION_LOCATION_SOURCE_SETTINGS)
                        intent.addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("SETTINGS_ERROR", e.message, null)
                    }
                }
                "getCurrentLocation" -> {
                    val loc = lastLocation ?: getBestLocation()
                    if (loc != null) {
                        result.success(
                            mapOf(
                                "latitude" to loc.latitude,
                                "longitude" to loc.longitude,
                                "heading" to loc.bearing.toDouble(),
                                "accuracy" to loc.accuracy.toDouble()
                            )
                        )
                    } else {
                        // If no cached location yet, kick off listening and return null
                        if (hasPermission()) {
                            startLocationListening()
                        }
                        result.success(null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, EVENT_CHANNEL).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    startLocationListening()
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                    stopLocationListening()
                }
            }
        )

        ensureNotificationChannel()

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, NOTIFICATION_METHOD_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "initialize" -> {
                    ensureNotificationChannel()
                    result.success(true)
                }
                "requestPermission" -> {
                    if (hasNotificationPermission()) {
                        result.success(true)
                    } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        pendingNotificationPermissionResult = result
                        ActivityCompat.requestPermissions(
                            this,
                            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                            NOTIFICATION_PERMISSION_REQUEST_CODE
                        )
                    } else {
                        result.success(true)
                    }
                }
                "showRideRequestNotification" -> {
                    val rideId = call.argument<String>("rideId")?.trim().orEmpty()
                    val title = call.argument<String>("title") ?: "New EV Cart Request"
                    val body = call.argument<String>("body") ?: "Tap to view ride request details."
                    if (rideId.isEmpty()) {
                        result.success(false)
                    } else {
                        showRideRequestNotification(rideId, title, body)
                        result.success(true)
                    }
                }
                "cancelRideNotification" -> {
                    val rideId = call.argument<String>("rideId")?.trim().orEmpty()
                    if (rideId.isNotEmpty()) {
                        NotificationManagerCompat.from(this).cancel(rideId.hashCode())
                    }
                    result.success(true)
                }
                "getInitialNotificationRideId" -> {
                    val rideId = pendingNotificationRideId
                    pendingNotificationRideId = null
                    result.success(rideId)
                }
                else -> result.notImplemented()
            }
        }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, NOTIFICATION_EVENT_CHANNEL).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    notificationTapSink = events
                    val pending = pendingNotificationRideId
                    if (!pending.isNullOrBlank()) {
                        pendingNotificationRideId = null
                        runOnUiThread { events?.success(pending) }
                    }
                }

                override fun onCancel(arguments: Any?) {
                    notificationTapSink = null
                }
            }
        )
    }

    private fun hasNotificationPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            return true
        }
        return ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.POST_NOTIFICATIONS
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (nm.getNotificationChannel(NOTIFICATION_CHANNEL_ID) == null) {
                val soundUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
                val audioAttributes = AudioAttributes.Builder()
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                    .build()
                val channel = NotificationChannel(
                    NOTIFICATION_CHANNEL_ID,
                    "EV Cart Ride Requests",
                    NotificationManager.IMPORTANCE_HIGH
                ).apply {
                    description = "Alerts for incoming student EV cart ride requests"
                    enableVibration(true)
                    enableLights(true)
                    setSound(soundUri, audioAttributes)
                }
                nm.createNotificationChannel(channel)
            }
        }
    }

    private fun showRideRequestNotification(rideId: String, title: String, body: String) {
        if (!hasNotificationPermission()) {
            return
        }
        ensureNotificationChannel()

        val tapIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(EXTRA_RIDE_ID, rideId)
        }
        val pendingIntentFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val pendingIntent = PendingIntent.getActivity(
            this,
            rideId.hashCode(),
            tapIntent,
            pendingIntentFlags
        )

        val builder = NotificationCompat.Builder(this, NOTIFICATION_CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setDefaults(NotificationCompat.DEFAULT_ALL)
            .setAutoCancel(true)
            .setContentIntent(pendingIntent)

        try {
            NotificationManagerCompat.from(this).notify(rideId.hashCode(), builder.build())
        } catch (e: SecurityException) {
            e.printStackTrace()
        }
    }

    private fun hasPermission(): Boolean {
        val fine = ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION)
        val coarse = ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_COARSE_LOCATION)
        return fine == PackageManager.PERMISSION_GRANTED || coarse == PackageManager.PERMISSION_GRANTED
    }

    private fun startLocationListening() {
        if (!hasPermission()) return

        try {
            val lm = locationManager ?: return

            val providers = listOf(
                LocationManager.GPS_PROVIDER,
                LocationManager.NETWORK_PROVIDER,
                LocationManager.PASSIVE_PROVIDER
            )

            for (provider in providers) {
                if (lm.isProviderEnabled(provider)) {
                    lm.requestLocationUpdates(
                        provider,
                        1000L,
                        0.5f,
                        this,
                        Looper.getMainLooper()
                    )
                }
            }

            // Immediately emit best known location if available
            val current = getBestLocation()
            if (current != null) {
                onLocationChanged(current)
            }
        } catch (e: SecurityException) {
            e.printStackTrace()
        }
    }

    private fun stopLocationListening() {
        try {
            locationManager?.removeUpdates(this)
        } catch (e: Exception) {
            e.printStackTrace()
        }
    }

    private fun getBestLocation(): Location? {
        if (!hasPermission()) return null
        try {
            val lm = locationManager ?: return null
            var bestLoc: Location? = null

            val providers = listOf(
                LocationManager.GPS_PROVIDER,
                LocationManager.NETWORK_PROVIDER,
                LocationManager.PASSIVE_PROVIDER
            )

            for (provider in providers) {
                try {
                    val loc = lm.getLastKnownLocation(provider) ?: continue
                    if (bestLoc == null || loc.time > bestLoc.time || loc.accuracy < bestLoc.accuracy) {
                        bestLoc = loc
                    }
                } catch (e: Exception) {
                    // Ignore provider specific errors
                }
            }
            return bestLoc
        } catch (e: SecurityException) {
            return null
        }
    }

    override fun onLocationChanged(location: Location) {
        lastLocation = location
        runOnUiThread {
            eventSink?.success(
                mapOf(
                    "latitude" to location.latitude,
                    "longitude" to location.longitude,
                    "heading" to location.bearing.toDouble(),
                    "accuracy" to location.accuracy.toDouble()
                )
            )
        }
    }

    private fun notifyLocationStatus() {
        val lm = locationManager ?: (getSystemService(Context.LOCATION_SERVICE) as? LocationManager)
        val gps = try { lm?.isProviderEnabled(LocationManager.GPS_PROVIDER) == true } catch (e: Exception) { false }
        val net = try { lm?.isProviderEnabled(LocationManager.NETWORK_PROVIDER) == true } catch (e: Exception) { false }
        val isEnabled = gps || net

        runOnUiThread {
            eventSink?.success(
                mapOf(
                    "event" to if (isEnabled) "location_enabled" else "location_disabled",
                    "isLocationEnabled" to isEnabled
                )
            )
        }
    }

    override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
    override fun onProviderEnabled(provider: String) {
        notifyLocationStatus()
        startLocationListening()
    }
    override fun onProviderDisabled(provider: String) {
        notifyLocationStatus()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == PERMISSION_REQUEST_CODE) {
            val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingPermissionResult?.success(granted)
            pendingPermissionResult = null
            if (granted) {
                startLocationListening()
            }
        } else if (requestCode == NOTIFICATION_PERMISSION_REQUEST_CODE) {
            val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingNotificationPermissionResult?.success(granted)
            pendingNotificationPermissionResult = null
        }
    }

    override fun onDestroy() {
        stopLocationListening()
        providersReceiver?.let {
            try {
                unregisterReceiver(it)
            } catch (e: Exception) {
                e.printStackTrace()
            }
            providersReceiver = null
        }
        super.onDestroy()
    }
}
