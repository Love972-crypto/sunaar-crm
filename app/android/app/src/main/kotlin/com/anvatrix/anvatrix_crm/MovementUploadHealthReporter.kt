package com.anvatrix.anvatrix_crm

import android.content.Context
import android.os.Build
import android.provider.Settings
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.time.Instant

/** Pure upload-pipeline classifications. Collection health is reported by the control heartbeat. */
internal object MovementUploadHealthPolicy {
    const val REPORT_INTERVAL_MS = 60_000L

    private val failureStatuses = setOf(
        "network_unavailable",
        "token_expired",
        "local_storage_full",
        "error",
        "paused",
    )

    fun statusCode(
        outcome: MovementBatchUploader.Outcome?,
        detail: String?,
        backlogCount: Long,
        pauseReason: String?,
    ): String = when (outcome) {
        MovementBatchUploader.Outcome.SUCCESS -> if (backlogCount > 0L) "running" else "healthy"
        MovementBatchUploader.Outcome.UNAUTHORIZED -> "token_expired"
        MovementBatchUploader.Outcome.TRANSIENT -> "network_unavailable"
        MovementBatchUploader.Outcome.PERMANENT -> when {
            detail == "encrypted_session_unreadable" ||
                detail == "encrypted_point_unreadable" ||
                detail == "queue_commit_failed" -> "error"
            pauseReason == "local_storage_full" -> "local_storage_full"
            pauseReason == MovementPointStore.COMPLETION_PENDING_REASON -> "paused"
            else -> "error"
        }
        null -> when {
            pauseReason == "local_storage_full" -> "local_storage_full"
            pauseReason != null -> "paused"
            backlogCount > 0L -> "running"
            else -> "idle"
        }
    }

    fun effectiveCurrentStatus(storedStatus: String, backlogCount: Long, pauseReason: String?): String {
        if (storedStatus in failureStatuses) return storedStatus
        if (pauseReason == "local_storage_full") return "local_storage_full"
        if (pauseReason != null) return "paused"
        if (backlogCount > 0L) return "running"
        return if (storedStatus == "running") "idle" else storedStatus
    }

    fun shouldReport(
        previousStatus: String,
        nextStatus: String,
        lastReportedAtMs: Long,
        nowMs: Long,
    ): Boolean = previousStatus != nextStatus || lastReportedAtMs <= 0L ||
        nowMs - lastReportedAtMs >= REPORT_INTERVAL_MS

    /** Exact allowlist: never add session IDs, coordinates, tokens, or raw failure text. */
    fun healthEntryFields(
        status: String,
        lastAttemptAtMs: Long?,
        lastSuccessAtMs: Long?,
        queue: MovementPointStore.QueueStats,
        batteryRestricted: Boolean,
        tokenExpiresAtMs: Long?,
    ): Map<String, Any?> = linkedMapOf(
        "pipeline" to "movement_upload",
        "status_code" to status,
        "last_attempt_at" to lastAttemptAtMs?.let(::iso),
        "last_success_at" to lastSuccessAtMs?.let(::iso),
        "backlog_count" to queue.sessionCount.coerceIn(0L, 1_000_000L),
        "oldest_pending_at" to queue.oldestPendingAtMs?.let(::iso),
        "battery_restricted" to batteryRestricted,
        "token_expires_at" to tokenExpiresAtMs?.let(::iso),
    )

    private fun iso(epochMs: Long): String = Instant.ofEpochMilli(epochMs).toString()
}

/** PII-free durable attempt/success state keyed by a one-way exact-session digest. */
internal object MovementUploadDiagnostics {
    data class Snapshot(
        val lastAttemptAtMs: Long?,
        val lastSuccessAtMs: Long?,
        val status: String,
        val lastReportedAtMs: Long,
    )

    data class Update(val previousStatus: String, val snapshot: Snapshot)

    private const val FILE = "anvatrix_movement_upload_health_v1"

    @Synchronized
    fun markAttempt(context: Context, sessionId: String, nowMs: Long = System.currentTimeMillis()) {
        if (sessionId.isBlank()) return
        preferences(context).edit().putLong("attempt:${key(sessionId)}", nowMs).commit()
    }

    @Synchronized
    fun markOutcome(
        context: Context,
        sessionId: String,
        status: String,
        successfulUpload: Boolean,
        nowMs: Long = System.currentTimeMillis(),
    ): Update {
        val previous = snapshot(context, sessionId)
        val suffix = key(sessionId)
        val edit = preferences(context).edit()
            .putString("status:$suffix", status)
        if (successfulUpload) edit.putLong("success:$suffix", nowMs)
        edit.commit()
        return Update(previous.status, snapshot(context, sessionId))
    }

    @Synchronized
    fun markReported(context: Context, sessionId: String, nowMs: Long = System.currentTimeMillis()) {
        if (sessionId.isBlank()) return
        preferences(context).edit().putLong("reported:${key(sessionId)}", nowMs).commit()
    }

