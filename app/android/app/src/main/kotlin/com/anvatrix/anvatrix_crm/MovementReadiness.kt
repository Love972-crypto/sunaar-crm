package com.anvatrix.anvatrix_crm

import android.Manifest
import android.app.ActivityManager
import android.content.Context
import android.content.pm.PackageManager
import android.location.LocationManager
import android.os.Build
import android.os.PowerManager
import androidx.core.content.ContextCompat

/** PII-free Android capability snapshot used by status and the server control heartbeat. */
internal object MovementReadiness {
    data class Snapshot(
        val foregroundLocationGranted: Boolean,
        val backgroundLocationGranted: Boolean,
        val notificationGranted: Boolean,
        val providerEnabled: Boolean,
        val batteryOptimizationIgnored: Boolean,
        val backgroundRestricted: Boolean,
    ) {
        val batteryRestricted: Boolean
            get() = !batteryOptimizationIgnored || backgroundRestricted

        /** Android may restart a killed collector only when background location is actually granted. */
        val backgroundRestartSupported: Boolean
            get() = foregroundLocationGranted && backgroundLocationGranted &&
                notificationGranted && providerEnabled

        val permissionState: String
            get() = when {
                !foregroundLocationGranted -> "foreground_location_denied"
                !notificationGranted -> "notification_denied"
                backgroundLocationGranted -> "foreground_and_background_location_granted"
                else -> "foreground_granted_background_restart_denied"
            }

        val providerState: String
            get() = when {
                !foregroundLocationGranted -> "permission_denied"
                !notificationGranted -> "notification_denied"
                !providerEnabled -> "provider_disabled"
                backgroundLocationGranted -> "ready_background"
                else -> "ready_foreground_only"
            }
    }

    fun snapshot(context: Context): Snapshot {
        val appContext = context.applicationContext
        val fineGranted = ContextCompat.checkSelfPermission(
            appContext,
            Manifest.permission.ACCESS_FINE_LOCATION,
        ) == PackageManager.PERMISSION_GRANTED
        val backgroundGranted = if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            fineGranted
        } else {
            ContextCompat.checkSelfPermission(
                appContext,
                Manifest.permission.ACCESS_BACKGROUND_LOCATION,
            ) == PackageManager.PERMISSION_GRANTED
        }
        val manager = appContext.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
        val notificationsGranted = Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            ContextCompat.checkSelfPermission(
                appContext,
                Manifest.permission.POST_NOTIFICATIONS,
            ) == PackageManager.PERMISSION_GRANTED
        val providerEnabled = try {
            when {
                manager == null -> false
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.P -> manager.isLocationEnabled
                else -> {
                    @Suppress("DEPRECATION")
                    (manager.isProviderEnabled(LocationManager.GPS_PROVIDER) ||
                        manager.isProviderEnabled(LocationManager.NETWORK_PROVIDER))
                }
            }
        } catch (_: Exception) {
            false
        }
        val power = appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
        val batteryOptimizationIgnored = Build.VERSION.SDK_INT < Build.VERSION_CODES.M ||
            power?.isIgnoringBatteryOptimizations(appContext.packageName) == true
        val activity = appContext.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        val backgroundRestricted = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
            activity?.isBackgroundRestricted == true
        return Snapshot(
            foregroundLocationGranted = fineGranted,
            backgroundLocationGranted = backgroundGranted,
            notificationGranted = notificationsGranted,
            providerEnabled = providerEnabled,
            batteryOptimizationIgnored = batteryOptimizationIgnored,
            backgroundRestricted = backgroundRestricted,
        )
    }
}
