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
import android.os.Build
import android.os.Bundle
import android.os.Looper
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity(), LocationListener {
    private val METHOD_CHANNEL = "com.sarthi.pilot/location"
    private val EVENT_CHANNEL = "com.sarthi.pilot/location_stream"
    private val NOTIF_CHANNEL = "com.sarthi.pilot/notifications"
    private val NOTIF_CHANNEL_ID = "sarthi_pilot_requests"
    private val PERMISSION_REQUEST_CODE = 5001
    private val NOTIF_PERMISSION_CODE = 5002

    private var locationManager: LocationManager? = null
    private var eventSink: EventChannel.EventSink? = null
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var lastLocation: Location? = null
    private var providersReceiver: BroadcastReceiver? = null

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

        createNotificationChannel()
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, NOTIF_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "initialize" -> {
                        createNotificationChannel()
                        requestNotificationPermissionIfNeeded()
                        result.success(true)
                    }
                    "showNotification" -> {
                        val id = call.argument<Int>("id") ?: 1
                        val title = call.argument<String>("title") ?: "Sarthi Pilot"
                        val body = call.argument<String>("body") ?: ""
                        showLocalNotification(id, title, body)
                        result.success(true)
                    }
                    "cancelNotification" -> {
                        val id = call.argument<Int>("id")
                        if (id != null) {
                            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                            manager.cancel(id)
                        }
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val channel = NotificationChannel(
                NOTIF_CHANNEL_ID,
                "EV Cart Ride Requests",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Alerts when a new EV cart ride request arrives"
                enableVibration(true)
            }
            manager.createNotificationChannel(channel)
        }
    }

    private fun requestNotificationPermissionIfNeeded() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val granted = ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
            if (!granted) {
                ActivityCompat.requestPermissions(
                    this,
                    arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                    NOTIF_PERMISSION_CODE
                )
            }
        }
    }

    private fun showLocalNotification(id: Int, title: String, body: String) {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val intent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val pendingIntent = PendingIntent.getActivity(
            this,
            id,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val notification = NotificationCompat.Builder(this, NOTIF_CHANNEL_ID)
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setDefaults(NotificationCompat.DEFAULT_ALL)
            .setAutoCancel(true)
            .setContentIntent(pendingIntent)
            .build()

        manager.notify(id, notification)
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
