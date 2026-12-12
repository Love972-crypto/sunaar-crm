package com.anvatrix.anvatrix_crm

import android.app.ActivityManager
import android.content.Context
import android.net.ConnectivityManager
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.time.Instant

/** Best-effort, PII-free server health for metadata and recording pipelines independently. */
internal object CallMobileHealthReporter {
    fun report(context: Context, config: CallSyncConfig, localStatus: String) {
        val credential = config.deviceCredential ?: return
        val metadataBacklog = CallOutboxStore.pendingEventCount(context, config.scopeKey)
        val recordingBacklog = CallOutboxStore.pendingRecordingCount(context, config.scopeKey)
        val diagnostics = CallSyncDiagnostics.snapshot(context)
        val lastAttempt = diagnostics["lastAttemptMs"] as? Long
        val lastSuccess = diagnostics["lastSuccessMs"] as? Long
        val tokenExpiry = config.tokenExpiresAtMs ?: config.token?.let(CallSyncPolicy::jwtExpiryMillis)
        val common = JSONObject()
            .put("last_attempt_at", lastAttempt?.let(::iso) ?: JSONObject.NULL)
            .put("last_success_at", lastSuccess?.let(::iso) ?: JSONObject.NULL)
            .put("battery_restricted", batteryRestricted(context))
            // 23-Jul-2026 audit: the two silent background-network killers, surfaced so the
            // admin dashboards can tell WHY a phone went quiet (Data Saver blocks every
            // background request on metered; App-Info "Restricted" blocks jobs outright).
            .put("data_saver_blocked", dataSaverBlocked(context))
            .put("background_restricted", backgroundRestricted(context))
            .put("token_expires_at", tokenExpiry?.let(::iso) ?: JSONObject.NULL)

        val metadata = JSONObject(common.toString())
            .put("pipeline", "call_metadata")
            .put("status_code", metadataStatus(localStatus, metadataBacklog))
            .put("backlog_count", metadataBacklog)
            .put(
                "oldest_pending_at",
                CallOutboxStore.oldestPendingEventMs(context, config.scopeKey)?.let(::iso)
                    ?: JSONObject.NULL,
            )
            // Android 11+ "Pause app activity if unused" revokes READ_CALL_LOG/READ_PHONE_STATE
            // after ~60-90 unopened days — exactly the never-opened usage pattern this product
            // targets. Surfacing the at-risk state lets the backend warn BEFORE revocation.
            .put(
                "permission_state",
                permissionState(localStatus)
                    ?: "auto_revoke_at_risk".takeIf { autoRevokeAtRisk(context) }
                    ?: JSONObject.NULL,
            )
            .put("provider_state", providerState(localStatus) ?: JSONObject.NULL)
        val recording = JSONObject(common.toString())
            .put("pipeline", "recording_upload")
            .put("status_code", recordingStatus(localStatus, recordingBacklog))
            .put("backlog_count", recordingBacklog)
            .put(
                "oldest_pending_at",
                CallOutboxStore.oldestPendingRecordingMs(context, config.scopeKey)?.let(::iso)
                    ?: JSONObject.NULL,
            )
            .put("permission_state", permissionState(localStatus) ?: JSONObject.NULL)
            .put("provider_state", JSONObject.NULL)
        val body = JSONObject()
            .put("device_credential", credential)
            .put("app_version", appVersion(context))
            .put("api_version", "mobile-health-v1")
            .put("boot_generation", bootGeneration(context))
            .put("health", JSONArray().put(metadata).put(recording))
        post(context, config.baseUrl, body)
    }

