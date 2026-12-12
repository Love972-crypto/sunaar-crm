package com.anvatrix.anvatrix_crm

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest

/** Encrypted SQLite/WAL outbox: metadata acknowledgements and recording uploads are independent. */
object CallOutboxStore {
    data class CapturedEvent(
        val localId: String,
        val legacyId: String,
        val providerId: Long,
        val dateMs: Long,
        val payload: JSONObject,
        val candidate: FilesystemScanner.RecordingCandidate?,
        val disclosure: RecordingUploader.Disclosure,
    )

    data class StoredEvent(
        val sequence: Long,
        val localId: String,
        val legacyId: String,
        val dateMs: Long,
        val payload: JSONObject,
        val candidate: FilesystemScanner.RecordingCandidate?,
        val disclosure: RecordingUploader.Disclosure,
        // Plaintext content snapshot from peek time. Acknowledgement compares these against the
        // live row so a concurrent capture (new candidate / fresher payload) is never wiped.
        val payloadHash: String,
        val candidateFingerprint: String?,
    )

    data class RecordingJob(
        val sequence: Long,
        val scope: String,
        val legacyId: String,
        val callId: String,
        val candidate: FilesystemScanner.RecordingCandidate,
        val disclosure: RecordingUploader.Disclosure,
        val attempts: Int,
        val multipart: RecordingUploader.MultipartProgress?,
    )

    private data class ExistingEvent(
        val payloadHash: String,
        val candidateFingerprint: String?,
        val metadataPending: Boolean,
    )

    private const val DATABASE = "anvatrix_call_outbox_v1.db"
    private const val VERSION = 1
    private const val EVENTS = "call_event_outbox"
    private const val RECORDINGS = "recording_jobs"
    private const val RETENTION_MS = 30L * 24 * 60 * 60 * 1000
    private val lock = Any()
    @Volatile private var helper: Database? = null
    @Volatile private var lastReadError: String? = null

    /** First durable metadata write; never removes a recording candidate attached by a prior run. */
    fun captureMetadata(context: Context, scope: String, events: List<CapturedEvent>): Boolean =
        captureInternal(context, scope, events, insertOnly = true)

    fun capture(context: Context, scope: String, events: List<CapturedEvent>): Boolean =
        captureInternal(context, scope, events, insertOnly = false)

    private fun captureInternal(
        context: Context,
        scope: String,
        events: List<CapturedEvent>,
        insertOnly: Boolean,
    ): Boolean = synchronized(lock) {
        if (events.isEmpty()) return@synchronized true
        val db = database(context)
        db.beginTransaction()
        try {
            val now = System.currentTimeMillis()
            val existing = existingEvents(db, scope)
            for (event in events) {
                upsertEvent(db, scope, event, now, insertOnly, existing[event.localId])
            }
            // Terminal jobs are dead ends; purge them after retention so their NOT EXISTS
            // reference below stops pinning the matching event rows forever.
            db.delete(
                RECORDINGS,
                "scope=? AND terminal=1 AND updated_at_ms<?",
                arrayOf(scope, (now - RETENTION_MS).toString()),
            )
            db.delete(
                EVENTS,
                "scope=? AND metadata_pending=0 AND updated_at_ms<? AND " +
                    "NOT EXISTS (SELECT 1 FROM $RECORDINGS r WHERE r.scope=$EVENTS.scope " +
                    "AND r.legacy_id=$EVENTS.legacy_id)",
                arrayOf(scope, (now - RETENTION_MS).toString()),
            )
            db.setTransactionSuccessful()
            true
        } catch (_: Exception) {
            false
        } finally {
            db.endTransaction()
        }
    }

