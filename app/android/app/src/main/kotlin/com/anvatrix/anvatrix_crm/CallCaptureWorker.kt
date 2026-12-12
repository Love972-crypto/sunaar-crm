package com.anvatrix.anvatrix_crm

import android.content.Context
import androidx.work.BackoffPolicy
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.TimeUnit

/** Unconstrained local capture. Network availability never controls whether a call reaches disk. */
class CallCaptureWorker(appContext: Context, params: WorkerParameters) : CoroutineWorker(appContext, params) {
    // MANDATORY for the expedited nudge path: on API < 31 expedited work runs as a
    // WorkManager foreground service and crashes without this.
    override suspend fun getForegroundInfo(): androidx.work.ForegroundInfo =
        CallSyncWorker.expeditedForegroundInfo(applicationContext)

    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        CallSyncDiagnostics.markAttempt(applicationContext, runAttemptCount)
        try {
            PROCESS_MUTEX.withLock { captureLocked() }
        } catch (cancelled: CancellationException) {
            CallSyncDiagnostics.mark(applicationContext, "capture_stopped_$stopReason")
            throw cancelled
        } catch (error: Throwable) {
            val failure = CallWorkerExecution.classify(error)
            CallSyncDiagnostics.mark(applicationContext, failure.status)
            CallSyncWorker.enqueueDrain(applicationContext)
            when (failure.action) {
                CallWorkerExecution.Action.RETRY -> Result.retry()
                CallWorkerExecution.Action.HALT -> Result.failure()
            }
        }
    }

    private fun captureLocked(): Result {
        val context = applicationContext
        val config = CallSyncConfig.load(context)
        if (config == null) {
            CallSyncDiagnostics.mark(context, "config_missing")
            return Result.success()
        }
        if (config.tokenScopeMismatch) {
            CallSyncDiagnostics.mark(context, "token_scope_mismatch")
            return Result.failure()
        }

        val prefs = context.getSharedPreferences(NATIVE_PREFS, Context.MODE_PRIVATE)
        val highWaterKey = "capture_high_water_${config.scopeKey}"
        val highWater = prefs.getLong(highWaterKey, 0L)
        val nowMs = System.currentTimeMillis()
        // Audit 26-Aug-2026 (P2-14). highWater is the newest CALL DATE, not "now", so an agent
        // whose last call was 60 days ago used to rescan from ~90 days back on every run — and
        // because the outbox purges acked events at 30 days those rows were re-inserted,
        // re-sent and re-acked in a slow loop. Clamp the window to the initial lookback.
        var since = maxOf(
            if (highWater > 0L) highWater - OVERLAP_MS else nowMs - INITIAL_WINDOW_MS,
            nowMs - INITIAL_WINDOW_MS,
        )
        if (config.installCutoffMs > 0L && since < config.installCutoffMs) since = config.installCutoffMs

        val scan = CallLogScanner.scan(
            context,
            since,
            config.officeSubscriptionId,
            config.officeSimFingerprint,
        )
        when (scan.status) {
            CallLogScanner.Status.CALL_LOG_PERMISSION_DENIED -> {
                return reportFailure("permission_denied", Result.failure())
            }
            CallLogScanner.Status.PHONE_STATE_PERMISSION_DENIED -> {
                return reportFailure("phone_state_permission_denied", Result.failure())
            }
            CallLogScanner.Status.OFFICE_SIM_MISSING -> {
                // SubscriptionManager can briefly enumerate no/ambiguous subscriptions right
                // after a reboot or SIM toggle. Result.failure here cancelled the chained
                // 39s/105s stages — exactly the stages that catch late-published recordings —
                // over a ten-second transient. Retry the stage a couple of times first; only a
                // persistent state is a real failure.
                return reportFailure("office_sim_missing", transientSimResult())
            }
            CallLogScanner.Status.OFFICE_SIM_AMBIGUOUS -> {
                return reportFailure("office_sim_ambiguous", transientSimResult())
            }
            CallLogScanner.Status.QUERY_FAILED -> {
                return reportFailure("call_log_query_failed", Result.retry())
            }
            CallLogScanner.Status.OK -> Unit
        }

        val prepared = scan.rows.mapNotNull { row ->
            if (!CallSyncPolicy.acceptableCallDate(row.dateMs, nowMs)) return@mapNotNull null
            if (config.installCutoffMs > 0L && row.dateMs < config.installCutoffMs) return@mapNotNull null
            val exactType = CallSyncPolicy.normalizedCallType(row.type)
            Prepared(
                row = row,
                exactType = exactType,
                durationSeconds = CallSyncPolicy.normalizedDurationSeconds(row.durationSeconds),
                legacyId = CallSyncWorker.deviceCallId(
                    row.number,
                    row.dateMs,
                    CallSyncPolicy.legacyHashCallType(exactType),
                ),
                localId = CallSyncPolicy.v2DeviceCallId(
                    config.deviceInstallId,
                    row.providerId,
                    row.dateMs,
                    exactType,
                ),
            )
        }

        // Personal-SIM / unattributable calls (in memory only, never stored or sent). PHONE_STATE
        // is device-wide, so they must compete for intervals and recordings — otherwise a personal
        // call's timing or audio is handed to an office call that happened near it.
        val competitorRows = scan.otherRows.filter {
            CallSyncPolicy.acceptableCallDate(it.dateMs, nowMs)
        }
        val timings = CallTimingReconciler.reconcile(
            prepared.map {
                CallTimingReconciler.CallInput(
                    key = it.localId,
                    dateMs = it.row.dateMs,
                    durationSeconds = it.durationSeconds,
                    type = it.exactType,
                )
            } + competitorRows.mapIndexed { index, row ->
                CallTimingReconciler.CallInput(
                    key = "competitor:$index",
                    dateMs = row.dateMs,
                    durationSeconds = CallSyncPolicy.normalizedDurationSeconds(row.durationSeconds),
                    type = CallSyncPolicy.normalizedCallType(row.type),
                )
            },
            CallTimelineStore.intervals(context, nowMs),
        )
        val preparedWithTiming = prepared.map { row ->
            val timing = timings[row.localId]
            if (timing == null) row
            else row.copy(
                durationSeconds = timing.durationSeconds,
                timing = timing,
            )
        }

        // Persist metadata before touching MediaStore/SAF. A slow, revoked, corrupt, or very large
        // recording tree can therefore never delay or roll back call metadata capture.
        val disclosure = RecordingUploader.Disclosure(
            config.disclosureVersion,
            config.disclosureLanguage,
            isoNow(),
        )
        if (!config.stillCurrent(context)) return Result.success()
        val metadataOnlyEvents = preparedWithTiming.map { toCapturedEvent(it, null, config, disclosure) }
        if (!CallOutboxStore.captureMetadata(context, config.scopeKey, metadataOnlyEvents)) {
            return reportFailure("outbox_write_failed", Result.retry())
        }
        val nextHighWater = preparedWithTiming.maxOfOrNull { it.row.dateMs } ?: highWater
        if (nextHighWater > highWater && !prefs.edit().putLong(highWaterKey, nextHighWater).commit()) {
            return reportFailure("capture_checkpoint_failed", Result.retry())
        }
        CallSyncWorker.enqueueDrain(context)

        val candidates = if (preparedWithTiming.any {
                CallSyncPolicy.recordingEligible(it.exactType, it.durationSeconds)
            } && RecordingMatch.canScan(context)
        ) {
            FilesystemScanner.discover(
                context,
                RecordingMatch.searchRoots(context),
                since,
                useMediaStore = RecordingMatch.hasMediaReadPermission(context),
                useRawScan = RecordingMatch.canRawScan(context),
                timeOnlyTrustedRoots = RecordingMatch.timeOnlyTrustedRoots(context),
                safTreeUri = RecordingMatch.safTreeUri(context),
            )
        } else {
            emptyList()
        }
        val matchInputs = preparedWithTiming
            .filter { CallSyncPolicy.recordingEligible(it.exactType, it.durationSeconds) }
            .map {
                FilesystemScanner.CallForMatching(
                    key = it.localId,
                    number = it.row.number,
                    startMs = it.row.dateMs,
                    durationMs = it.durationSeconds * 1000L,
                    startedAtMs = it.timing?.startedAtMs,
                    endedAtMs = it.timing?.endedAtMs,
                )
        }
        val competitorInputs = competitorRows
            .filter {
                CallSyncPolicy.recordingEligible(
                    CallSyncPolicy.normalizedCallType(it.type),
                    CallSyncPolicy.normalizedDurationSeconds(it.durationSeconds),
                )
            }
            .map {
                FilesystemScanner.CallForMatching(
                    key = "competitor",
                    number = it.number,
                    startMs = it.dateMs,
                    durationMs = CallSyncPolicy.normalizedDurationSeconds(it.durationSeconds) * 1000L,
                )
            }
        val matchOutcome = FilesystemScanner.matchAllDetailed(
            matchInputs,
            candidates,
            nowMs,
            competitorCalls = competitorInputs,
        )
        val matches = matchOutcome.matches
        CallSyncDiagnostics.addAmbiguousSkipped(context, matchOutcome.ambiguousSkipped)
        val events = preparedWithTiming.map { row -> toCapturedEvent(row, matches[row.localId], config, disclosure) }

        if (!config.stillCurrent(context)) return Result.success()
        if (!CallOutboxStore.capture(context, config.scopeKey, events)) {
            return reportFailure("outbox_write_failed", Result.retry())
        }
        val backlog = CallOutboxStore.pendingEventCount(context, config.scopeKey)
        val recordingBacklog = CallOutboxStore.pendingRecordingCount(context, config.scopeKey)
        CallSyncDiagnostics.mark(
            context,
            when {
                // Zero attributable rows while the office-SIM proof dropped rows it could not
                // resolve = the "healthy but capturing nothing" OEM state. Without a distinct
                // status the device heartbeats 'ok' forever while delivering no calls.
                events.isEmpty() && scan.unresolvedRows > 0 -> "sim_attribution_failed"
                events.isEmpty() -> "idle"
                else -> "captured"
            },
            backlog,
            recordingBacklog,
        )
        CallSyncWorker.enqueueDrain(context)
        return Result.success()
    }

    private fun reportFailure(status: String, result: Result): Result {
        CallSyncDiagnostics.mark(applicationContext, status)
        // Network-constrained reporter/drain surfaces the failure without coupling local capture
        // to connectivity. Existing metadata/recording queues remain untouched.
        CallSyncWorker.enqueueDrain(applicationContext)
        return result
    }

    // Post-reboot/SIM-toggle subscription enumeration is briefly empty or ambiguous. Retry the
    // stage (30s exponential backoff) so chained dependents survive the transient; a state that
    // persists across attempts is a genuine configuration failure.
    private fun transientSimResult(): Result =
        if (runAttemptCount < 3) Result.retry() else Result.failure()

    private fun toCapturedEvent(
        row: Prepared,
        match: Pair<FilesystemScanner.RecordingCandidate, Long>?,
        config: CallSyncConfig,
        disclosure: RecordingUploader.Disclosure,
    ): CallOutboxStore.CapturedEvent {
        val item = JSONObject()
            // V1 remains the wire identity during the expand phase. localId is the collision-safe
            // V2 identity retained durably for the backend cutover.
            .put("device_call_id", row.legacyId)
            .put("number", CallSyncPolicy.clampUtf16(row.row.number.trim(), CallSyncPolicy.MAX_NUMBER_LENGTH))
            .put("type", row.exactType)
            .put("duration_seconds", row.durationSeconds)
            .put("date_ms", row.row.dateMs)
            .put(
                "cached_name",
                row.row.cachedName?.trim()?.takeIf { it.isNotEmpty() }
                    ?.let { CallSyncPolicy.clampUtf16(it, CallSyncPolicy.MAX_CACHED_NAME_LENGTH) }
                    ?: JSONObject.NULL,
            )
        row.timing?.let { timing ->
            item.put("started_at_ms", timing.startedAtMs)
            item.put("ended_at_ms", timing.endedAtMs)
            timing.connectedAtMs?.let { item.put("connected_at_ms", it) }
            item.put("timing_source", timing.source)
        }
        var candidate: FilesystemScanner.RecordingCandidate? = null
        val recording = match?.first
        if (recording != null && recording.sizeBytes in 1L..CallSyncPolicy.MAX_RECORDING_BYTES) {
            // MediaStore's DURATION is legitimately null while (or if ever) its extractor runs.
            // For disclosure tenants that null used to be treated as "too short" — permanently
            // blocking a valid long recording with a reason nothing ever revisited. Measure it
            // directly instead (media-read is enough for the contentUri form).
            val measuredDurationMs = recording.durationMs
                ?: if (config.disclosureRequired) {
                    FilesystemScanner.probeDurationMs(applicationContext, recording)
                } else {
                    null
                }
            val durationMs = measuredDurationMs?.coerceIn(0L, CallSyncPolicy.MAX_RECORDING_DURATION_MS)
            val disclosureTooShort = config.disclosureRequired &&
                durationMs != null && durationMs < 3_000L
            val disclosureDurationUnknown = config.disclosureRequired && durationMs == null
            if (disclosureTooShort) {
                item.put("recording_blocked_reason", "disclosure_too_short")
            } else if (disclosureDurationUnknown) {
                // Deliberately NO blocked_reason and NO recording object: shipping a reason froze
                // the state forever. Withholding keeps the event re-sendable — every later
                // capture re-probes, and the first successful measurement changes the payload
                // hash, re-sending the event and unlocking the server's offer.
            } else if (!config.disclosureRequired || config.disclosureVersion.isNotEmpty()) {
                val recJson = JSONObject()
                    .put("file_name", CallSyncPolicy.clampUtf16(recording.fileName, CallSyncPolicy.MAX_FILE_NAME_LENGTH))
                    .put("timestamp_ms", recording.timestampMs.coerceAtLeast(0L))
                    .put("size_bytes", recording.sizeBytes)
                    .put("mime_type", CallSyncPolicy.clampUtf16(recording.mimeType, CallSyncPolicy.MAX_MIME_TYPE_LENGTH))
                    .put("matched_delta_ms", match.second.coerceIn(0L, CallSyncPolicy.MAX_RECORDING_MATCHED_DELTA_MS))
                durationMs?.let { recJson.put("duration_ms", it) }
                if (config.disclosureVersion.isNotEmpty()) {
                    recJson.put("disclosure_preamble_version", config.disclosureVersion)
                    recJson.put("disclosure_accepted_at", disclosure.acceptedAtIso)
                    recJson.put("disclosure_language", config.disclosureLanguage)
                }
                item.put("recording", recJson)
                candidate = recording
            }
        }
        return CallOutboxStore.CapturedEvent(
            localId = row.localId,
            legacyId = row.legacyId,
            providerId = row.row.providerId,
            dateMs = row.row.dateMs,
            payload = item,
            candidate = candidate,
            disclosure = disclosure,
        )
    }

    private data class Prepared(
        val row: CallLogScanner.CallRow,
        val exactType: String,
        val durationSeconds: Long,
        val legacyId: String,
        val localId: String,
        val timing: CallTimingReconciler.Timing? = null,
    )

    private fun isoNow(): String = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US).apply {
        timeZone = TimeZone.getTimeZone("UTC")
    }.format(Date())

    companion object {
        private const val NATIVE_PREFS = "anvatrix_call_log"
        // Recorder apps may publish a file well after the metadata row. Keep this aligned with
        // CallOutboxStore's waiting-for-file retention so every retained event remains discoverable.
        private const val OVERLAP_MS = 30L * 24 * 60 * 60 * 1000
        private const val INITIAL_WINDOW_MS = 30L * 24 * 60 * 60 * 1000
        private const val UNIQUE_NOW = "anvatrix_call_capture_now"
        private val PROCESS_MUTEX = Mutex()

        internal fun nowRequest() = OneTimeWorkRequestBuilder<CallCaptureWorker>()
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
                .addTag(CallSyncWorker.WORK_TAG)
                .build()

        fun enqueueNow(context: Context) {
            val request = nowRequest()
            WorkManager.getInstance(context).enqueueUniqueWork(
                UNIQUE_NOW,
                ExistingWorkPolicy.APPEND_OR_REPLACE,
                request,
            )
        }
    }
}