    private fun metadataStatus(status: String, backlog: Int): String = when {
        status in setOf("permission_denied", "phone_state_permission_denied") -> "permission_denied"
        status == "office_sim_missing" || status == "office_sim_ambiguous" -> "stale_sim"
        // Capturing nothing while the SIM proof drops unresolvable rows IS an outage — it must
        // enter the degraded/alert ladder, not idle along as healthy (audit 21-Aug-2026).
        status == "sim_attribution_failed" -> "error"
        status in setOf(
            "auth_dead", "auth_retry_pending", "token_scope_mismatch", "credential_install_mismatch",
        ) -> "token_expired"
        status.contains("network") || status == "rate_limited" -> "network_unavailable"
        status == "local_storage_full" -> "local_storage_full"
        status.contains("terminal") || status.contains("rejected") -> "degraded"
        status == "recording_low_battery" && backlog == 0 -> "healthy"
        status == "recording_pending" && backlog == 0 -> "healthy"
        status == "healthy" && backlog == 0 -> "healthy"
        status == "idle" && backlog == 0 -> "idle"
        status == "captured" || backlog > 0 -> "running"
        else -> "error"
    }

    private fun recordingStatus(status: String, backlog: Int): String = when {
        status == "recording_queue_unreadable" || status.contains("recording_terminal") -> "degraded"
        status in setOf("permission_denied", "recording_permission_denied") -> "permission_denied"
        status in setOf(
            "auth_dead", "auth_retry_pending", "token_scope_mismatch", "credential_install_mismatch",
        ) -> "token_expired"
        status.contains("network") || status == "rate_limited" -> "network_unavailable"
        status == "recording_low_battery" -> "low_battery"
        backlog > 0 -> "running"
        status == "idle" -> "idle"
        status in setOf("healthy", "captured") -> "healthy"
        else -> "error"
    }

    private fun permissionState(status: String): String? = when (status) {
        "permission_denied" -> "call_log_denied"
        "phone_state_permission_denied" -> "phone_state_denied"
        "recording_permission_denied" -> "recording_denied"
        else -> null
    }

    private fun providerState(status: String): String? = when (status) {
        "office_sim_missing" -> "office_sim_missing"
        "office_sim_ambiguous" -> "office_sim_ambiguous"
        "sim_attribution_failed" -> "sim_attribution_failed"
        "call_log_query_failed" -> "call_log_unavailable"
        else -> null
    }

    private fun post(context: Context, baseUrl: String, body: JSONObject) {
        var connection: HttpURLConnection? = null
        try {
            connection = (URL("${baseUrl.trimEnd('/')}/v1/mobile/devices/health")
                .openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 10_000
                readTimeout = 15_000
                doOutput = true
                setRequestProperty("Content-Type", "application/json")
            }
            connection.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
            // Force request completion; health is deliberately best-effort.
            connection.responseCode
        } catch (_: Exception) {
        } finally {
            connection?.disconnect()
        }
    }

    private fun batteryRestricted(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return false
        val manager = context.getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return false
        return !manager.isIgnoringBatteryOptimizations(context.packageName)
    }

    // internal: CallSyncBlockNotifier reuses the same detection to warn the agent locally —
    // these two states silently kill every background request/job, and the network health
    // report they feed is exactly what Data Saver blocks.
    internal fun dataSaverBlocked(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return false
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            ?: return false
        return cm.isActiveNetworkMetered &&
            cm.restrictBackgroundStatus == ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED
    }

    internal fun backgroundRestricted(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return false
        val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        return am?.isBackgroundRestricted == true
    }

    /** True when Android's unused-app auto-revoke/hibernation could dismantle capture. */
    internal fun autoRevokeAtRisk(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return false
        return try {
            !context.packageManager.isAutoRevokeWhitelisted
        } catch (_: Exception) {
            false
        }
    }

    private fun iso(epochMs: Long): String = Instant.ofEpochMilli(epochMs).toString()

    private fun appVersion(context: Context): String = try {
        context.packageManager.getPackageInfo(context.packageName, 0).versionName ?: ""
    } catch (_: Exception) {
        ""
    }

    private fun bootGeneration(context: Context): Int = try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT, 0)
                .coerceAtLeast(0)
        } else {
            0
        }
    } catch (_: Exception) {
        0
    }
}