    /**
     * Oldest-first, never destructive for readable rows. A row that fails to decode is
     * QUARANTINED (deleted + counted) instead of blocking the whole queue — the CallLog is the
     * durable source and the next capture pass re-inserts it under the current key. When EVERY
     * pending row fails (Keystore key loss) the caller sees `outbox_unreadable_reset` once and
     * triggers an immediate capture rebuild. Acknowledgement stays a separate transaction.
     */
    fun peekEvents(context: Context, scope: String, limit: Int = CallSyncPolicy.SYNC_CHUNK_SIZE): List<StoredEvent> =
        synchronized(lock) {
            val rows = ArrayList<StoredEvent>()
            val quarantine = ArrayList<Long>()
            var seen = 0
            lastReadError = null
            try {
                val db = database(context)
                db.rawQuery(
                    "SELECT seq,local_id,legacy_id,date_ms,payload_enc,candidate_enc,disclosure_enc," +
                        "payload_hash,candidate_fingerprint " +
                        "FROM $EVENTS WHERE scope=? AND metadata_pending=1 ORDER BY date_ms ASC,seq ASC LIMIT ?",
                    arrayOf(scope, limit.coerceIn(1, CallSyncPolicy.SYNC_CHUNK_SIZE).toString()),
                ).use { cursor ->
                    while (cursor.moveToNext()) {
                        seen += 1
                        try {
                            val localId = cursor.getString(1)
                            val aad = eventAad(scope, localId)
                            rows += StoredEvent(
                                sequence = cursor.getLong(0),
                                localId = localId,
                                legacyId = cursor.getString(2),
                                dateMs = cursor.getLong(3),
                                payload = JSONObject(CallSecretCrypto.decrypt(cursor.getBlob(4), "$aad:payload")),
                                candidate = cursor.getBlobOrNull(5)?.let {
                                    candidateFromJson(JSONObject(CallSecretCrypto.decrypt(it, "$aad:candidate")))
                                },
                                disclosure = disclosureFromJson(
                                    JSONObject(CallSecretCrypto.decrypt(cursor.getBlob(6), "$aad:disclosure")),
                                ),
                                payloadHash = cursor.getString(7),
                                candidateFingerprint = if (cursor.isNull(8)) null else cursor.getString(8),
                            )
                        } catch (_: Exception) {
                            quarantine += cursor.getLong(0)
                        }
                    }
                }
                if (quarantine.isNotEmpty()) {
                    db.delete(EVENTS, "seq IN (${quarantine.joinToString(",")})", null)
                    CallSyncDiagnostics.addQuarantined(context, quarantine.size)
                }
                if (CallSyncPolicy.queueReadOutcome(seen, rows.size) ==
                    CallSyncPolicy.QueueReadOutcome.RESET_REQUIRED
                ) {
                    lastReadError = "outbox_unreadable_reset"
                    return@synchronized emptyList()
                }
            } catch (_: Exception) {
                lastReadError = "event_queue_unreadable"
                return@synchronized emptyList()
            }
            rows
        }

    /**
     * Atomically checkpoints metadata and creates independent recording jobs requested by V1.
     * A recording failure can therefore never pin or replay the metadata checkpoint.
     */
    fun acknowledgeAndQueueRecordings(
        context: Context,
        scope: String,
        batch: List<StoredEvent>,
        pendingCallIds: Map<String, String>,
        acknowledgedLocalIds: Set<String> = batch.mapTo(LinkedHashSet()) { it.localId },
        pendingIdsAreLocal: Boolean = false,
    ): Boolean = synchronized(lock) {
        if (batch.isEmpty()) return@synchronized true
        val db = database(context)
        db.beginTransaction()
        try {
            val now = System.currentTimeMillis()
            val current = existingEvents(db, scope)
            for (event in batch) {
                // Compare-and-clear: capture may have attached a recording candidate (or a
                // fresher payload) after this batch was peeked. When that happened, BOTH the
                // pending-clear AND the job upsert must be skipped — queueing the stale peeked
                // candidate would upload the superseded file this same run and win the server's
                // recording slot before the fresh re-send can re-offer it. The row stays
                // pending; the server dedupes the re-send and re-offers, rebuilding the job
                // from the fresh row.
                val row = current[event.localId]
                val contentUnchanged = row != null && CallSyncPolicy.ackMayClearMetadata(
                    event.payloadHash,
                    event.candidateFingerprint,
                    row.payloadHash,
                    row.candidateFingerprint,
                )
                val callId = pendingCallIds[if (pendingIdsAreLocal) event.localId else event.legacyId]
                val candidate = event.candidate
                if (contentUnchanged && !callId.isNullOrBlank() && candidate != null) {
                    upsertRecordingJob(db, scope, event.legacyId, callId, candidate, event.disclosure, now)
                }
                if (contentUnchanged && acknowledgedLocalIds.contains(event.localId)) {
                    db.execSQL(
                        "UPDATE $EVENTS SET metadata_pending=0,updated_at_ms=? WHERE scope=? AND local_id=?",
                        arrayOf<Any>(now, scope, event.localId),
                    )
                }
            }
            db.setTransactionSuccessful()
            true
        } catch (_: Exception) {
            false
        } finally {
            db.endTransaction()
        }
    }

