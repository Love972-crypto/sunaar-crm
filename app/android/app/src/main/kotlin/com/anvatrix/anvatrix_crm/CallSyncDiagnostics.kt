package com.anvatrix.anvatrix_crm

import android.content.Context

/** Durable, PII-free native diagnostics shared by headless workers and Flutter recovery UI. */
object CallSyncDiagnostics {
    private const val FILE = "anvatrix_call_diagnostics"
    private const val KEY_STATUS = "status"
    private const val KEY_LAST_ATTEMPT = "last_attempt_ms"
    private const val KEY_LAST_SUCCESS = "last_success_ms"
    private const val KEY_BACKLOG = "backlog"
    private const val KEY_RECORDING_BACKLOG = "recording_backlog"
    private const val KEY_RETRY_AFTER = "retry_after_ms"
    private const val KEY_RUN_ATTEMPT = "run_attempt"
    private const val KEY_QUARANTINED = "quarantined_rows_total"
    private const val KEY_AMBIGUOUS_SKIPPED = "ambiguous_skipped_total"
    private const val KEY_AUTH_DEAD_STREAK = "auth_dead_streak"
    private const val KEY_AUTH_DEAD_FIRST_MS = "auth_dead_first_ms"

    @Synchronized
    fun markAttempt(context: Context, runAttempt: Int) {
        prefs(context).edit()
            .putLong(KEY_LAST_ATTEMPT, System.currentTimeMillis())
            .putInt(KEY_RUN_ATTEMPT, runAttempt)
            .commit()
    }

    /** Undecodable outbox rows dropped by quarantine — a monotonically growing forensic counter. */
    @Synchronized
    fun addQuarantined(context: Context, count: Int) {
        if (count <= 0) return
        val p = prefs(context)
        p.edit().putInt(KEY_QUARANTINED, (p.getInt(KEY_QUARANTINED, 0) + count).coerceAtLeast(0)).commit()
    }

    /** Time-only recordings the matcher declined as ambiguous — previously an invisible loss. */
    @Synchronized
    fun addAmbiguousSkipped(context: Context, count: Int) {
        if (count <= 0) return
        val p = prefs(context)
        p.edit().putInt(
            KEY_AMBIGUOUS_SKIPPED,
            (p.getInt(KEY_AMBIGUOUS_SKIPPED, 0) + count).coerceAtLeast(0),
        ).commit()
    }

    data class AuthDeadStreak(val streak: Int, val elapsedSinceFirstMs: Long?)

    /** Consecutive definitive auth rejections; survives process death so the 2-strike rule holds. */
    @Synchronized
    fun incrementAuthDeadStreak(context: Context, nowMs: Long = System.currentTimeMillis()): AuthDeadStreak {
        val p = prefs(context)
        val next = (p.getInt(KEY_AUTH_DEAD_STREAK, 0) + 1).coerceIn(1, 1000)
        val edit = p.edit().putInt(KEY_AUTH_DEAD_STREAK, next)
        if (next == 1) edit.putLong(KEY_AUTH_DEAD_FIRST_MS, nowMs)
        edit.commit()
        val firstMs = p.getLong(KEY_AUTH_DEAD_FIRST_MS, 0L).takeIf { it > 0L }
        return AuthDeadStreak(next, firstMs?.let { (nowMs - it).coerceAtLeast(0L) })
    }

    @Synchronized
    fun resetAuthDeadStreak(context: Context) {
        prefs(context).edit().remove(KEY_AUTH_DEAD_STREAK).remove(KEY_AUTH_DEAD_FIRST_MS).commit()
    }

    @Synchronized
    fun mark(
        context: Context,
        status: String,
        backlog: Int? = null,
        recordingBacklog: Int? = null,
        retryAfterMs: Long? = null,
        successful: Boolean = false,
    ) {
        val edit = prefs(context).edit().putString(KEY_STATUS, sanitizeStatus(status))
        backlog?.let { edit.putInt(KEY_BACKLOG, it.coerceAtLeast(0)) }
        recordingBacklog?.let { edit.putInt(KEY_RECORDING_BACKLOG, it.coerceAtLeast(0)) }
        if (retryAfterMs == null) edit.remove(KEY_RETRY_AFTER) else edit.putLong(KEY_RETRY_AFTER, retryAfterMs)
        if (successful) edit.putLong(KEY_LAST_SUCCESS, System.currentTimeMillis())
        edit.commit()
    }

    fun snapshot(context: Context): Map<String, Any?> {
        val p = prefs(context)
        return mapOf(
            "status" to (p.getString(KEY_STATUS, "not_started") ?: "not_started"),
            "lastAttemptMs" to p.getLong(KEY_LAST_ATTEMPT, 0L).takeIf { it > 0L },
            "lastSuccessMs" to p.getLong(KEY_LAST_SUCCESS, 0L).takeIf { it > 0L },
            "backlog" to p.getInt(KEY_BACKLOG, 0),
            "recordingBacklog" to p.getInt(KEY_RECORDING_BACKLOG, 0),
            "retryAfterMs" to p.getLong(KEY_RETRY_AFTER, 0L).takeIf { it > 0L },
            "runAttempt" to p.getInt(KEY_RUN_ATTEMPT, 0),
            "quarantinedRows" to p.getInt(KEY_QUARANTINED, 0),
            "ambiguousSkipped" to p.getInt(KEY_AMBIGUOUS_SKIPPED, 0),
        )
    }

    fun clear(context: Context) {
        prefs(context).edit().clear().commit()
    }

    internal fun heartbeatStatus(localStatus: String): String = when (localStatus) {
        "permission_denied", "phone_state_permission_denied" -> "permission_denied"
        "auth_dead", "auth_retry_pending", "token_scope_mismatch" -> "token_expired"
        "network", "rate_limited" -> "network"
        "healthy", "idle", "captured" -> "ok"
        else -> "error"
    }

    private fun sanitizeStatus(value: String): String =
        value.lowercase().replace(Regex("[^a-z0-9_]+"), "_").take(48).ifEmpty { "error" }

    private fun prefs(context: Context) = context.applicationContext
        .getSharedPreferences(FILE, Context.MODE_PRIVATE)
}
