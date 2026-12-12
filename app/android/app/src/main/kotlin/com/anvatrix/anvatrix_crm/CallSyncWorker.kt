package com.anvatrix.anvatrix_crm

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.ConnectivityManager
import android.os.BatteryManager
import android.os.Build
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.ForegroundInfo
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.OutOfQuotaPolicy
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.Locale
import java.util.concurrent.TimeUnit

/** Network-only durable outbox drain. Call capture never waits on network or recording upload. */
class CallSyncWorker(appContext: Context, params: WorkerParameters) : CoroutineWorker(appContext, params) {
    private sealed class HttpOutcome {
        data class Ok(val body: JSONObject) : HttpOutcome()
        data object AuthDead : HttpOutcome()
        data class Retry(val status: String, val retryAfterMs: Long? = null) : HttpOutcome()
        data class Halt(val status: String) : HttpOutcome()
    }

    private data class SyncAcknowledgement(
        val acknowledgedLocalIds: Set<String>,
        val pendingRecordings: Map<String, String>,
        val pendingIdsAreLocal: Boolean,
        val retryable: Boolean,
        val terminalRejects: Int,
    )

    private data class AuthorizedOutcome(
        val outcome: HttpOutcome,
        val token: String,
        val config: CallSyncConfig,
    )

    // MANDATORY for expedited requests: on API < 31 expedited work runs as a WorkManager
    // foreground service and crashes without this. Silent minimal-importance notification.
    override suspend fun getForegroundInfo(): ForegroundInfo =
        expeditedForegroundInfo(applicationContext)

    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        CallSyncDiagnostics.markAttempt(applicationContext, runAttemptCount)
        try {
            PROCESS_MUTEX.withLock { drainLocked() }
        } catch (cancelled: CancellationException) {
            CallSyncDiagnostics.mark(applicationContext, "drain_stopped_$stopReason")
            throw cancelled
        } catch (error: Throwable) {
            val failure = CallWorkerExecution.classify(error)
            CallSyncDiagnostics.mark(applicationContext, failure.status)
            when (failure.action) {
                CallWorkerExecution.Action.RETRY -> Result.retry()
                CallWorkerExecution.Action.HALT -> Result.failure(workDataOf("status" to failure.status))
            }
        }
    }

    private fun drainLocked(): Result {
        val context = applicationContext
        val loadedConfig = CallSyncConfig.load(context)
        if (loadedConfig == null) {
            CallSyncDiagnostics.mark(context, "config_missing")
            return Result.success()
        }
        var config: CallSyncConfig = loadedConfig
        // Any drain run that gets to execute is a chance to tell the agent their phone's own
        // settings are killing sync — the network paths below are exactly what those settings
        // block, so the server may never hear about it.
        CallSyncBlockNotifier.maybeNotify(context)
        val inheritedCaptureStatus = (CallSyncDiagnostics.snapshot(context)["status"] as? String)
            ?.takeIf { it in CAPTURE_FAILURE_STATUSES }
        if (config.tokenScopeMismatch) return halt(config, "token_scope_mismatch")
        if (config.credentialBindingMismatch) return halt(config, "credential_install_mismatch")
        val initialAuth = CallDeviceCredentialCoordinator.resolve(context, config)
        var token = when (initialAuth) {
            is CallDeviceCredentialCoordinator.Outcome.Ready -> initialAuth.token
            CallDeviceCredentialCoordinator.Outcome.AuthDead -> return halt(config, "auth_dead")
            is CallDeviceCredentialCoordinator.Outcome.Halt -> return halt(config, initialAuth.status)
            is CallDeviceCredentialCoordinator.Outcome.Retry -> return retry(
                config,
                config.token,
                HttpOutcome.Retry(initialAuth.status, initialAuth.retryAfterMs),
            )
        }
        if (token != config.token) {
            config = reloadAfterRenewal(config) ?: return Result.success()
        }
        if (!config.stillCurrent(context)) return Result.success()

        val batch = CallOutboxStore.peekEvents(context, config.scopeKey)
        CallOutboxStore.takeReadError()?.let { readError ->
            if (readError == "outbox_unreadable_reset") {
                // Every pending row failed to decode (Keystore key loss); peekEvents already
                // quarantined them. The CallLog is the durable source — rebuild immediately.
                CallCaptureWorker.enqueueNow(context)
            }
            return halt(config, readError)
        }
        var metadataNeedsFollowup = false
        var metadataTerminalRejects = 0
        if (batch.isNotEmpty()) {
            val calls = org.json.JSONArray().also { array ->
                batch.forEach { event -> array.put(if (config.v2Enabled) v2Payload(event) else event.payload) }
            }
            val body = JSONObject()
                .put("device_install_id", config.deviceInstallId)
                .put("calls", calls)
            if (config.v2Enabled) body.put("batch_id", CallSyncPolicy.batchId(batch.map { it.localId }))
            val path = if (config.v2Enabled) "/v2/calls/sync" else "/v1/calls/sync"
            val authorized = postJsonWithRenewal(
                config,
                token,
                "${config.baseUrl.trimEnd('/')}$path",
                body,
            )
            config = authorized.config
            token = authorized.token
            when (val outcome = authorized.outcome) {
                HttpOutcome.AuthDead -> return halt(config, "auth_dead")
                is HttpOutcome.Halt -> return halt(config, outcome.status)
                is HttpOutcome.Retry -> return retry(config, token, outcome)
                is HttpOutcome.Ok -> {
                    if (!config.stillCurrent(context)) return Result.success()
                    val acknowledgement = if (config.v2Enabled) {
                        parseV2Acknowledgement(outcome.body, batch)
                            ?: return retry(config, token, HttpOutcome.Retry("server_response_invalid"))
                    } else {
                        SyncAcknowledgement(
                            acknowledgedLocalIds = batch.mapTo(LinkedHashSet()) { it.localId },
                            pendingRecordings = pendingRecordingMap(outcome.body, "device_call_id"),
                            pendingIdsAreLocal = false,
                            retryable = false,
                            terminalRejects = 0,
                        )
                    }
                    metadataNeedsFollowup = acknowledgement.retryable
                    metadataTerminalRejects += acknowledgement.terminalRejects
                    if (!CallOutboxStore.acknowledgeAndQueueRecordings(
                            context,
                            config.scopeKey,
                            batch,
                            acknowledgement.pendingRecordings,
                            acknowledgement.acknowledgedLocalIds,
                            acknowledgement.pendingIdsAreLocal,
                        )
                    ) {
                        CallSyncDiagnostics.mark(context, "outbox_checkpoint_failed")
                        return Result.retry()
                    }
                    // Server re-offer channel (audit 21-Aug-2026): wanted_recordings names
                    // promised-but-unfulfilled recordings beyond this batch (jobs lost to
                    // quarantine/reinstall, sweeper-reaped rows). Rebuild their upload jobs
                    // now so they drain in this very run.
                    val wanted = wantedRecordingMap(outcome.body)
                    if (wanted.isNotEmpty()) {
                        CallOutboxStore.requeueWantedRecordings(context, config.scopeKey, wanted)
                    }
                }
            }
        }

        var recordingNeedsFollowup = false
        var recordingNonBatteryFollowup = false
        var recordingDeferredForBattery = false
        var recordingFollowupDelayMs: Long? = null
        val battery = batteryState(context)
        val unmetered = isUnmeteredNetwork(context)
        val recordingJobs = CallOutboxStore.peekRecordingJobs(
            context,
            config.scopeKey,
            limit = CallSyncPolicy.recordingJobsPerRun(battery.charging, unmetered),
        )
        CallOutboxStore.takeReadError()?.let { return halt(config, it) }
        for (job in recordingJobs) {
            if (!config.stillCurrent(context) || isStopped) return Result.success()
            if (CallSyncPolicy.shouldDeferLargeRecording(
                    job.candidate.sizeBytes,
                    battery.percent,
                    battery.charging,
                )
            ) {
                recordingNeedsFollowup = true
                recordingDeferredForBattery = true
                if (!CallOutboxStore.recordingDefer(
                        context,
                        job.sequence,
                        "recording_low_battery",
                        LOW_BATTERY_RETRY_MS,
                    )
                ) return Result.retry()
                continue
            }
            // A resumable job uses the richer multipart status/list-parts contract inside
            // uploadStep. Avoid a second GET that cannot reconcile provider ETags.
            if (job.multipart == null) {
                val remoteStatus = RecordingUploader.remoteStatus(config.baseUrl, token, job.callId)
                if (remoteStatus == "active" || remoteStatus == "deleted") {
                    if (!CallOutboxStore.recordingComplete(context, job.sequence)) return Result.retry()
                    continue
                }
            }
            val step = RecordingUploader.uploadStep(
                context = context,
                baseUrl = config.baseUrl,
                token = token,
                callId = job.callId,
                rec = job.candidate,
                disclosure = job.disclosure,
                priorProgress = job.multipart,
                persistProgress = { CallOutboxStore.saveMultipart(context, job, it) },
                continueCheck = { config.stillCurrent(context) && !isStopped },
                maxPartsPerRun = CallSyncPolicy.multipartPartsPerRun(
                    battery.charging,
                    unmetered,
                ),
            )
            when (step.status) {
                RecordingUploader.StepStatus.COMPLETE -> {
                    if (!CallOutboxStore.recordingComplete(context, job.sequence)) return Result.retry()
                }
                RecordingUploader.StepStatus.IN_PROGRESS -> {
                    recordingNeedsFollowup = true
                    recordingNonBatteryFollowup = true
                    val delay = 15_000L
                    recordingFollowupDelayMs = recordingFollowupDelayMs?.let { minOf(it, delay) } ?: delay
                    if (!CallOutboxStore.recordingRetry(
                            context,
                            job.sequence,
                            "multipart_in_progress",
                            delay,
                        )
                    ) return Result.retry()
                }
                RecordingUploader.StepStatus.RETRY -> {
                    // A source proven deleted across many attempts is a permanent loss, not a
                    // retry (OEM auto-clean, user delete). Terminal the job AND stamp the
                    // owning event with recording_blocked_reason=source_file_missing — the
                    // re-send tells the server to record the explicit miss and stop offering
                    // this call in wanted_recordings. Without this, the job retried every 6h
                    // forever, pinned its event against purge, and nobody was ever told.
                    if (step.reason == "file_missing" &&
                        job.attempts + 1 >= FILE_MISSING_TERMINAL_ATTEMPTS
                    ) {
                        if (!CallOutboxStore.recordingTerminal(
                                context,
                                job.sequence,
                                "source_file_missing",
                            )
                        ) return Result.retry()
                        if (CallOutboxStore.flagRecordingLost(context, config.scopeKey, job.legacyId)) {
                            metadataNeedsFollowup = true
                        }
                        continue
                    }
                    recordingNeedsFollowup = true
                    recordingNonBatteryFollowup = true
                    val delay = step.retryAfterMs ?: recordingBackoffMs(job.attempts)
                    recordingFollowupDelayMs = recordingFollowupDelayMs?.let { minOf(it, delay) } ?: delay
                    if (!CallOutboxStore.recordingRetry(
                            context,
                            job.sequence,
                            step.reason ?: "recording_retry",
                            delay,
                        )
                    ) return Result.retry()
                }
                RecordingUploader.StepStatus.REINITIALIZE -> {
                    recordingNeedsFollowup = true
                    recordingNonBatteryFollowup = true
                    val delay = step.retryAfterMs ?: 5_000L
                    recordingFollowupDelayMs = recordingFollowupDelayMs?.let { minOf(it, delay) } ?: delay
                    if (!CallOutboxStore.recordingRetry(
                            context,
                            job.sequence,
                            step.reason ?: "recording_reinitialize",
                            delay,
                            resetMultipart = true,
                        )
                    ) return Result.retry()
                }
                RecordingUploader.StepStatus.AUTH_DEAD -> {
                    return halt(config, "auth_dead")
                }
                RecordingUploader.StepStatus.TERMINAL -> {
                    if (!CallOutboxStore.recordingTerminal(
                            context,
                            job.sequence,
                            step.reason ?: "recording_terminal",
                        )
                    ) return Result.retry()
                }
            }
        }

        val backlog = CallOutboxStore.pendingEventCount(context, config.scopeKey)
        val recordingBacklog = CallOutboxStore.pendingRecordingCount(context, config.scopeKey)
        // /sync stamps heartbeat when there was metadata. An explicit heartbeat is still required
        // for a healthy idle phone and after recording-only work.
        if (batch.isEmpty()) {
            val authorized = postHeartbeatWithRenewal(config, token, "ok")
            config = authorized.config
            token = authorized.token
            when (val heartbeat = authorized.outcome) {
                HttpOutcome.AuthDead -> return halt(config, "auth_dead")
                is HttpOutcome.Retry -> return retry(config, token, heartbeat)
                is HttpOutcome.Halt -> return halt(config, heartbeat.status)
                is HttpOutcome.Ok -> {
                    // The heartbeat is the one request an idle device keeps making — a fully
                    // acked outbox never POSTs /sync again, so this is the re-offer channel of
                    // last resort for server-known missing recordings (audit 21-Aug-2026).
                    val wanted = wantedRecordingMap(heartbeat.body)
                    if (wanted.isNotEmpty() &&
                        CallOutboxStore.requeueWantedRecordings(context, config.scopeKey, wanted) > 0
                    ) {
                        recordingNeedsFollowup = true
                        recordingNonBatteryFollowup = true
                        recordingFollowupDelayMs = recordingFollowupDelayMs
                            ?.let { minOf(it, 5_000L) } ?: 5_000L
                    }
                }
            }
        }
        val finalStatus = inheritedCaptureStatus ?: when {
            metadataTerminalRejects > 0 -> "metadata_terminal_reject"
            metadataNeedsFollowup -> "metadata_retry_pending"
            recordingDeferredForBattery && !recordingNonBatteryFollowup -> "recording_low_battery"
            recordingNeedsFollowup -> "recording_pending"
            else -> "healthy"
        }
        CallSyncDiagnostics.mark(
            context,
            finalStatus,
            backlog,
            recordingBacklog,
            successful = true,
        )
        // A fully authorized drain proves the credential family is healthy again.
        CallSyncDiagnostics.resetAuthDeadStreak(context)
        CallMobileHealthReporter.report(context, config, finalStatus)
        val nonBatteryDelay = listOfNotNull(
            15_000L.takeIf { metadataNeedsFollowup },
            recordingFollowupDelayMs.takeIf { recordingNonBatteryFollowup },
        ).minOrNull()
        // Two-speed backlog chain (owner GO 22-Jul-2026): a run that still left recording backlog
        // schedules its own follow-up drain instead of parking until the 15-minute periodic.
        val backlogChainDelay = CallSyncPolicy.backlogChainDelayMs(
            pendingRecordings = recordingBacklog,
            attemptedThisRun = recordingJobs.size,
            charging = battery.charging,
            unmetered = unmetered,
            batteryPercent = battery.percent,
        )
        // The follow-up runs at the SOONEST applicable delay — the chain must never be suppressed
        // by one failing job's long backoff (review 22-Jul-2026, HIGH): a single RETRY at high
        // attempts would otherwise stretch nonBatteryDelay toward the 6h cap and, because
        // UNIQUE_DRAIN APPENDs behind a pending request, park metadata sync + fresh recordings +
        // 4,000 clean jobs behind it. min() is busy-loop safe: the failing job stays excluded by
        // its own next_attempt_ms, and a chained run that peeks zero eligible jobs stops via the
        // attemptedThisRun==0 guard. When no chain applies, the original retry/defer pacing (and
        // the 15-minute periodic fallback) is unchanged.
        val followupDelay = listOfNotNull(
            nonBatteryDelay,
            LOW_BATTERY_RETRY_MS.takeIf { recordingDeferredForBattery },
            backlogChainDelay,
        ).minOrNull()
        if (followupDelay != null) enqueueDrain(context, followupDelay)
        return Result.success()
    }

    private data class BatteryState(val percent: Int?, val charging: Boolean)

    // Unmetered (Wi-Fi/ethernet) gates TURBO backlog drain only — never correctness. Unknown or
    // failed lookup conservatively reports metered so turbo never spends mobile data by accident.
    private fun isUnmeteredNetwork(context: Context): Boolean = runCatching {
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
        cm != null && !cm.isActiveNetworkMetered
    }.getOrDefault(false)

    private fun batteryState(context: Context): BatteryState {
        val state = runCatching {
            context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        }.getOrNull() ?: return BatteryState(null, false)
        val level = state.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        val scale = state.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
        val percent = if (level >= 0 && scale > 0) (level * 100 / scale).coerceIn(0, 100) else null
        val status = state.getIntExtra(BatteryManager.EXTRA_STATUS, BatteryManager.BATTERY_STATUS_UNKNOWN)
        val charging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
            status == BatteryManager.BATTERY_STATUS_FULL
        return BatteryState(percent, charging)
    }

    private fun retry(config: CallSyncConfig, token: String?, outcome: HttpOutcome.Retry): Result {
        val context = applicationContext
        val backlog = CallOutboxStore.pendingEventCount(context, config.scopeKey)
        val recBacklog = CallOutboxStore.pendingRecordingCount(context, config.scopeKey)
        CallSyncDiagnostics.mark(
            context,
            outcome.status,
            backlog,
            recBacklog,
            outcome.retryAfterMs?.let { System.currentTimeMillis() + it },
        )
        CallMobileHealthReporter.report(context, config, outcome.status)
        // Best-effort server visibility for non-auth failures. Never let this replace the original
        // classification if the heartbeat endpoint is also unavailable.
        if (!token.isNullOrEmpty()) {
            postHeartbeat(config, token, CallSyncDiagnostics.heartbeatStatus(outcome.status))
        }
        if (outcome.retryAfterMs != null) {
            enqueueDrain(context, outcome.retryAfterMs)
            return Result.success()
        }
        return Result.retry()
    }

    private fun halt(config: CallSyncConfig, status: String): Result {
        val context = applicationContext
        val authStreak = if (CallSyncPolicy.haltRequiresCollectorDisable(status)) {
            CallSyncDiagnostics.incrementAuthDeadStreak(context)
        } else {
            null
        }
        if (authStreak != null &&
            !CallSyncPolicy.authDeadShouldDisable(authStreak.streak, authStreak.elapsedSinceFirstMs)
        ) {
            // First definitive rejection: it may be a transient server-side auth misfire (a deploy
            // blip, a token_version race). Keep the enrollment + schedule ONE deferred confirmation
            // drain; the second consecutive rejection performs the real disable below. Legitimate
            // revocation therefore still lands within ~2 runs.
            CallSyncDiagnostics.mark(
                context,
                "auth_retry_pending",
                CallOutboxStore.pendingEventCount(context, config.scopeKey),
                CallOutboxStore.pendingRecordingCount(context, config.scopeKey),
            )
            CallMobileHealthReporter.report(context, config, "auth_retry_pending")
            enqueueDrain(context, AUTH_RETRY_DELAY_MS)
            // MUST be success, exactly like retry(): APPEND_OR_REPLACE hangs the +30min
            // confirmation drain off THIS chain, and WorkManager marks dependents of failed
            // work FAILED — a failure here would silently cancel the confirmation, and the
            // next call-end capture would REPLACE the dead chain and drain immediately,
            // turning a transient auth blip into the strike-2 self-destruct.
            return Result.success(workDataOf("status" to "auth_retry_pending"))
        }
        CallSyncDiagnostics.mark(
            context,
            status,
            CallOutboxStore.pendingEventCount(context, config.scopeKey),
            CallOutboxStore.pendingRecordingCount(context, config.scopeKey),
        )
        if (CallSyncPolicy.haltRequiresCollectorDisable(status)) {
            CallSyncDiagnostics.resetAuthDeadStreak(context)
            // The server rejected both the purpose token and opaque-credential renewal, twice in a
            // row. Remove only auth/configuration so the next explicit foreground session
            // re-enrolls. The encrypted, installation-scoped outbox and auth_dead diagnostics
            // intentionally remain intact.
            SecureTokenStore.clearDeviceSyncToken(context)
            CallNativeConfigStore.invalidate(context)
            cancelAll(context)
        }
        // Report after the local fail-closed boundary. A slow/unreachable health endpoint can never
        // leave deactivated collectors enabled while the best-effort request times out.
        CallMobileHealthReporter.report(context, config, status)
        return Result.failure(workDataOf("status" to status))
    }

    private fun postHeartbeat(config: CallSyncConfig, token: String, status: String): HttpOutcome {
        return postJson(
            "${config.baseUrl.trimEnd('/')}/v1/calls/heartbeat",
            token,
            heartbeatBody(config, status),
        )
    }

    private fun postHeartbeatWithRenewal(
        config: CallSyncConfig,
        token: String,
        status: String,
    ): AuthorizedOutcome = postJsonWithRenewal(
        config,
        token,
        "${config.baseUrl.trimEnd('/')}/v1/calls/heartbeat",
        heartbeatBody(config, status),
    )

    private fun heartbeatBody(config: CallSyncConfig, status: String): JSONObject = JSONObject()
            .put("device_install_id", config.deviceInstallId)
            .put("status", status)
            .put("platform", "android")
            .put("app_version", appVersion())

    private fun postJsonWithRenewal(
        config: CallSyncConfig,
        token: String,
        url: String,
        body: JSONObject,
    ): AuthorizedOutcome {
        val first = postJson(url, token, body)
        if (first !is HttpOutcome.AuthDead || config.deviceCredential.isNullOrEmpty()) {
            return AuthorizedOutcome(first, token, config)
        }
        return when (val renewed = CallDeviceCredentialCoordinator.resolve(applicationContext, config, force = true)) {
            is CallDeviceCredentialCoordinator.Outcome.Ready -> {
                val refreshedConfig = reloadAfterRenewal(config)
                    ?: return AuthorizedOutcome(HttpOutcome.Retry("config_changed"), token, config)
                AuthorizedOutcome(postJson(url, renewed.token, body), renewed.token, refreshedConfig)
            }
            CallDeviceCredentialCoordinator.Outcome.AuthDead ->
                AuthorizedOutcome(HttpOutcome.AuthDead, token, config)
            is CallDeviceCredentialCoordinator.Outcome.Halt ->
                AuthorizedOutcome(HttpOutcome.Halt(renewed.status), token, config)
            is CallDeviceCredentialCoordinator.Outcome.Retry -> AuthorizedOutcome(
                HttpOutcome.Retry(renewed.status, renewed.retryAfterMs),
                token,
                config,
            )
        }
    }

    private fun reloadAfterRenewal(previous: CallSyncConfig): CallSyncConfig? {
        val current = CallSyncConfig.load(applicationContext) ?: return null
        if (
            current.scope != previous.scope ||
            current.deviceInstallId != previous.deviceInstallId ||
            current.generation != previous.generation ||
            current.tokenScopeMismatch || current.credentialBindingMismatch
        ) return null
        return current
    }

    private fun postJson(url: String, token: String, body: JSONObject): HttpOutcome {
        var connection: HttpURLConnection? = null
        return try {
            connection = (URL(url).openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 15_000
                readTimeout = 30_000
                doOutput = true
                setRequestProperty("Content-Type", "application/json")
                setRequestProperty("Authorization", "Bearer $token")
            }
            connection.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
            val code = connection.responseCode
            when {
                code in 200..299 -> {
                    val text = connection.inputStream.bufferedReader().use { it.readText() }
                    HttpOutcome.Ok(if (text.isEmpty()) JSONObject() else JSONObject(text))
                }
                code == 401 || code == 403 -> HttpOutcome.AuthDead
                code == 408 || code == 425 || code == 429 || code in 500..599 -> HttpOutcome.Retry(
                    if (code == 429) "rate_limited" else "server_retry",
                    CallSyncPolicy.retryAfterMillis(connection.getHeaderField("Retry-After")),
                )
                else -> HttpOutcome.Halt("server_rejected_$code")
            }
        } catch (_: Exception) {
            HttpOutcome.Retry("network")
        } finally {
            connection?.disconnect()
        }
    }

    private fun v2Payload(event: CallOutboxStore.StoredEvent): JSONObject =
        JSONObject(event.payload.toString())
            .removeAndReturn("device_call_id")
            .put("event_id", event.localId)
            .put("legacy_device_call_id", event.legacyId)

    private fun parseV2Acknowledgement(
        response: JSONObject,
        batch: List<CallOutboxStore.StoredEvent>,
    ): SyncAcknowledgement? {
        val results = response.optJSONArray("results") ?: return null
        val offered = batch.mapTo(HashSet()) { it.localId }
        val acknowledged = LinkedHashSet<String>()
        var retryable = false
        var terminalRejects = 0
        for (index in 0 until results.length()) {
            val item = results.optJSONObject(index) ?: continue
            val eventId = item.optString("event_id", "")
            if (!offered.contains(eventId)) continue
            when (item.optString("status", "")) {
                "accepted", "duplicate" -> acknowledged += eventId
                "terminal_reject" -> {
                    acknowledged += eventId
                    terminalRejects += 1
                }
                "retryable_reject" -> retryable = true
                else -> retryable = true
            }
        }
        if (acknowledged.size < offered.size) retryable = true
        return SyncAcknowledgement(
            acknowledgedLocalIds = acknowledged,
            pendingRecordings = pendingRecordingMap(response, "event_id"),
            pendingIdsAreLocal = true,
            retryable = retryable,
            terminalRejects = terminalRejects,
        )
    }

    private fun pendingRecordingMap(response: JSONObject, idField: String): Map<String, String> {
        val pending = response.optJSONArray("pending_recordings") ?: return emptyMap()
        val result = LinkedHashMap<String, String>()
        for (index in 0 until pending.length()) {
            val item = pending.optJSONObject(index) ?: continue
            val callId = item.optString("call_id", "")
            val eventId = item.optString(idField, "")
            if (callId.isNotEmpty() && eventId.isNotEmpty()) result[eventId] = callId
        }
        return result
    }

    // wanted_recordings rides /sync and /heartbeat responses keyed by the server's stored
    // device_call_id. Ids the outbox cannot map (a reinstall with a different identity, a
    // pre-upgrade server that omits the field) fall through harmlessly in the store.
    private fun wantedRecordingMap(response: JSONObject): Map<String, String> {
        val wantedItems = response.optJSONArray("wanted_recordings") ?: return emptyMap()
        val result = LinkedHashMap<String, String>()
        for (index in 0 until wantedItems.length()) {
            val item = wantedItems.optJSONObject(index) ?: continue
            val callId = item.optString("call_id", "")
            val deviceCallId = item.optString("device_call_id", "")
            if (callId.isNotEmpty() && deviceCallId.isNotEmpty()) result[deviceCallId] = callId
        }
        return result
    }

    private fun JSONObject.removeAndReturn(key: String): JSONObject {
        remove(key)
        return this
    }

    private fun appVersion(): String = try {
        applicationContext.packageManager.getPackageInfo(applicationContext.packageName, 0).versionName ?: ""
    } catch (_: Exception) {
        ""
    }

    companion object {
        private const val LOW_BATTERY_RETRY_MS = 30L * 60 * 1000
        private const val AUTH_RETRY_DELAY_MS = 30L * 60 * 1000
        // After this many attempts whose LAST answer was still "source file gone", the job is a
        // permanent loss, not a retry. attempts is a lifetime counter (earlier non-missing
        // retries inflate it) — acceptable: with the 30s<<n backoff, ten attempts still spans
        // hours of consecutive confirmation before the loss is declared.
        private const val FILE_MISSING_TERMINAL_ATTEMPTS = 10
        private const val UNIQUE_PERIODIC = "anvatrix_call_sync_periodic"
        private const val UNIQUE_DRAIN = "anvatrix_call_sync_drain"
        private const val UNIQUE_DRAIN_DEFERRED = "anvatrix_call_sync_drain_deferred"
        // Delays at/under this are short chain steps and ride the primary drain queue; anything
        // longer is a deferral/backoff (low battery 30min, auth strike-1 30min, Retry-After up
        // to 24h, a failing job's 6h backoff) and must go to the SEPARATE deferred queue —
        // APPEND_OR_REPLACE on one shared name parked every fresh call-end drain behind the
        // pending delayed request, turning ~10s syncs into 30min-24h ones (audit 21-Aug-2026).
        private const val DRAIN_DEFER_THRESHOLD_MS = 60_000L
        private const val UNIQUE_NUDGE_CAPTURE = "anvatrix_call_capture_nudge"
        private const val UNIQUE_NUDGE_DRAIN = "anvatrix_call_sync_nudge"
        private const val SYNC_CHANNEL = "anvatrix_sync"
        private const val SYNC_NOTIFICATION_ID = 4717
        const val WORK_TAG = "anvatrix_call_sync"
        private val PROCESS_MUTEX = Mutex()
        private val CAPTURE_FAILURE_STATUSES = setOf(
            "permission_denied",
            "phone_state_permission_denied",
            "office_sim_missing",
            "office_sim_ambiguous",
            "sim_attribution_failed",
            "call_log_query_failed",
            "outbox_write_failed",
            "capture_checkpoint_failed",
            "worker_exception",
            "queue_payload_invalid",
        )

        fun enqueuePeriodic(context: Context) {
            val request = PeriodicWorkRequestBuilder<CallCaptureWorker>(15, TimeUnit.MINUTES)
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
                .addTag(WORK_TAG)
                .build()
            WorkManager.getInstance(context).enqueueUniquePeriodicWork(
                UNIQUE_PERIODIC,
                ExistingPeriodicWorkPolicy.UPDATE,
                request,
            )
        }

        fun enqueueDrain(context: Context, delayMs: Long = 0L) {
            val request = drainRequest(delayMs)
            if (delayMs > DRAIN_DEFER_THRESHOLD_MS) {
                // REPLACE, not APPEND: every deferral run recomputes its own follow-up, so the
                // latest "next deferred drain at +X" always wins; appending would stack delays.
                WorkManager.getInstance(context).enqueueUniqueWork(
                    UNIQUE_DRAIN_DEFERRED,
                    ExistingWorkPolicy.REPLACE,
                    request,
                )
                return
            }
            WorkManager.getInstance(context).enqueueUniqueWork(
                UNIQUE_DRAIN,
                ExistingWorkPolicy.APPEND_OR_REPLACE,
                request,
            )
        }

        /**
         * FCM data-nudge entry: run capture AND drain inside the short high-priority window a
         * data message grants. Expedited requests can be neither chained nor delayed, so these
         * are two independent unique works — the drain flushes the already-captured backlog
         * while capture refreshes it (capture's completion chains a regular drain for anything
         * new). KEEP: an in-flight nudge absorbs repeat nudges. Both workers self-gate on the
         * persisted native config, so a logged-out install no-ops.
         */
        fun enqueueExpeditedNudge(context: Context) {
            val manager = WorkManager.getInstance(context)
            manager.enqueueUniqueWork(
                UNIQUE_NUDGE_CAPTURE,
                ExistingWorkPolicy.KEEP,
                OneTimeWorkRequestBuilder<CallCaptureWorker>()
                    .setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST)
                    .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
                    .addTag(WORK_TAG)
                    .build(),
            )
            manager.enqueueUniqueWork(
                UNIQUE_NUDGE_DRAIN,
                ExistingWorkPolicy.KEEP,
                OneTimeWorkRequestBuilder<CallSyncWorker>()
                    .setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST)
                    .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
                    .setConstraints(
                        Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build(),
                    )
                    .addTag(WORK_TAG)
                    .build(),
            )
        }

        /**
         * Expedited work on API < 31 executes as a WorkManager foreground service and CRASHES
         * without a ForegroundInfo. Deliberately the 2-arg form (no service type): the FGS
         * path never runs on 31+, and pre-34 an untyped startForeground needs no manifest
         * foregroundServiceType. IMPORTANCE_MIN keeps the moment silent.
         */
        internal fun expeditedForegroundInfo(context: Context): ForegroundInfo {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val channel = NotificationChannel(
                    SYNC_CHANNEL,
                    "Call sync",
                    NotificationManager.IMPORTANCE_MIN,
                ).apply {
                    description = "Brief background call sync"
                    setShowBadge(false)
                }
                context.getSystemService(NotificationManager::class.java)
                    ?.createNotificationChannel(channel)
            }
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(context, SYNC_CHANNEL)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
            }
            val notification = builder
                .setContentTitle("Syncing calls")
                .setSmallIcon(android.R.drawable.stat_notify_sync)
                .setOngoing(true)
                .build()
            return ForegroundInfo(SYNC_NOTIFICATION_ID, notification)
        }

        internal fun drainRequest(delayMs: Long = 0L) =
            OneTimeWorkRequestBuilder<CallSyncWorker>()
                .setInitialDelay(delayMs.coerceAtLeast(0L), TimeUnit.MILLISECONDS)
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .addTag(WORK_TAG)
                .build()

        fun cancelAll(context: Context) {
            val manager = WorkManager.getInstance(context)
            manager.cancelAllWorkByTag(WORK_TAG)
            manager.cancelUniqueWork(UNIQUE_PERIODIC)
            manager.cancelUniqueWork(UNIQUE_DRAIN)
            manager.cancelUniqueWork(UNIQUE_DRAIN_DEFERRED)
            manager.cancelUniqueWork(PhoneStateReceiver.UNIQUE_WORK)
            manager.cancelUniqueWork("anvatrix_call_capture_now")
            manager.cancelUniqueWork(UNIQUE_NUDGE_CAPTURE)
            manager.cancelUniqueWork(UNIQUE_NUDGE_DRAIN)
            manager.cancelUniqueWork("${PhoneStateReceiver.UNIQUE_WORK}_recording_45s")
            manager.cancelUniqueWork("${PhoneStateReceiver.UNIQUE_WORK}_recording_150s")
            manager.cancelUniqueWork(PhoneStateReceiver.UNIQUE_WORK_IDLE_12)
            manager.cancelUniqueWork(PhoneStateReceiver.UNIQUE_WORK_IDLE_40)
            manager.cancelUniqueWork("anvatrix_call_sync_oneoff_idle12")
            manager.cancelUniqueWork("anvatrix_call_sync_oneoff_idle40")
            manager.cancelUniqueWork(PhoneStateReceiver.UNIQUE_WORK_LATE)
            manager.cancelUniqueWork(PhoneStateReceiver.UNIQUE_WORK_LATE_10M)
        }

        /** V1 identity retained exactly for server dedupe during the expand rollout. */
        fun deviceCallId(number: String, dateMs: Long, apiType: String): String {
            val input = "${dedupeNumber(number)}|$dateMs|$apiType"
            val digest = MessageDigest.getInstance("SHA-256").digest(input.toByteArray(Charsets.UTF_8))
            return "dc_${digest.joinToString("") { "%02x".format(it) }}"
        }

        private fun dedupeNumber(value: String): String {
            val trimmed = value.trim().lowercase(Locale.US)
            if (trimmed.isEmpty()) return ""
            val digits = trimmed.replace(Regex("\\D+"), "")
            val starts6to9 = { text: String -> text.isNotEmpty() && text[0] in '6'..'9' }
            if (digits.length == 10 && starts6to9(digits)) return "+91$digits"
            if (digits.length == 11 && digits.startsWith("0") && starts6to9(digits.substring(1))) {
                return "+91${digits.substring(1)}"
            }
            if (digits.length == 12 && digits.startsWith("91") && starts6to9(digits.substring(2))) {
                return "+$digits"
            }
            if (trimmed.startsWith("+") && digits.isNotEmpty()) return "+$digits"
            return trimmed.replace(Regex("[\\s().\\-]+"), "")
        }

        internal fun recordingBackoffMs(attempts: Int): Long {
            val exponent = attempts.coerceIn(0, 12)
            return (30_000L shl exponent).coerceAtMost(6L * 60 * 60 * 1000)
        }
    }
}