    fun peekRecordingJobs(
        context: Context,
        scope: String,
        nowMs: Long = System.currentTimeMillis(),
        limit: Int = CallSyncPolicy.RECORDING_JOBS_PER_RUN,
    ): List<RecordingJob> = synchronized(lock) {
        val rows = ArrayList<RecordingJob>()
        val quarantine = ArrayList<Long>()
        val quarantineLegacyIds = ArrayList<String>()
        lastReadError = null
        try {
            val db = database(context)
            // In-flight multipart uploads first (their server-side session can expire while they
            // wait, discarding every uploaded part), then NEWEST first (owner rule 22-Jul-2026):
            // today's call must never queue behind a multi-thousand-recording historical backlog —
            // fresh recordings upload next, the backlog chain-drains behind them. A failing fresh
            // job cannot starve the backlog: its retry backoff pushes next_attempt_ms into the
            // future, excluding it here.
            db.rawQuery(
                "SELECT seq,legacy_id,call_id,candidate_enc,disclosure_enc,attempts,multipart_enc " +
                "FROM $RECORDINGS WHERE scope=? AND terminal=0 AND next_attempt_ms<=? " +
                    "ORDER BY (multipart_enc IS NOT NULL) DESC,created_at_ms DESC,seq DESC LIMIT ?",
                arrayOf(
                    scope,
                    nowMs.toString(),
                    limit.coerceIn(1, CallSyncPolicy.RECORDING_JOBS_PER_RUN_TURBO).toString(),
                ),
            ).use { cursor ->
                while (cursor.moveToNext()) {
                    val legacyId = cursor.getString(1)
                    val aad = recordingAad(scope, legacyId)
                    try {
                        rows += RecordingJob(
                            sequence = cursor.getLong(0),
                            scope = scope,
                            legacyId = legacyId,
                            callId = cursor.getString(2),
                            candidate = candidateFromJson(
                                JSONObject(CallSecretCrypto.decrypt(cursor.getBlob(3), "$aad:candidate")),
                            ),
                            disclosure = disclosureFromJson(
                                JSONObject(CallSecretCrypto.decrypt(cursor.getBlob(4), "$aad:disclosure")),
                            ),
                            attempts = cursor.getInt(5),
                            multipart = cursor.getBlobOrNull(6)?.let {
                                multipartFromJson(JSONObject(CallSecretCrypto.decrypt(it, "$aad:multipart")))
                            },
                        )
                    } catch (_: Exception) {
                        // An undecodable job can never be uploaded — quarantine it so it stops
                        // blocking the queue, and count it for the diagnostics surface.
                        quarantine += cursor.getLong(0)
                        quarantineLegacyIds += legacyId
                    }
                }
            }
            if (quarantine.isNotEmpty()) {
                db.beginTransaction()
                try {
                    db.delete(RECORDINGS, "seq IN (${quarantine.joinToString(",")})", null)
                    // A job's ONLY rebuild channel is re-send → server re-offer → ack upsert, and
                    // re-send is suppressed for acked events by their unchanged plaintext hashes.
                    // Flip the owning events (plaintext key) back to pending so the next drain
                    // re-sends them, the server re-offers, and the job is recreated decryptably.
                    val marks = quarantineLegacyIds.joinToString(",") { "?" }
                    db.execSQL(
                        "UPDATE $EVENTS SET metadata_pending=1,updated_at_ms=$nowMs " +
                            "WHERE scope=? AND legacy_id IN ($marks)",
                        (listOf(scope) + quarantineLegacyIds).toTypedArray(),
                    )
                    db.setTransactionSuccessful()
                } finally {
                    db.endTransaction()
                }
                CallSyncDiagnostics.addQuarantined(context, quarantine.size)
            }
        } catch (_: Exception) {
            lastReadError = "recording_queue_unreadable"
            return@synchronized emptyList()
        }
        rows
    }

