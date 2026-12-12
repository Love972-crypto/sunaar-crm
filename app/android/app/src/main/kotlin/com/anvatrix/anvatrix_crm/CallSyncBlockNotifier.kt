package com.anvatrix.anvatrix_crm

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings

/**
 * One local, deep-linked heads-up when a device-level setting is silently killing sync
 * (audit 21-Aug-2026). Data Saver on metered blocks every background request — including
 * the health report that would have told the server — and App-Info "Restricted" battery
 * blocks the jobs outright. Both were detected but only surfaced as banners on a page the
 * agent may never open; this posts a system notification that deep-links the exact setting.
 * At most one notification per cause per 24h; posting is best-effort and never throws.
 */
object CallSyncBlockNotifier {
    private const val CHANNEL = "anvatrix_sync_alerts"
    private const val NOTIFICATION_ID = 4718
    private const val PREFS = "anvatrix_call_sync_block_notify"
    private const val KEY_LAST_DATA_SAVER_MS = "last_data_saver_ms"
    private const val KEY_LAST_RESTRICTED_MS = "last_restricted_ms"
    private const val MIN_REPEAT_MS = 24L * 60 * 60 * 1000

    fun maybeNotify(context: Context, nowMs: Long = System.currentTimeMillis()) {
        try {
            val appContext = context.applicationContext
            val restricted = CallMobileHealthReporter.backgroundRestricted(appContext)
            val dataSaver = CallMobileHealthReporter.dataSaverBlocked(appContext)
            if (!restricted && !dataSaver) return
            val prefs = appContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val key = if (restricted) KEY_LAST_RESTRICTED_MS else KEY_LAST_DATA_SAVER_MS
            if (nowMs - prefs.getLong(key, 0L) < MIN_REPEAT_MS) return
            val manager = appContext.getSystemService(NotificationManager::class.java) ?: return
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                !manager.areNotificationsEnabled()
            ) {
                return
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                manager.createNotificationChannel(
                    NotificationChannel(
                        CHANNEL,
                        "Call sync alerts",
                        NotificationManager.IMPORTANCE_HIGH,
                    ).apply { description = "Warnings when a phone setting blocks call sync" },
                )
            }
            // Background restriction wins the deep link when both apply: it also blocks the
            // jobs themselves, so it must be fixed first.
            val intent = if (restricted) {
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                    .setData(Uri.parse("package:${appContext.packageName}"))
            } else {
                Intent(Settings.ACTION_IGNORE_BACKGROUND_DATA_RESTRICTIONS_SETTINGS)
                    .setData(Uri.parse("package:${appContext.packageName}"))
            }.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            val pending = PendingIntent.getActivity(
                appContext,
                NOTIFICATION_ID,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val body = if (restricted) {
                "Battery is set to Restricted for Anvatrix — call sync is stopped. Tap to allow background activity."
            } else {
                "Data Saver is blocking call sync on mobile data. Tap to allow unrestricted data for Anvatrix."
            }
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(appContext, CHANNEL)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(appContext)
            }
            manager.notify(
                NOTIFICATION_ID,
                builder
                    .setContentTitle("Call sync is blocked")
                    .setContentText(body)
                    .setStyle(Notification.BigTextStyle().bigText(body))
                    .setSmallIcon(android.R.drawable.stat_notify_error)
                    .setContentIntent(pending)
                    .setAutoCancel(true)
                    .build(),
            )
            prefs.edit().putLong(key, nowMs).commit()
        } catch (_: Exception) {
            // Best-effort by contract: a notification failure must never affect sync itself.
        }
    }
}
