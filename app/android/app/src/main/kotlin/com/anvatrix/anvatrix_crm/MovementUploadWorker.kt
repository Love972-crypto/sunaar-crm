package com.anvatrix.anvatrix_crm

import android.content.Context
import android.util.Log
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.TimeUnit

/** Network-constrained fallback for encrypted, session-isolated movement queues. */
class MovementUploadWorker(appContext: Context, params: WorkerParameters) :
    CoroutineWorker(appContext, params) {

    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        val sessionId = inputData.getString(KEY_SESSION_ID)?.trim().orEmpty()
        if (sessionId.isEmpty()) return@withContext Result.failure()

        var renewAttempted = false
        while (true) {
            currentCoroutineContext().ensureActive()
            val posted = MovementQueuedUploader.uploadOne(applicationContext, sessionId)
                ?: return@withContext Result.success()
            when (posted.outcome) {
                MovementBatchUploader.Outcome.SUCCESS -> Unit // continue through every page
                MovementBatchUploader.Outcome.UNAUTHORIZED -> {
                    // The per-session token's only renewer is the collector service's control
                    // loop; when the FGS is dead this fallback worker used to pause until the app
                    // was reopened. Rescue ONCE per run via the credential-based renewal — a
                    // genuinely dead session still 409s there and falls through to the pause.
                    if (!renewAttempted) {
                        renewAttempted = true
                        val config = MovementPointStore.readConfig(applicationContext, sessionId)
                        val fresh = config?.let { MovementControlClient.renew(applicationContext, it) }
                        if (fresh != null &&
                            MovementPointStore.updateToken(applicationContext, sessionId, fresh)
                        ) {
                            continue
                        }
                    }
                    Log.i(TAG, "movement upload authorization ended; preserving queue for reconciliation")
                    MovementPointStore.pauseSession(
                        applicationContext,
                        sessionId,
                        posted.detail ?: "upload_unauthorized",
                    )
                    MovementTrackingService.notifyPaused(applicationContext, posted.detail)
                    return@withContext Result.failure()
                }
                MovementBatchUploader.Outcome.TRANSIENT -> {
                    val retryAfterMs = posted.retryAfterMs
                    when (MovementUploadPolicy.workerRetryMode(retryAfterMs)) {
                        MovementWorkerRetryMode.SUSPEND_UNTIL_GATE -> {
                            // Do not collapse a server-directed wait into WorkManager's generic 10s
                            // backoff. Suspending releases the thread; process death restarts this
                            // durable work and re-reads the persisted gate before POSTing.
                            delay(requireNotNull(retryAfterMs))
                        }
                        MovementWorkerRetryMode.WORK_MANAGER_BACKOFF ->
                            return@withContext Result.retry()
                    }
                }
                MovementBatchUploader.Outcome.PERMANENT -> {
                    MovementPointStore.pauseSession(
                        applicationContext,
                        sessionId,
                        posted.detail ?: "permanent_upload_rejection",
                    )
                    MovementTrackingService.notifyPaused(applicationContext, posted.detail)
                    return@withContext Result.failure()
                }
            }
        }
        @Suppress("UNREACHABLE_CODE")
        Result.success()
    }

    companion object {
        private const val TAG = "MovementUploadWorker"
        private const val KEY_SESSION_ID = "movement_session_id"
        private const val SAFETY_PREFIX = "anvatrix_movement_upload_safety:"
        private const val URGENT_PREFIX = "anvatrix_movement_upload_urgent:"

        /**
         * KEEP preserves a running worker's exponential retry history. Normal capture schedules a
         * delayed safety job only on queue 0->1; stop/recovery/transient paths use a separate urgent
         * unique name so they do not have to replace (and reset) that safety request.
         */
        fun enqueue(context: Context, sessionId: String, immediate: Boolean) {
            if (sessionId.isBlank() || MovementPointStore.isUploadPaused(context, sessionId)) return
            val builder = OneTimeWorkRequestBuilder<MovementUploadWorker>()
                .setInputData(workDataOf(KEY_SESSION_ID to sessionId))
                .setConstraints(
                    Constraints.Builder()
                        .setRequiredNetworkType(NetworkType.CONNECTED)
                        .build(),
                )
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 10, TimeUnit.SECONDS)
            if (!immediate) builder.setInitialDelay(30, TimeUnit.SECONDS)
            val prefix = if (immediate) URGENT_PREFIX else SAFETY_PREFIX
            WorkManager.getInstance(context.applicationContext).enqueueUniqueWork(
                "$prefix$sessionId",
                ExistingWorkPolicy.KEEP,
                builder.build(),
            )
        }

        /** Re-seeds unpaused queues after process/service recreation. */
        fun enqueueAllPending(context: Context) {
            for (sessionId in MovementPointStore.pendingSessionIds(context)) {
                enqueue(context, sessionId, immediate = true)
            }
        }
    }
}