    fun saveMultipart(
        context: Context,
        job: RecordingJob,
        progress: RecordingUploader.MultipartProgress,
    ): Boolean = synchronized(lock) {
        try {
            val aad = recordingAad(job.scope, job.legacyId)
            val values = ContentValues().apply {
                put("multipart_enc", CallSecretCrypto.encrypt(multipartToJson(progress).toString(), "$aad:multipart"))
                put("updated_at_ms", System.currentTimeMillis())
            }
            database(context).update(RECORDINGS, values, "seq=?", arrayOf(job.sequence.toString())) == 1
        } catch (_: Exception) {
            false
        }
    }

    fun recordingComplete(context: Context, sequence: Long): Boolean = synchronized(lock) {
        try {
            database(context).delete(RECORDINGS, "seq=?", arrayOf(sequence.toString())) == 1
        } catch (_: Exception) {
            false
        }
    }

    fun recordingRetry(
        context: Context,
        sequence: Long,
        reason: String,
        delayMs: Long,
        resetMultipart: Boolean = false,
    ): Boolean = synchronized(lock) {
        try {
            val values = ContentValues().apply {
                put("attempts", "attempts + 1")
                put("next_attempt_ms", System.currentTimeMillis() + delayMs.coerceIn(5_000L, 24L * 60 * 60 * 1000))
                put("last_error", reason.take(48))
                put("updated_at_ms", System.currentTimeMillis())
                if (resetMultipart) putNull("multipart_enc")
            }
            // ContentValues cannot express attempts+1, so update the counter atomically first.
            val db = database(context)
            db.execSQL("UPDATE $RECORDINGS SET attempts=attempts+1 WHERE seq=?", arrayOf<Any>(sequence))
            values.remove("attempts")
            db.update(RECORDINGS, values, "seq=?", arrayOf(sequence.toString())) == 1
        } catch (_: Exception) {
            false
        }
    }

    /** Policy deferral is not an upload failure and therefore must not consume retry attempts. */
    fun recordingDefer(
        context: Context,
        sequence: Long,
        reason: String,
        delayMs: Long,
    ): Boolean = synchronized(lock) {
        try {
            val now = System.currentTimeMillis()
            val values = ContentValues().apply {
                put("next_attempt_ms", now + delayMs.coerceIn(5_000L, 24L * 60 * 60 * 1000))
                put("last_error", reason.take(48))
                put("updated_at_ms", now)
            }
            database(context).update(RECORDINGS, values, "seq=?", arrayOf(sequence.toString())) == 1
        } catch (_: Exception) {
            false
        }
    }

    fun recordingTerminal(context: Context, sequence: Long, reason: String): Boolean = synchronized(lock) {
        try {
            val db = database(context)
            db.execSQL(
                "UPDATE $RECORDINGS SET terminal=1,last_error=?,updated_at_ms=? WHERE seq=?",
                arrayOf<Any>(reason.take(48), System.currentTimeMillis(), sequence),
            )
            true
        } catch (_: Exception) {
            false
        }
    }

