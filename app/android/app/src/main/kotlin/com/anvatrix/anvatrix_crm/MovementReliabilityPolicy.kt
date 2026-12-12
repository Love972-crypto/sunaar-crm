package com.anvatrix.anvatrix_crm

/** Pure reliability decisions kept separate from Android/HTTP code for deterministic tests. */
internal object MovementQueueCapacityPolicy {
    const val MAX_QUEUE_ROWS = 100_000L
    const val MAX_QUEUE_BYTES = 128L * 1024L * 1024L
    const val HIGH_WATER_ROWS = 80_000L
    const val HIGH_WATER_BYTES = MAX_QUEUE_BYTES * 4L / 5L

    enum class Level { NORMAL, HIGH_WATER, HARD_LIMIT }

    /**
     * The hard limit is prospective: an insert that would exceed either ceiling is rejected before
     * SQLite is changed. Existing encrypted rows are never evicted to make room.
     */
    fun classify(currentRows: Long, currentBytes: Long, incomingBytes: Long): Level {
        val rows = currentRows.coerceAtLeast(0L)
        val bytes = currentBytes.coerceAtLeast(0L)
        val payloadBytes = incomingBytes.coerceAtLeast(0L)
        val nextRows = saturatedAdd(rows, 1L)
        val nextBytes = saturatedAdd(bytes, payloadBytes)
        return when {
            nextRows >= MAX_QUEUE_ROWS || nextBytes >= MAX_QUEUE_BYTES -> Level.HARD_LIMIT
            nextRows >= HIGH_WATER_ROWS || nextBytes >= HIGH_WATER_BYTES -> Level.HIGH_WATER
            else -> Level.NORMAL
        }
    }

    fun wouldExceed(currentRows: Long, currentBytes: Long, incomingBytes: Long): Boolean {
        val nextRows = saturatedAdd(currentRows.coerceAtLeast(0L), 1L)
        val nextBytes = saturatedAdd(
            currentBytes.coerceAtLeast(0L),
            incomingBytes.coerceAtLeast(0L),
        )
        return nextRows > MAX_QUEUE_ROWS || nextBytes > MAX_QUEUE_BYTES
    }

    fun levelForStored(rows: Long, bytes: Long): Level = when {
        rows >= MAX_QUEUE_ROWS || bytes >= MAX_QUEUE_BYTES -> Level.HARD_LIMIT
        rows >= HIGH_WATER_ROWS || bytes >= HIGH_WATER_BYTES -> Level.HIGH_WATER
        else -> Level.NORMAL
    }

    private fun saturatedAdd(left: Long, right: Long): Long =
        if (right > 0L && left > Long.MAX_VALUE - right) Long.MAX_VALUE else left + right
}

internal sealed interface MovementControlDecision {
    data class Continue(val replacementToken: String) : MovementControlDecision
    data object StopAfterDrain : MovementControlDecision
    data object StopNow : MovementControlDecision
    data class ProtocolError(val reason: String) : MovementControlDecision
}

internal enum class MovementStopDecision { REQUEST, INVALID_SESSION, SESSION_MISMATCH }

internal enum class MovementRecoveryAction { NONE, AUTO_RESTART, NOTIFY_TAP_TO_RESUME }

internal enum class MovementPermissionStep {
    REQUEST_FOREGROUND,
    REQUEST_BACKGROUND,
    BACKGROUND_SETTINGS_REQUIRED,
    READY,
}

internal object MovementPermissionPolicy {
    fun nextStep(
        sdkInt: Int,
        fineLocationGranted: Boolean,
        notificationGranted: Boolean,
        backgroundLocationGranted: Boolean,
    ): MovementPermissionStep = when {
        !fineLocationGranted || !notificationGranted ->
            MovementPermissionStep.REQUEST_FOREGROUND
        sdkInt < 29 || backgroundLocationGranted -> MovementPermissionStep.READY
        sdkInt == 29 -> MovementPermissionStep.REQUEST_BACKGROUND
        else -> MovementPermissionStep.BACKGROUND_SETTINGS_REQUIRED
    }
}

internal object MovementControlPolicy {
    const val HEARTBEAT_INTERVAL_MS = 60_000L