/**
 * Atomic queue-upload attempt under the process-wide session gate. A Worker that waited behind the
 * service re-peeks only after the service advances the head, so it does not send the same page again.
 */
internal object MovementQueuedUploader {
    fun uploadOne(context: Context, sessionId: String): MovementBatchUploader.PostResult? {
        MovementUploadHealthReporter.markAttempt(context, sessionId)
        val result = uploadOneInternal(context, sessionId)
        MovementUploadHealthReporter.recordOutcome(context, sessionId, result)
        return result
    }

    private fun uploadOneInternal(
        context: Context,
        sessionId: String,
    ): MovementBatchUploader.PostResult? =
        try {
            MovementSessionUploadGate.withSession(sessionId) {
                val config = MovementPointStore.readConfig(context, sessionId) ?: return@withSession if (
                    MovementPointStore.isUploadPaused(context, sessionId)
                ) {
                    MovementBatchUploader.PostResult(
                        MovementBatchUploader.Outcome.PERMANENT,
                        detail = "encrypted_session_unreadable",
                    )
                } else {
                    null
                }
                if (config.uploadPaused) {
                    return@withSession MovementBatchUploader.PostResult(
                        MovementBatchUploader.Outcome.PERMANENT,
                        detail = config.pauseReason ?: "upload_paused",
                    )
                }
                val batch = MovementPointStore.peekBatch(
                    context,
                    sessionId,
                    config.batchMax.coerceIn(1, MovementUploadPolicy.MAX_BATCH),
                ) ?: return@withSession if (MovementPointStore.isUploadPaused(context, sessionId)) {
                    MovementBatchUploader.PostResult(
                        MovementBatchUploader.Outcome.PERMANENT,
                        detail = "encrypted_point_unreadable",
                    )
                } else {
                    MovementPointStore.clearIfDrainedAndInactive(context, sessionId)
                    null
                }
                val retryGateDelayMs = MovementPointStore.uploadRetryDelayMs(context, sessionId)
                if (retryGateDelayMs > 0L) {
                    return@withSession MovementBatchUploader.PostResult(
                        MovementBatchUploader.Outcome.TRANSIENT,
                        retryAfterMs = retryGateDelayMs,
                        detail = "durable_retry_after_gate",
                    )
                }
                val posted = MovementBatchUploader.post(config, batch)
                if (posted.outcome == MovementBatchUploader.Outcome.TRANSIENT &&
                    posted.retryAfterMs != null && posted.retryAfterMs > 0L
                ) {
                    val notBeforeMs = MovementUploadPolicy.retryGateDeadlineMs(
                        System.currentTimeMillis(),
                        posted.retryAfterMs,
                    )
                    MovementPointStore.deferUploadsUntil(context, sessionId, notBeforeMs)
                }
                if (posted.outcome == MovementBatchUploader.Outcome.SUCCESS &&
                    !MovementPointStore.removeThrough(context, sessionId, batch.lastSequence)
                ) {
                    MovementBatchUploader.PostResult(
                        MovementBatchUploader.Outcome.TRANSIENT,
                        detail = "queue_commit_failed",
                    )
                } else {
                    posted
                }
            }
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            MovementBatchUploader.PostResult(
                MovementBatchUploader.Outcome.TRANSIENT,
                detail = "upload_interrupted",
            )
        }
}

/** HTTP contract shared by foreground and WorkManager uploaders. */
object MovementBatchUploader {
    enum class Outcome { SUCCESS, UNAUTHORIZED, TRANSIENT, PERMANENT }

    data class PostResult(
        val outcome: Outcome,
        val retryAfterMs: Long? = null,
        val detail: String? = null,
    )

    fun post(
        config: MovementPointStore.SessionConfig,
        batch: MovementPointStore.StoredBatch,
    ): PostResult = try {
        MovementSessionUploadGate.withSession(config.sessionId) {
            postLocked(config, batch)
        }
    } catch (_: InterruptedException) {
        Thread.currentThread().interrupt()
        PostResult(Outcome.TRANSIENT, detail = "upload_interrupted")
    }