    /**
     * Server re-offer channel (audit 21-Aug-2026). wanted_recordings names device_call_ids
     * whose promised audio never became 'active' server-side — this device may have lost the
     * job (quarantine, app-data clear) or been dark past the cleanup sweeper's reap. For each
     * id whose outbox event still holds a decodable candidate, rebuild the upload job; for an
     * event without a usable candidate, flip metadata_pending back on so the next drain
     * re-sends it and the normal offer path rebuilds the pair. Ids with ANY existing job row
     * are skipped: a live job keeps its own pacing, and a terminal one is a deliberate
     * decision the flagRecordingLost re-send is already reporting. Ids with no event row are
     * ignored — their outbox history is gone and the CallLog rescan is the only recovery.
     * Returns the number of jobs rebuilt or events re-queued.
     */
    fun requeueWantedRecordings(
        context: Context,
        scope: String,
        wanted: Map<String, String>,
    ): Int = synchronized(lock) {
        if (wanted.isEmpty()) return@synchronized 0
        var actioned = 0
        try {
            val db = database(context)
            db.beginTransaction()
            try {
                val now = System.currentTimeMillis()
                for ((legacyId, callId) in wanted) {
                    if (legacyId.isBlank() || callId.isBlank()) continue
                    val hasJob = db.rawQuery(
                        "SELECT 1 FROM $RECORDINGS WHERE scope=? AND legacy_id=? LIMIT 1",
                        arrayOf(scope, legacyId),
                    ).use { it.moveToFirst() }
                    if (hasJob) continue
                    db.rawQuery(
                        "SELECT local_id,candidate_enc,disclosure_enc FROM $EVENTS " +
                            "WHERE scope=? AND legacy_id=? LIMIT 1",
                        arrayOf(scope, legacyId),
                    ).use { cursor ->
                        if (!cursor.moveToNext()) return@use
                        val localId = cursor.getString(0)
                        val aad = eventAad(scope, localId)
                        val candidate = try {
                            cursor.getBlobOrNull(1)?.let {
                                candidateFromJson(
                                    JSONObject(CallSecretCrypto.decrypt(it, "$aad:candidate")),
                                )
                            }
                        } catch (_: Exception) {
                            null
                        }
                        val disclosure = try {
                            disclosureFromJson(
                                JSONObject(CallSecretCrypto.decrypt(cursor.getBlob(2), "$aad:disclosure")),
                            )
                        } catch (_: Exception) {
                            null
                        }
                        if (candidate != null && disclosure != null) {
                            upsertRecordingJob(db, scope, legacyId, callId, candidate, disclosure, now)
                        } else {
                            db.execSQL(
                                "UPDATE $EVENTS SET metadata_pending=1,updated_at_ms=? " +
                                    "WHERE scope=? AND legacy_id=?",
                                arrayOf<Any>(now, scope, legacyId),
                            )
                        }
                        actioned += 1
                    }
                }
                db.setTransactionSuccessful()
            } finally {
                db.endTransaction()
            }
        } catch (_: Exception) {
            return@synchronized actioned
        }
        actioned
    }

    /**
     * Terminal loss escalation (audit 21-Aug-2026): stamps recording_blocked_reason=
     * 'source_file_missing' into the owning event's payload and re-queues it, so the next
     * /sync records the explicit miss server-side (recording_missing_reason) and
     * wanted_recordings stops re-offering the call. The candidate is cleared — a file proven
     * gone must never be re-attached by fingerprint comparisons.
     */
    fun flagRecordingLost(context: Context, scope: String, legacyId: String): Boolean = synchronized(lock) {
        try {
            val db = database(context)
            var done = false
            db.beginTransaction()
            try {
                db.rawQuery(
                    "SELECT local_id,payload_enc FROM $EVENTS WHERE scope=? AND legacy_id=? LIMIT 1",
                    arrayOf(scope, legacyId),
                ).use { cursor ->
                    if (!cursor.moveToNext()) return@use
                    val localId = cursor.getString(0)
                    val aad = eventAad(scope, localId)
                    val payload = JSONObject(
                        CallSecretCrypto.decrypt(cursor.getBlob(1), "$aad:payload"),
                    )
                    payload.put("recording_blocked_reason", "source_file_missing")
                    payload.remove("recording")
                    val values = ContentValues().apply {
                        put("payload_enc", CallSecretCrypto.encrypt(payload.toString(), "$aad:payload"))
                        put("payload_hash", queuePayloadHash(payload))
                        putNull("candidate_enc")
                        putNull("candidate_fingerprint")
                        put("metadata_pending", 1)
                        put("updated_at_ms", System.currentTimeMillis())
                    }
                    db.update(EVENTS, values, "scope=? AND local_id=?", arrayOf(scope, localId))
                    done = true
                }
                db.setTransactionSuccessful()
            } finally {
                db.endTransaction()
            }
            done
        } catch (_: Exception) {
            false
        }
    }