    fun decide(
        expectedSessionId: String,
        responseSessionId: String?,
        control: String?,
        replacementToken: String?,
    ): MovementControlDecision {
        if (expectedSessionId.isBlank() || responseSessionId != expectedSessionId) {
            return MovementControlDecision.ProtocolError("control_session_mismatch")
        }
        return when (control) {
            "continue" -> replacementToken?.trim()?.takeIf(String::isNotEmpty)?.let {
                MovementControlDecision.Continue(it)
            } ?: MovementControlDecision.ProtocolError("control_token_missing")
            "stop_after_drain" -> MovementControlDecision.StopAfterDrain
            "stop_now" -> MovementControlDecision.StopNow
            else -> MovementControlDecision.ProtocolError("control_directive_invalid")
        }
    }

    /** A server response cannot confirm start until the provider subscription in that request was ready. */
    fun confirmsCollectorStart(
        reportedSubscribed: Boolean,
        decision: MovementControlDecision,
    ): Boolean = reportedSubscribed && decision is MovementControlDecision.Continue

    /** Fresh drain credentials must belong to the marker's account and exact inactive session. */
    fun pendingDrainTokenMatches(
        expectedScope: String,
        expectedSessionId: String,
        token: String,
        nowMs: Long = System.currentTimeMillis(),
    ): Boolean {
        if (expectedScope.isBlank() || expectedSessionId.isBlank() || token.isBlank()) return false
        val expiry = CallSyncPolicy.jwtExpiryMillis(token) ?: return false
        return expiry > nowMs + 60_000L &&
            CallSyncPolicy.credentialScopeFromJwt(token) == expectedScope.trim() &&
            CallSyncPolicy.movementSessionIdFromJwt(token) == expectedSessionId.trim()
    }

    /** Exact-marker drain state; paused queues stay pending and rowless empty queues are drained. */
    fun pendingDrainStatusCode(
        markerMatches: Boolean,
        stateAvailable: Boolean,
        rowPresent: Boolean,
        collectorActive: Boolean,
        eligiblePointCount: Long,
        ineligiblePointCount: Long,
    ): String = when {
        !markerMatches -> "pending_stop_mismatch"
        !stateAvailable -> "storage_error"
        !rowPresent && (eligiblePointCount > 0L || ineligiblePointCount > 0L) -> "storage_error"
        collectorActive -> "collector_still_active"
        eligiblePointCount <= 0L && ineligiblePointCount <= 0L -> "drained"
        else -> "drain_pending"
    }

    /** Raw upload/control failures never enter the collection heartbeat status_code. */
    fun collectionStatusForPauseReason(pauseReason: String?): String? = when (
        pauseReason?.trim()?.takeIf(String::isNotEmpty)
    ) {
        null -> null
        "local_storage_full" -> "local_storage_full"
        MovementPointStore.COMPLETION_PENDING_REASON -> "stopped_by_user"
        else -> "paused"
    }

    /** Every known in-process owner must match before Android is asked to stop a collector. */
    fun stopDecision(
        expectedSessionId: String,
        announcedSessionId: String?,
        runtimeSessionId: String?,
    ): MovementStopDecision {
        val expected = expectedSessionId.trim()
        if (expected.isEmpty()) return MovementStopDecision.INVALID_SESSION
        val knownOwners = listOfNotNull(
            announcedSessionId?.trim()?.takeIf(String::isNotEmpty),
            runtimeSessionId?.trim()?.takeIf(String::isNotEmpty),
        )
        return if (knownOwners.any { it != expected }) {
            MovementStopDecision.SESSION_MISMATCH
        } else {
            MovementStopDecision.REQUEST
        }
    }

    fun statusCode(
        queueLevel: MovementQueueCapacityPolicy.Level,
        foregroundPermissionGranted: Boolean,
        providerEnabled: Boolean,
        batteryRestricted: Boolean,
        subscribed: Boolean,
        locationAvailable: Boolean,
    ): String = when {
        queueLevel == MovementQueueCapacityPolicy.Level.HARD_LIMIT -> "local_storage_full"
        !foregroundPermissionGranted -> "permission_denied"
        !providerEnabled -> "gps_unavailable"
        batteryRestricted -> "degraded"
        subscribed && locationAvailable -> "running"
        else -> "degraded"
    }

    fun recoveryAction(
        hasPersistedActiveSession: Boolean,
        backgroundRestartSupported: Boolean,
    ): MovementRecoveryAction = when {
        !hasPersistedActiveSession -> MovementRecoveryAction.NONE
        backgroundRestartSupported -> MovementRecoveryAction.AUTO_RESTART
        else -> MovementRecoveryAction.NOTIFY_TAP_TO_RESUME
    }
}