    @Synchronized
    fun snapshot(context: Context, sessionId: String): Snapshot {
        val suffix = key(sessionId)
        val prefs = preferences(context)
        return Snapshot(
            lastAttemptAtMs = prefs.getLong("attempt:$suffix", 0L).takeIf { it > 0L },
            lastSuccessAtMs = prefs.getLong("success:$suffix", 0L).takeIf { it > 0L },
            status = prefs.getString("status:$suffix", "idle") ?: "idle",
            lastReportedAtMs = prefs.getLong("reported:$suffix", 0L).coerceAtLeast(0L),
        )
    }

    private fun preferences(context: Context) = context.applicationContext
        .getSharedPreferences(FILE, Context.MODE_PRIVATE)

    private fun key(sessionId: String): String = MessageDigest.getInstance("SHA-256")
        .digest(sessionId.trim().toByteArray(Charsets.UTF_8))
        .joinToString("") { byte -> "%02x".format(byte.toInt() and 0xff) }
        .take(32)
}

/** Device-credential health writer for movement uploads; it never sends point payloads. */
internal object MovementUploadHealthReporter {
    fun markAttempt(context: Context, sessionId: String) {
        MovementUploadDiagnostics.markAttempt(context, sessionId)
    }

    fun recordOutcome(
        context: Context,
        sessionId: String,
        result: MovementBatchUploader.PostResult?,
    ) {
        val queue = MovementPointStore.queueStats(context, sessionId)
        val pauseReason = MovementPointStore.pausedReason(context, sessionId)
        val status = MovementUploadHealthPolicy.statusCode(
            outcome = result?.outcome,
            detail = result?.detail,
            backlogCount = queue.sessionCount,
            pauseReason = pauseReason,
        )
        val now = System.currentTimeMillis()
        val update = MovementUploadDiagnostics.markOutcome(
            context = context,
            sessionId = sessionId,
            status = status,
            successfulUpload = result?.outcome == MovementBatchUploader.Outcome.SUCCESS,
            nowMs = now,
        )
        if (MovementUploadHealthPolicy.shouldReport(
                update.previousStatus,
                update.snapshot.status,
                update.snapshot.lastReportedAtMs,
                now,
            )
        ) {
            report(context, sessionId, update.snapshot, queue, status, now)
        }
    }

    /** Called beside the collection heartbeat, but writes only the independent upload pipeline. */
    fun reportCurrent(context: Context, config: MovementPointStore.SessionConfig) {
        val queue = MovementPointStore.queueStats(context, config.sessionId)
        val pauseReason = MovementPointStore.pausedReason(context, config.sessionId)
        val snapshot = MovementUploadDiagnostics.snapshot(context, config.sessionId)
        val status = MovementUploadHealthPolicy.effectiveCurrentStatus(
            snapshot.status,
            queue.sessionCount,
            pauseReason,
        )
        val now = System.currentTimeMillis()
        if (MovementUploadHealthPolicy.shouldReport(
                status,
                status,
                snapshot.lastReportedAtMs,
                now,
            )
        ) {
            report(context, config.sessionId, snapshot, queue, status, now, config)
        }
    }

    private fun report(
        context: Context,
        sessionId: String,
        snapshot: MovementUploadDiagnostics.Snapshot,
        queue: MovementPointStore.QueueStats,
        status: String,
        nowMs: Long,
        knownConfig: MovementPointStore.SessionConfig? = null,
    ) {
        val config = knownConfig ?: MovementPointStore.readConfig(context, sessionId) ?: return
        val scope = CallSyncPolicy.credentialScopeFromJwt(config.token) ?: return
        val installId = CallSyncPolicy.deviceInstallIdFromJwt(config.token) ?: return
        if (CallSyncPolicy.movementSessionIdFromJwt(config.token) != sessionId) return
        val enrollment = SecureTokenStore.readCredential(context, scope) ?: return
        val credential = enrollment.deviceCredential?.takeIf(String::isNotBlank) ?: return
        if (enrollment.deviceInstallId != installId) return
        if (enrollment.credentialExpiresAtMs?.let { it <= nowMs } == true) return

        val entry = MovementUploadHealthPolicy.healthEntryFields(
            status = status,
            lastAttemptAtMs = snapshot.lastAttemptAtMs,
            lastSuccessAtMs = snapshot.lastSuccessAtMs,
            queue = queue,
            batteryRestricted = MovementReadiness.snapshot(context).batteryRestricted,
            tokenExpiresAtMs = CallSyncPolicy.jwtExpiryMillis(config.token),
        )
        val body = JSONObject()
            .put("device_credential", credential)
            .put("app_version", appVersion(context))
            .put("api_version", "mobile-health-v1")
            .put("boot_generation", bootGeneration(context))
            .put("health", JSONArray().put(JSONObject(entry)))
        if (post(config.baseUrl, body)) {
            MovementUploadDiagnostics.markReported(context, sessionId, nowMs)
        }
    }

    private fun post(baseUrl: String, body: JSONObject): Boolean {
        var connection: HttpURLConnection? = null
        return try {
            connection = (URL("${baseUrl.trimEnd('/')}/v1/mobile/devices/health")
                .openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 5_000
                readTimeout = 10_000
                doOutput = true
                setRequestProperty("Content-Type", "application/json")
            }
            connection.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
            connection.responseCode in 200..299
        } catch (_: Exception) {
            false
        } finally {
            connection?.disconnect()
        }
    }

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