    fun pendingEventCount(context: Context, scope: String): Int = count(context, EVENTS, scope, "metadata_pending=1")
    fun pendingRecordingCount(context: Context, scope: String): Int = count(context, RECORDINGS, scope, "terminal=0")
    fun oldestPendingEventMs(context: Context, scope: String): Long? =
        oldest(context, EVENTS, scope, "date_ms", "metadata_pending=1")
    fun oldestPendingRecordingMs(context: Context, scope: String): Long? =
        oldest(context, RECORDINGS, scope, "created_at_ms", "terminal=0")

    fun takeReadError(): String? = synchronized(lock) {
        val value = lastReadError
        lastReadError = null
        value
    }

    fun clearAll(context: Context) = synchronized(lock) {
        try {
            database(context).delete(EVENTS, null, null)
            database(context).delete(RECORDINGS, null, null)
        } catch (_: Exception) {}
    }

    private fun upsertEvent(
        db: SQLiteDatabase,
        scope: String,
        event: CapturedEvent,
        now: Long,
        insertOnly: Boolean = false,
        prior: ExistingEvent? = null,
    ) {
        val aad = eventAad(scope, event.localId)
        val payloadText = event.payload.toString()
        val candidateJson = event.candidate?.let(::candidateToJson)
        val candidateFingerprint = candidateJson?.toString()?.let(::sha256)
        val payloadHash = queuePayloadHash(event.payload)
        if (insertOnly && prior != null) return
        val shouldQueue = prior == null || prior.payloadHash != payloadHash ||
            (candidateFingerprint != null && candidateFingerprint != prior.candidateFingerprint) ||
            prior.metadataPending
        val values = ContentValues().apply {
            put("scope", scope)
            put("local_id", event.localId)
            put("legacy_id", event.legacyId)
            put("provider_id", event.providerId)
            put("date_ms", event.dateMs)
            put("payload_enc", CallSecretCrypto.encrypt(payloadText, "$aad:payload"))
            put("payload_hash", payloadHash)
            if (candidateJson == null) putNull("candidate_enc") else {
                put("candidate_enc", CallSecretCrypto.encrypt(candidateJson.toString(), "$aad:candidate"))
            }
            if (candidateFingerprint == null) putNull("candidate_fingerprint") else put("candidate_fingerprint", candidateFingerprint)
            put(
                "disclosure_enc",
                CallSecretCrypto.encrypt(disclosureToJson(event.disclosure).toString(), "$aad:disclosure"),
            )
            put("metadata_pending", if (shouldQueue) 1 else 0)
            put("updated_at_ms", now)
        }
        if (prior == null) {
            values.put("created_at_ms", now)
            db.insertOrThrow(EVENTS, null, values)
        } else {
            db.update(EVENTS, values, "scope=? AND local_id=?", arrayOf(scope, event.localId))
        }
    }

    private fun existingEvents(db: SQLiteDatabase, scope: String): Map<String, ExistingEvent> {
        val rows = HashMap<String, ExistingEvent>()
        db.rawQuery(
            "SELECT local_id,payload_hash,candidate_fingerprint,metadata_pending FROM $EVENTS WHERE scope=?",
            arrayOf(scope),
        ).use { cursor ->
            while (cursor.moveToNext()) {
                rows[cursor.getString(0)] = ExistingEvent(
                    payloadHash = cursor.getString(1),
                    candidateFingerprint = if (cursor.isNull(2)) null else cursor.getString(2),
                    metadataPending = cursor.getInt(3) == 1,
                )
            }
        }
        return rows
    }