    private fun postLocked(
        config: MovementPointStore.SessionConfig,
        batch: MovementPointStore.StoredBatch,
    ): PostResult {
        val points = JSONArray()
        batch.points.forEach { points.put(it.json) }
        val body = JSONObject().put("points", points).toString()
        var connection: HttpURLConnection? = null
        return try {
            connection = (URL("${config.baseUrl}/v1/movement/points/batch").openConnection()
                as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 5_000
                readTimeout = 10_000
                doOutput = true
                setRequestProperty("Content-Type", "application/json")
                setRequestProperty("Authorization", "Bearer ${config.token}")
                setRequestProperty(
                    "Idempotency-Key",
                    "mvpts-${config.sessionId}-${batch.firstSequence}-${batch.lastSequence}",
                )
            }
            connection.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            when (val code = connection.responseCode) {
                in 200..299 -> validateAcknowledgement(connection, config, batch)
                else -> {
                    // Idempotency middleware returns 409/request_in_progress while the identical
                    // request is still committing. Unknown 409s are conservatively retried; only
                    // explicit terminal-session errors may pause the queue.
                    val errorCode = if (code == 409) readErrorCode(connection) else null
                    val outcome = classifyHttpFailure(code, errorCode)
                    if (outcome == Outcome.PERMANENT) {
                        Log.w(
                            "MovementBatchUploader",
                            "movement upload rejected with HTTP $code (${errorCode ?: "unknown"})",
                        )
                    }
                    PostResult(
                        outcome,
                        retryAfterMs = if (outcome == Outcome.TRANSIENT) {
                            retryAfterMillis(connection)
                        } else {
                            null
                        },
                        detail = errorCode ?: "http_$code",
                    )
                }
            }
        } catch (e: Exception) {
            Log.w("MovementBatchUploader", "movement batch POST failed", e)
            PostResult(Outcome.TRANSIENT, detail = "network_failure")
        } finally {
            connection?.disconnect()
        }
    }

    private fun validateAcknowledgement(
        connection: HttpURLConnection,
        config: MovementPointStore.SessionConfig,
        batch: MovementPointStore.StoredBatch,
    ): PostResult {
        val payload = try {
            connection.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
        } catch (_: Exception) {
            return PostResult(Outcome.PERMANENT, detail = "invalid_acknowledgement")
        }
        val json = try { JSONObject(payload) } catch (_: Exception) {
            return PostResult(Outcome.PERMANENT, detail = "invalid_acknowledgement")
        }
        val accepted = json.optIntOrNull("accepted")
        val duplicates = json.optIntOrNull("duplicates")
        // Older compatible servers omitted `rejected` when every submitted point was eligible.
        val rejected = if (json.has("rejected")) json.optIntOrNull("rejected") else 0
        val responseSessionId = if (json.has("session_id") && !json.isNull("session_id")) {
            try { json.getString("session_id") } catch (_: Exception) { null }
        } else {
            null
        }
        val valid = MovementUploadPolicy.acknowledgementMatches(
            expectedSessionId = config.sessionId,
            submitted = batch.points.size,
            responseSessionId = responseSessionId,
            accepted = accepted,
            duplicates = duplicates,
            rejected = rejected,
        )
        return if (valid) {
            PostResult(Outcome.SUCCESS)
        } else {
            Log.w("MovementBatchUploader", "server returned an invalid movement acknowledgement")
            PostResult(Outcome.PERMANENT, detail = "invalid_acknowledgement")
        }
    }

    private fun retryAfterMillis(connection: HttpURLConnection): Long? {
        val seconds = connection.getHeaderField("Retry-After")?.trim()?.toLongOrNull() ?: return null
        if (seconds <= 0L) return 0L
        return if (seconds > MovementUploadPolicy.MAX_RETRY_MS / 1_000L) {
            MovementUploadPolicy.MAX_RETRY_MS
        } else {
            seconds * 1_000L
        }
    }

    private fun readErrorCode(connection: HttpURLConnection): String? {
        val payload = try {
            connection.errorStream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }
        } catch (_: Exception) {
            null
        } ?: return null
        return try {
            JSONObject(payload).optString("error").trim().takeIf(String::isNotEmpty)
        } catch (_: Exception) {
            null
        }
    }

    internal fun classifyHttpFailure(statusCode: Int, errorCode: String?): Outcome = when {
        statusCode == 401 -> Outcome.UNAUTHORIZED
        statusCode == 408 || statusCode == 425 || statusCode == 429 -> Outcome.TRANSIENT
        statusCode == 409 -> if (errorCode != null && errorCode in PERMANENT_SESSION_CONFLICTS) {
            Outcome.PERMANENT
        } else {
            // Includes request_in_progress, malformed/empty bodies, and future conflict codes.
            Outcome.TRANSIENT
        }
        statusCode in 500..599 -> Outcome.TRANSIENT
        else -> Outcome.PERMANENT
    }

    private fun JSONObject.optIntOrNull(key: String): Int? {
        if (!has(key) || isNull(key)) return null
        return try { getInt(key) } catch (_: Exception) { null }
    }

    private val PERMANENT_SESSION_CONFLICTS = setOf(
        "no_active_session",
        "session_not_active",
        "movement_session_not_active",
        "session_mismatch",
        "movement_session_mismatch",
        "session_ended",
        "session_closed",
        "trip_ended",
        "invalid_session",
        "invalid_state",
    )
}