    private fun upsertRecordingJob(
        db: SQLiteDatabase,
        scope: String,
        legacyId: String,
        callId: String,
        candidate: FilesystemScanner.RecordingCandidate,
        disclosure: RecordingUploader.Disclosure,
        now: Long,
    ) {
        val aad = recordingAad(scope, legacyId)
        val values = ContentValues().apply {
            put("scope", scope)
            put("legacy_id", legacyId)
            put("call_id", callId)
            put("candidate_enc", CallSecretCrypto.encrypt(candidateToJson(candidate).toString(), "$aad:candidate"))
            put("disclosure_enc", CallSecretCrypto.encrypt(disclosureToJson(disclosure).toString(), "$aad:disclosure"))
            put("next_attempt_ms", 0L)
            put("terminal", 0)
            put("attempts", 0)
            putNull("multipart_enc")
            put("updated_at_ms", now)
        }
        val changed = db.update(RECORDINGS, values, "scope=? AND legacy_id=?", arrayOf(scope, legacyId))
        if (changed == 0) {
            values.put("created_at_ms", now)
            db.insertOrThrow(RECORDINGS, null, values)
        }
    }

    private fun count(context: Context, table: String, scope: String, extra: String): Int = synchronized(lock) {
        try {
            database(context).rawQuery(
                "SELECT COUNT(*) FROM $table WHERE scope=? AND $extra",
                arrayOf(scope),
            ).use { if (it.moveToFirst()) it.getInt(0) else 0 }
        } catch (_: Exception) {
            0
        }
    }

    private fun oldest(
        context: Context,
        table: String,
        scope: String,
        column: String,
        extra: String,
    ): Long? = synchronized(lock) {
        try {
            database(context).rawQuery(
                "SELECT MIN($column) FROM $table WHERE scope=? AND $extra",
                arrayOf(scope),
            ).use { cursor ->
                if (cursor.moveToFirst() && !cursor.isNull(0)) cursor.getLong(0).takeIf { it > 0L } else null
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun database(context: Context): SQLiteDatabase {
        var value = helper
        if (value == null) {
            synchronized(this) {
                value = helper
                if (value == null) {
                    value = Database(context.applicationContext).also {
                        it.setWriteAheadLoggingEnabled(true)
                        helper = it
                    }
                }
            }
        }
        return value!!.writableDatabase
    }

    private class Database(context: Context) : SQLiteOpenHelper(context, DATABASE, null, VERSION) {
        override fun onCreate(db: SQLiteDatabase) {
            db.execSQL(
                "CREATE TABLE $EVENTS(" +
                    "seq INTEGER PRIMARY KEY AUTOINCREMENT,scope TEXT NOT NULL,local_id TEXT NOT NULL," +
                    "legacy_id TEXT NOT NULL,provider_id INTEGER NOT NULL,date_ms INTEGER NOT NULL," +
                    "payload_enc BLOB NOT NULL,payload_hash TEXT NOT NULL,candidate_enc BLOB," +
                    "candidate_fingerprint TEXT,disclosure_enc BLOB NOT NULL,metadata_pending INTEGER NOT NULL," +
                    "created_at_ms INTEGER NOT NULL,updated_at_ms INTEGER NOT NULL,UNIQUE(scope,local_id))",
            )
            db.execSQL("CREATE INDEX call_event_pending_idx ON $EVENTS(scope,metadata_pending,date_ms,seq)")
            db.execSQL(
                "CREATE TABLE $RECORDINGS(" +
                    "seq INTEGER PRIMARY KEY AUTOINCREMENT,scope TEXT NOT NULL,legacy_id TEXT NOT NULL," +
                    "call_id TEXT NOT NULL,candidate_enc BLOB NOT NULL,disclosure_enc BLOB NOT NULL," +
                    "attempts INTEGER NOT NULL DEFAULT 0,next_attempt_ms INTEGER NOT NULL DEFAULT 0," +
                    "multipart_enc BLOB,last_error TEXT,terminal INTEGER NOT NULL DEFAULT 0," +
                    "created_at_ms INTEGER NOT NULL,updated_at_ms INTEGER NOT NULL,UNIQUE(scope,legacy_id))",
            )
            db.execSQL("CREATE INDEX recording_job_due_idx ON $RECORDINGS(scope,terminal,next_attempt_ms,created_at_ms)")
        }

        override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) = Unit
    }

    private fun android.database.Cursor.getBlobOrNull(index: Int): ByteArray? =
        if (isNull(index)) null else getBlob(index)

    private fun eventAad(scope: String, localId: String) = "call:$scope:event:$localId"
    private fun recordingAad(scope: String, legacyId: String) = "call:$scope:recording:$legacyId"

    private fun candidateToJson(value: FilesystemScanner.RecordingCandidate) = JSONObject()
        .put("path", value.path).put("fileName", value.fileName).put("sourceRoot", value.sourceRoot)
        .put("timestampMs", value.timestampMs).put("fromFilenameTime", value.fromFilenameTime)
        .put("counterpartNumber", value.counterpartNumber ?: JSONObject.NULL)
        .put("durationMs", value.durationMs ?: JSONObject.NULL).put("sizeBytes", value.sizeBytes)
        .put("mimeType", value.mimeType).put("modifiedAtMs", value.modifiedAtMs)
        .put("timeOnlyMatchAllowed", value.timeOnlyMatchAllowed)
        .put("contentUri", value.contentUri ?: JSONObject.NULL)

    private fun candidateFromJson(value: JSONObject) = FilesystemScanner.RecordingCandidate(
        path = value.getString("path"), fileName = value.getString("fileName"),
        sourceRoot = value.getString("sourceRoot"), timestampMs = value.getLong("timestampMs"),
        fromFilenameTime = value.optBoolean("fromFilenameTime", false),
        counterpartNumber = value.optString("counterpartNumber", "").takeIf { it.isNotEmpty() },
        durationMs = if (value.isNull("durationMs")) null else value.optLong("durationMs"),
        sizeBytes = value.getLong("sizeBytes"), mimeType = value.getString("mimeType"),
        modifiedAtMs = value.optLong("modifiedAtMs", value.getLong("timestampMs")),
        timeOnlyMatchAllowed = value.optBoolean("timeOnlyMatchAllowed", true),
        contentUri = value.optString("contentUri", "").takeIf { it.isNotEmpty() },
    )

    private fun disclosureToJson(value: RecordingUploader.Disclosure) = JSONObject()
        .put("preambleVersion", value.preambleVersion).put("language", value.language)
        .put("acceptedAtIso", value.acceptedAtIso)

    private fun disclosureFromJson(value: JSONObject) = RecordingUploader.Disclosure(
        value.optString("preambleVersion", ""), value.optString("language", "en"),
        value.optString("acceptedAtIso", ""),
    )

    private fun multipartToJson(value: RecordingUploader.MultipartProgress) = JSONObject()
        .put("partSize", value.partSizeBytes).put("partCount", value.partCount)
        .put("parts", JSONArray().also { out ->
            value.completedParts.toSortedMap().forEach { (number, etag) ->
                out.put(JSONObject().put("partNumber", number).put("etag", etag))
            }
        })

    private fun multipartFromJson(value: JSONObject): RecordingUploader.MultipartProgress {
        val parts = LinkedHashMap<Int, String>()
        val array = value.optJSONArray("parts") ?: JSONArray()
        for (i in 0 until array.length()) {
            val item = array.optJSONObject(i) ?: continue
            val number = item.optInt("partNumber", 0)
            val etag = item.optString("etag", "")
            if (number > 0 && etag.isNotEmpty()) parts[number] = etag
        }
        return RecordingUploader.MultipartProgress(value.getLong("partSize"), value.getInt("partCount"), parts)
    }

    private fun sha256(value: String): String = MessageDigest.getInstance("SHA-256")
        .digest(value.toByteArray(Charsets.UTF_8)).joinToString("") { "%02x".format(it) }

    internal fun payloadHashForTest(fields: Map<String, Any?>): String {
        val canonical = fields.entries
            .filter { it.key != "disclosure_accepted_at" }
            .sortedBy { it.key }
            .joinToString("|") { "${it.key}=${it.value}" }
        return sha256(canonical)
    }

    /** Capture-time proof timestamps are intentionally volatile and must not requeue the same file. */
    private fun queuePayloadHash(payload: JSONObject): String {
        val stable = JSONObject(payload.toString())
        stable.optJSONObject("recording")?.remove("disclosure_accepted_at")
        return sha256(stable.toString())
    }
}
