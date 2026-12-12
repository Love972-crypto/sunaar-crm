package com.anvatrix.anvatrix_crm

import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import android.os.SystemClock
import android.util.Log
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import org.json.JSONArray
import org.json.JSONObject

/**
 * Session-isolated durable queue for movement fixes.
 *
 * Queue ordering and monotonic device IDs live in SQLite/WAL transactions, which remains bounded and
 * fast for a full offline day at the five-second production cadence. Credentials, purpose text, and
 * every point payload are independently AES-GCM encrypted with an Android-Keystore key; only queue
 * metadata is clear. A one-time best-effort importer moves the previous encrypted-preferences queue
 * before this store is used.
 */
object MovementPointStore {
    data class SessionConfig(
        val sessionId: String,
        val baseUrl: String,
        val token: String,
        val intervalMs: Long,
        val batchMax: Int,
        val purpose: String,
        val active: Boolean,
        val uploadPaused: Boolean = false,
        val pauseReason: String? = null,
    )

    data class AppendResult(
        val appended: Boolean,
        val queueBecameNonEmpty: Boolean = false,
        val failure: AppendFailure? = null,
        val highWaterReached: Boolean = false,
        val hardLimitReached: Boolean = false,
        val sessionQueueCount: Long = 0L,
        val totalQueueCount: Long = 0L,
        val totalQueueBytes: Long = 0L,
    )

    enum class AppendFailure { SESSION_NOT_ACTIVE, HARD_LIMIT, STORAGE_ERROR }

    data class QueueStats(
        val sessionCount: Long,
        val sessionBytes: Long,
        val oldestPendingAtMs: Long?,
        val totalCount: Long,
        val totalBytes: Long,
    )

    /** Exact local boundary captured before logout can clear or revoke authentication. */
    data class LogoutFreeze(
        val eligibleThroughPointId: Long,
        val wasActive: Boolean,
        val wasUploadPaused: Boolean,
        val previousPauseReason: String?,
        val rowPresent: Boolean,
        val freezeUpdatedAtMs: Long,
    )

    data class PendingDrainStats(
        val eligiblePointCount: Long,
        val ineligiblePointCount: Long,
    )

    /** Exact-session, payload-free state used only after an encrypted marker has been verified. */
    data class PendingDrainState(
        val rowPresent: Boolean,
        val collectorActive: Boolean,
        val uploadPaused: Boolean,
        val pauseReason: String?,
        val stats: PendingDrainStats,
    )

    data class StoredPoint(
        val sequence: Long,
        val json: JSONObject,
    )

    data class StoredBatch(
        val points: List<StoredPoint>,
        val firstSequence: Long,
        val lastSequence: Long,
    )

    private const val TAG = "MovementPointStore"
    internal const val COMPLETION_PENDING_REASON = "completion_pending"
    private const val DATABASE = "anvatrix_movement_queue_v2.db"
    private const val DATABASE_VERSION = 3
    private const val TABLE_SESSIONS = "movement_sessions"
    private const val TABLE_POINTS = "movement_points"
    private const val TABLE_META = "movement_meta"
    private const val META_LEGACY_MIGRATED = "legacy_preferences_migrated"

    // V1 encrypted-preferences keys retained only for the one-time importer.
    private const val LEGACY_FILE = "anvatrix_movement_queue"
    private const val LEGACY_ACTIVE_SESSION = "active_session"
    private const val LEGACY_SESSION_INDEX = "session_index"
    private const val LEGACY_CONFIG_PREFIX = "config:"
    private const val LEGACY_HEAD_PREFIX = "head:"
    private const val LEGACY_TAIL_PREFIX = "tail:"
    private const val LEGACY_DEVICE_ID_PREFIX = "device_id:"
    private const val LEGACY_POINT_PREFIX = "point:"
    private const val LEGACY_RETRY_DELAY_MS = 60_000L

    private val lock = Any()
    private val migrationLock = Any()
    @Volatile private var helper: QueueDatabase? = null
    @Volatile private var migrationChecked = false
    @Volatile private var migrationRetryAtElapsedMs = 0L

    /** Activates one collector session without touching any older session's drain queue. */
    fun activate(context: Context, config: SessionConfig): Boolean = synchronized(lock) {
        try {
            val db = database(context)
            val now = System.currentTimeMillis()
            val values = encryptedConfigValues(config.copy(active = true, uploadPaused = false), now)
            db.beginTransaction()
            try {
                db.execSQL(
                    "UPDATE $TABLE_SESSIONS SET active=0, updated_at_ms=? WHERE active=1 AND session_id<>?",
                    arrayOf<Any>(now, config.sessionId),
                )
                if (sessionExists(db, config.sessionId)) {
                    db.update(TABLE_SESSIONS, values, "session_id=?", arrayOf(config.sessionId))
                } else {
                    values.put("session_id", config.sessionId)
                    values.put("last_device_point_id", 0L)
                    values.put("created_at_ms", now)
                    db.insertOrThrow(TABLE_SESSIONS, null, values)
                }
                db.setTransactionSuccessful()
                true
            } finally {
                db.endTransaction()
            }
        } catch (e: Exception) {
            Log.e(TAG, "could not activate movement queue session", e)
            false
        }
    }

    /**
     * Appends one fix and advances the persisted device ID in the same WAL transaction. Inactive or
     * permanently-paused sessions reject the callback, closing the post-stop and late-callback race.
     */
    fun appendPoint(context: Context, sessionId: String, point: JSONObject): AppendResult =
        synchronized(lock) {
            var db: SQLiteDatabase? = null
            try {
                db = database(context)
                db.beginTransaction()
                val row = db.rawQuery(
                    "SELECT last_device_point_id, queue_count FROM $TABLE_SESSIONS " +
                        "WHERE session_id=? AND active=1 AND upload_paused=0",
                    arrayOf(sessionId),
                ).use { cursor ->
                    if (!cursor.moveToFirst()) null else SessionAppendRow(
                        lastDevicePointId = cursor.getLong(0),
                        queueCount = cursor.getLong(1),
                    )
                } ?: return@synchronized AppendResult(
                    appended = false,
                    failure = AppendFailure.SESSION_NOT_ACTIVE,
                )

                val now = System.currentTimeMillis()
                val wasEmpty = row.queueCount == 0L
                val devicePointId = nextDevicePointId(row.lastDevicePointId, now)
                point.put("device_point_id", devicePointId)
                val encryptedPayload = MovementQueueCrypto.encrypt(
                    point.toString(),
                    pointAad(sessionId, devicePointId),
                )
                val total = totalQueueMetrics(db)
                val capacity = MovementQueueCapacityPolicy.classify(
                    currentRows = total.first,
                    currentBytes = total.second,
                    incomingBytes = encryptedPayload.size.toLong(),
                )
                val wasAlreadyHighWater = MovementQueueCapacityPolicy.levelForStored(
                    total.first,
                    total.second,
                ) != MovementQueueCapacityPolicy.Level.NORMAL
                if (MovementQueueCapacityPolicy.wouldExceed(
                        currentRows = total.first,
                        currentBytes = total.second,
                        incomingBytes = encryptedPayload.size.toLong(),
                    )
                ) {
                    // Preserve every row already accepted. Collection is halted while the unpaused
                    // queue remains eligible for an urgent drain; the service surfaces the loss of
                    // this new fix immediately instead of silently deleting or ignoring data.
                    db.execSQL(
                        "UPDATE $TABLE_SESSIONS SET active=0, upload_paused=0, " +
                            "pause_reason='local_storage_full', updated_at_ms=? WHERE session_id=?",
                        arrayOf<Any>(now, sessionId),
                    )
                    db.setTransactionSuccessful()
                    return@synchronized AppendResult(
                        appended = false,
                        failure = AppendFailure.HARD_LIMIT,
                        sessionQueueCount = row.queueCount,
                        totalQueueCount = total.first,
                        totalQueueBytes = total.second,
                    )
                }
                val values = ContentValues().apply {
                    put("session_id", sessionId)
                    put("device_point_id", devicePointId)
                    put("payload_enc", encryptedPayload)
                    put("created_at_ms", now)
                }
                db.insertOrThrow(TABLE_POINTS, null, values)
                db.execSQL(
                    "UPDATE $TABLE_SESSIONS SET last_device_point_id=?, " +
                        "queue_count=queue_count+1, queue_bytes=queue_bytes+?, " +
                        "oldest_pending_at_ms=CASE WHEN queue_count=0 THEN ? " +
                        "ELSE oldest_pending_at_ms END, updated_at_ms=? WHERE session_id=?",
                    arrayOf<Any>(devicePointId, encryptedPayload.size, now, now, sessionId),
                )
                if (capacity == MovementQueueCapacityPolicy.Level.HARD_LIMIT) {
                    db.execSQL(
                        "UPDATE $TABLE_SESSIONS SET active=0, upload_paused=0, " +
                            "pause_reason='local_storage_full', updated_at_ms=? WHERE session_id=?",
                        arrayOf<Any>(now, sessionId),
                    )
                }
                db.setTransactionSuccessful()
                AppendResult(
                    appended = true,
                    queueBecameNonEmpty = wasEmpty,
                    highWaterReached = capacity == MovementQueueCapacityPolicy.Level.HIGH_WATER &&
                        !wasAlreadyHighWater,
                    hardLimitReached = capacity == MovementQueueCapacityPolicy.Level.HARD_LIMIT,
                    sessionQueueCount = row.queueCount + 1L,
                    totalQueueCount = total.first + 1L,
                    totalQueueBytes = total.second + encryptedPayload.size.toLong(),
                )
            } catch (e: Exception) {
                Log.e(TAG, "could not durably append movement point", e)
                AppendResult(false, failure = AppendFailure.STORAGE_ERROR)
            } finally {
                try {
                    if (db?.inTransaction() == true) db.endTransaction()
                } catch (_: Exception) {}
            }
        }

    /** Reads, but never removes, up to [limit] encrypted points for exactly one session. */
    fun peekBatch(context: Context, sessionId: String, limit: Int): StoredBatch? =
        synchronized(lock) {
            try {
                val db = database(context)
                if (isUploadPaused(db, sessionId)) return@synchronized null
                val encrypted = ArrayList<EncryptedPoint>()
                db.rawQuery(
                    "SELECT seq, device_point_id, payload_enc FROM $TABLE_POINTS " +
                        "WHERE session_id=? ORDER BY seq ASC LIMIT ?",
                    arrayOf(sessionId, limit.coerceIn(1, MovementUploadPolicy.MAX_BATCH).toString()),
                ).use { cursor ->
                    while (cursor.moveToNext()) {
                        encrypted.add(
                            EncryptedPoint(
                                sequence = cursor.getLong(0),
                                devicePointId = cursor.getLong(1),
                                payload = cursor.getBlob(2),
                            ),
                        )
                    }
                }
                if (encrypted.isEmpty()) return@synchronized null

                val points = try {
                    encrypted.map { stored ->
                        StoredPoint(
                            stored.sequence,
                            JSONObject(
                                MovementQueueCrypto.decrypt(
                                    stored.payload,
                                    pointAad(sessionId, stored.devicePointId),
                                ),
                            ),
                        )
                    }
                } catch (e: Exception) {
                    // Never delete a payload that cannot be authenticated/decrypted. Pause the exact
                    // session for explicit reconnect/diagnosis instead of looping or losing data.
                    pauseSessionInternal(db, sessionId, "encrypted_point_unreadable")
                    Log.e(TAG, "paused movement queue after encrypted point read failed", e)
                    return@synchronized null
                }
                StoredBatch(points, points.first().sequence, points.last().sequence)
            } catch (e: Exception) {
                Log.e(TAG, "could not read movement queue", e)
                null
            }
        }

    /** Removes an acknowledged prefix only after a validated server response. */
    fun removeThrough(context: Context, sessionId: String, sequenceInclusive: Long): Boolean =
        synchronized(lock) {
            var db: SQLiteDatabase? = null
            try {
                db = database(context)
                db.beginTransaction()
                val removed = db.rawQuery(
                    "SELECT count(*), COALESCE(sum(length(payload_enc)),0) FROM $TABLE_POINTS " +
                        "WHERE session_id=? AND seq<=?",
                    arrayOf(sessionId, sequenceInclusive.toString()),
                ).use { cursor ->
                    if (cursor.moveToFirst()) Pair(cursor.getLong(0), cursor.getLong(1))
                    else Pair(0L, 0L)
                }
                db.delete(
                    TABLE_POINTS,
                    "session_id=? AND seq<=?",
                    arrayOf(sessionId, sequenceInclusive.toString()),
                )
                val oldest = db.rawQuery(
                    "SELECT created_at_ms FROM $TABLE_POINTS WHERE session_id=? " +
                        "ORDER BY seq ASC LIMIT 1",
                    arrayOf(sessionId),
                ).use { cursor -> if (cursor.moveToFirst()) cursor.getLong(0) else null }
                val values = ContentValues().apply {
                    put("queue_count", queueMetricAfterRemoval(
                        current = sessionQueueMetric(db, sessionId, "queue_count"),
                        removed = removed.first,
                    ))
                    put("queue_bytes", queueMetricAfterRemoval(
                        current = sessionQueueMetric(db, sessionId, "queue_bytes"),
                        removed = removed.second,
                    ))
                    if (oldest == null) putNull("oldest_pending_at_ms")
                    else put("oldest_pending_at_ms", oldest)
                    put("updated_at_ms", System.currentTimeMillis())
                }
                db.update(TABLE_SESSIONS, values, "session_id=?", arrayOf(sessionId))
                db.setTransactionSuccessful()
                true
            } catch (e: Exception) {
                Log.e(TAG, "could not advance movement queue head", e)
                false
            } finally {
                try {
                    if (db?.inTransaction() == true) db.endTransaction()
                } catch (_: Exception) {}
            }
        }

    /** Marks a collector stopped while preserving credentials and its final-drain queue. */
    fun markInactive(context: Context, sessionId: String): Boolean = synchronized(lock) {
        try {
            val values = ContentValues().apply {
                put("active", 0)
                put("updated_at_ms", System.currentTimeMillis())
            }
            database(context).update(TABLE_SESSIONS, values, "session_id=?", arrayOf(sessionId)) >= 0
        } catch (e: Exception) {
            Log.e(TAG, "could not mark movement session inactive", e)
            false
        }
    }

    /** Halts collection for an actionable local condition while keeping accepted rows drainable. */
    fun haltCollection(context: Context, sessionId: String, reason: String): Boolean = synchronized(lock) {
        try {
            val values = ContentValues().apply {
                put("active", 0)
                put("upload_paused", 0)
                put("pause_reason", reason.take(160))
                put("updated_at_ms", System.currentTimeMillis())
            }
            database(context).update(TABLE_SESSIONS, values, "session_id=?", arrayOf(sessionId)) == 1
        } catch (e: Exception) {
            Log.e(TAG, "could not halt movement collection", e)
            false
        }
    }

    /** A deterministic 4xx/authenticated-envelope failure pauses collection and upload without loss. */
    fun pauseSession(context: Context, sessionId: String, reason: String): Boolean = synchronized(lock) {
        try {
            pauseSessionInternal(database(context), sessionId, reason)
            true
        } catch (e: Exception) {
            Log.e(TAG, "could not pause movement session", e)
            false
        }
    }

    fun readConfig(context: Context, sessionId: String): SessionConfig? = synchronized(lock) {
        try {
            readConfig(database(context), sessionId)
        } catch (e: Exception) {
            Log.e(TAG, "could not read movement session config", e)
            null
        }
    }

    fun readActiveConfig(context: Context): SessionConfig? = synchronized(lock) {
        try {
            val db = database(context)
            val id = db.rawQuery(
                "SELECT session_id FROM $TABLE_SESSIONS WHERE active=1 AND upload_paused=0 " +
                    "ORDER BY updated_at_ms DESC LIMIT 1",
                null,
            ).use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
            id?.let { readConfig(db, it) }
        } catch (e: Exception) {
            Log.e(TAG, "could not restore active movement session", e)
            null
        }
    }

    fun activeSessionId(context: Context): String? = synchronized(lock) {
        try {
            database(context).rawQuery(
                "SELECT session_id FROM $TABLE_SESSIONS WHERE active=1 AND upload_paused=0 " +
                    "ORDER BY updated_at_ms DESC LIMIT 1",
                null,
            ).use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
        } catch (_: Exception) {
            null
        }
    }

    fun isSessionActive(context: Context, sessionId: String): Boolean = synchronized(lock) {
        try {
            database(context).rawQuery(
                "SELECT 1 FROM $TABLE_SESSIONS WHERE session_id=? AND active=1 AND upload_paused=0",
                arrayOf(sessionId),
            ).use(Cursor::moveToFirst)
        } catch (_: Exception) {
            false
        }
    }

    fun isUploadPaused(context: Context, sessionId: String): Boolean = synchronized(lock) {
        try {
            isUploadPaused(database(context), sessionId)
        } catch (_: Exception) {
            true
        }
    }

    /** Clear-text diagnostic code only; credentials and location payloads remain encrypted. */
    fun pausedReason(context: Context, sessionId: String): String? = synchronized(lock) {
        try {
            database(context).rawQuery(
                "SELECT pause_reason FROM $TABLE_SESSIONS WHERE session_id=? " +
                    "AND pause_reason IS NOT NULL",
                arrayOf(sessionId),
            ).use { cursor ->
                if (!cursor.moveToFirst() || cursor.isNull(0)) null else cursor.getString(0)
            }
        } catch (_: Exception) {
            null
        }
    }

    /** Only unpaused queues are re-seeded after process/service recreation. */
    fun pendingSessionIds(context: Context): List<String> = synchronized(lock) {
        try {
            val ids = ArrayList<String>()
            database(context).rawQuery(
                "SELECT s.session_id FROM $TABLE_SESSIONS s " +
                    "WHERE s.upload_paused=0 AND EXISTS " +
                    "(SELECT 1 FROM $TABLE_POINTS p WHERE p.session_id=s.session_id)",
                null,
            ).use { cursor -> while (cursor.moveToNext()) ids.add(cursor.getString(0)) }
            ids
        } catch (_: Exception) {
            emptyList()
        }
    }

    fun queuedCount(context: Context, sessionId: String): Long = synchronized(lock) {
        try {
            queueCount(database(context), sessionId)
        } catch (_: Exception) {
            0L
        }
    }

    /** Bounded metadata only; no point payload is decrypted or exposed. */
    fun queueStats(context: Context, sessionId: String): QueueStats = synchronized(lock) {
        try {
            val db = database(context)
            val session = db.rawQuery(
                "SELECT queue_count, queue_bytes, oldest_pending_at_ms FROM $TABLE_SESSIONS " +
                    "WHERE session_id=?",
                arrayOf(sessionId),
            ).use { cursor ->
                if (!cursor.moveToFirst()) Triple(0L, 0L, null)
                else Triple(
                    cursor.getLong(0),
                    cursor.getLong(1),
                    if (cursor.isNull(2)) null else cursor.getLong(2),
                )
            }
            val total = totalQueueMetrics(db)
            QueueStats(
                sessionCount = session.first,
                sessionBytes = session.second,
                oldestPendingAtMs = session.third,
                totalCount = total.first,
                totalBytes = total.second,
            )
        } catch (e: Exception) {
            Log.e(TAG, "could not read movement queue metrics", e)
            // A failed metadata read must never claim the queue is healthy. The control heartbeat
            // reports the hard state and the service remains fail-closed until storage recovers.
            QueueStats(
                sessionCount = MovementQueueCapacityPolicy.MAX_QUEUE_ROWS,
                sessionBytes = MovementQueueCapacityPolicy.MAX_QUEUE_BYTES,
                oldestPendingAtMs = null,
                totalCount = MovementQueueCapacityPolicy.MAX_QUEUE_ROWS,
                totalBytes = MovementQueueCapacityPolicy.MAX_QUEUE_BYTES,
            )
        }
    }

    /** High-water captured by logout so only pre-stop points remain drain-eligible. */
    fun lastAcceptedDevicePointId(context: Context, sessionId: String): Long = synchronized(lock) {
        try {
            database(context).rawQuery(
                "SELECT last_device_point_id FROM $TABLE_SESSIONS WHERE session_id=?",
                arrayOf(sessionId),
            ).use { cursor -> if (cursor.moveToFirst()) cursor.getLong(0) else 0L }
        } catch (_: Exception) {
            0L
        }
    }

    /**
     * Atomically stops new appends/uploads and captures their exact high-water boundary. The caller
     * also holds the exact-session upload gate, so after this transaction no old-token batch can
     * begin. The foreground service is detached separately; late callbacks observe `active=0`.
     */
    fun freezeForLogout(context: Context, sessionId: String): LogoutFreeze? = synchronized(lock) {
        if (sessionId.isBlank()) return@synchronized null
        var db: SQLiteDatabase? = null
        try {
            db = database(context)
            db.beginTransaction()
            data class FreezeRow(
                val active: Boolean,
                val lastDevicePointId: Long,
                val uploadPaused: Boolean,
                val pauseReason: String?,
            )
            val row = db.rawQuery(
                "SELECT active, last_device_point_id, upload_paused, pause_reason " +
                    "FROM $TABLE_SESSIONS WHERE session_id=?",
                arrayOf(sessionId),
            ).use { cursor ->
                if (!cursor.moveToFirst()) null else FreezeRow(
                    active = cursor.getInt(0) == 1,
                    lastDevicePointId = cursor.getLong(1),
                    uploadPaused = cursor.getInt(2) == 1,
                    pauseReason = if (cursor.isNull(3)) null else cursor.getString(3),
                )
            }
            val now = System.currentTimeMillis()
            if (row != null) {
                val values = ContentValues().apply {
                    put("active", 0)
                    put("upload_paused", 1)
                    put("pause_reason", row.pauseReason ?: COMPLETION_PENDING_REASON)
                    put("updated_at_ms", now)
                }
                if (db.update(TABLE_SESSIONS, values, "session_id=?", arrayOf(sessionId)) != 1) {
                    return@synchronized null
                }
            }
            db.setTransactionSuccessful()
            LogoutFreeze(
                eligibleThroughPointId = row?.lastDevicePointId?.coerceAtLeast(0L) ?: 0L,
                wasActive = row?.active == true,
                wasUploadPaused = row?.uploadPaused == true,
                previousPauseReason = row?.pauseReason,
                rowPresent = row != null,
                freezeUpdatedAtMs = now,
            )
        } catch (error: Exception) {
            Log.e(TAG, "could not freeze movement queue for logout", error)
            null
        } finally {
            try {
                if (db?.inTransaction() == true) db.endTransaction()
            } catch (_: Exception) {}
        }
    }

    /** Restores the exact pre-boundary collection/upload state only when marker persistence failed. */
    fun restoreAfterLogoutMarkerFailure(
        context: Context,
        sessionId: String,
        freeze: LogoutFreeze,
    ): Boolean = synchronized(lock) {
        if (!freeze.rowPresent) return@synchronized true
        try {
            val values = ContentValues().apply {
                put("active", if (freeze.wasActive) 1 else 0)
                put("upload_paused", if (freeze.wasUploadPaused) 1 else 0)
                if (freeze.previousPauseReason == null) putNull("pause_reason")
                else put("pause_reason", freeze.previousPauseReason)
                put("updated_at_ms", System.currentTimeMillis())
            }
            database(context).update(
                TABLE_SESSIONS,
                values,
                "session_id=? AND active=0 AND upload_paused=1 AND updated_at_ms=?",
                arrayOf(sessionId, freeze.freezeUpdatedAtMs.toString()),
            ) == 1
        } catch (error: Exception) {
            Log.e(TAG, "could not restore movement after logout-marker failure", error)
            false
        }
    }

    /**
     * Installs a freshly reconciled exact-session token without reactivating collection. Points
     * beyond the captured logout high-water are explicitly ineligible and are removed before the
     * preserved queue is unpaused and handed to WorkManager.
     */
    fun preparePendingDrain(
        context: Context,
        sessionId: String,
        token: String,
        eligibleThroughPointId: Long,
    ): Boolean = synchronized(lock) {
        if (sessionId.isBlank() || token.isBlank() || eligibleThroughPointId < 0L) {
            return@synchronized false
        }
        var db: SQLiteDatabase? = null
        try {
            db = database(context)
            db.beginTransaction()
            if (!sessionExists(db, sessionId)) return@synchronized false
            db.delete(
                TABLE_POINTS,
                "session_id=? AND device_point_id>?",
                arrayOf(sessionId, eligibleThroughPointId.toString()),
            )
            val metrics = db.rawQuery(
                "SELECT COUNT(*), COALESCE(SUM(LENGTH(payload_enc)),0), MIN(created_at_ms) " +
                    "FROM $TABLE_POINTS WHERE session_id=?",
                arrayOf(sessionId),
            ).use { cursor ->
                cursor.moveToFirst()
                Triple(
                    cursor.getLong(0),
                    cursor.getLong(1),
                    if (cursor.isNull(2)) null else cursor.getLong(2),
                )
            }
            val values = ContentValues().apply {
                put("token_enc", MovementQueueCrypto.encrypt(token, configAad(sessionId, "token")))
                put("active", 0)
                put("upload_paused", 0)
                putNull("pause_reason")
                put("upload_not_before_ms", 0L)
                put("queue_count", metrics.first)
                put("queue_bytes", metrics.second)
                if (metrics.third == null) putNull("oldest_pending_at_ms")
                else put("oldest_pending_at_ms", metrics.third)
                put("updated_at_ms", System.currentTimeMillis())
            }
            if (db.update(TABLE_SESSIONS, values, "session_id=?", arrayOf(sessionId)) != 1) {
                return@synchronized false
            }
            db.setTransactionSuccessful()
            true
        } catch (error: Exception) {
            Log.e(TAG, "could not prepare pending movement drain", error)
            false
        } finally {
            try {
                if (db?.inTransaction() == true) db.endTransaction()
            } catch (_: Exception) {}
        }
    }

    /** Read-only exact high-water status used before the encrypted completion marker may be cleared. */
    fun pendingDrainStats(
        context: Context,
        sessionId: String,
        eligibleThroughPointId: Long,
    ): PendingDrainStats? = pendingDrainState(
        context,
        sessionId,
        eligibleThroughPointId,
    )?.stats

    /**
     * Reads only one marker-authorized session. Paused/inactive rows are intentionally visible here,
     * but never enter global recovery enumeration and never expose credentials or point payloads.
     */
    fun pendingDrainState(
        context: Context,
        sessionId: String,
        eligibleThroughPointId: Long,
    ): PendingDrainState? = synchronized(lock) {
        if (sessionId.isBlank() || eligibleThroughPointId < 0L) return@synchronized null
        try {
            val db = database(context)
            var rowPresent = false
            var collectorActive = false
            var uploadPaused = false
            var pauseReason: String? = null
            db.rawQuery(
                "SELECT active, upload_paused, pause_reason FROM $TABLE_SESSIONS WHERE session_id=?",
                arrayOf(sessionId),
            ).use { cursor ->
                if (cursor.moveToFirst()) {
                    rowPresent = true
                    collectorActive = cursor.getInt(0) == 1
                    uploadPaused = cursor.getInt(1) == 1
                    pauseReason = if (cursor.isNull(2)) null else cursor.getString(2)
                }
            }
            val stats = db.rawQuery(
                "SELECT " +
                    "COALESCE(SUM(CASE WHEN device_point_id<=? THEN 1 ELSE 0 END),0), " +
                    "COALESCE(SUM(CASE WHEN device_point_id>? THEN 1 ELSE 0 END),0) " +
                    "FROM $TABLE_POINTS WHERE session_id=?",
                arrayOf(
                    eligibleThroughPointId.toString(),
                    eligibleThroughPointId.toString(),
                    sessionId,
                ),
            ).use { cursor ->
                if (!cursor.moveToFirst()) null else PendingDrainStats(
                    eligiblePointCount = cursor.getLong(0).coerceAtLeast(0L),
                    ineligiblePointCount = cursor.getLong(1).coerceAtLeast(0L),
                )
            } ?: return@synchronized null
            PendingDrainState(
                rowPresent = rowPresent,
                collectorActive = collectorActive,
                uploadPaused = uploadPaused,
                pauseReason = pauseReason,
                stats = stats,
            )
        } catch (error: Exception) {
            Log.e(TAG, "could not read pending movement drain status", error)
            null
        }
    }

    /** Server-declared terminal/expired drain: remove only this inactive session and its queue. */
    fun expirePendingDrain(context: Context, sessionId: String): Boolean = synchronized(lock) {
        if (sessionId.isBlank()) return@synchronized false
        var db: SQLiteDatabase? = null
        try {
            db = database(context)
            db.beginTransaction()
            val active = db.rawQuery(
                "SELECT active FROM $TABLE_SESSIONS WHERE session_id=?",
                arrayOf(sessionId),
            ).use { cursor -> if (cursor.moveToFirst()) cursor.getInt(0) == 1 else false }
            if (active) return@synchronized false
            db.delete(TABLE_POINTS, "session_id=?", arrayOf(sessionId))
            db.delete(TABLE_SESSIONS, "session_id=? AND active=0", arrayOf(sessionId))
            db.setTransactionSuccessful()
            true
        } catch (error: Exception) {
            Log.e(TAG, "could not expire pending movement drain", error)
            false
        } finally {
            try {
                if (db?.inTransaction() == true) db.endTransaction()
            } catch (_: Exception) {}
        }
    }

    /** Replaces only the exact session's encrypted purpose token after a validated heartbeat. */
    fun updateToken(context: Context, sessionId: String, token: String): Boolean = synchronized(lock) {
        if (sessionId.isBlank() || token.isBlank()) return@synchronized false
        try {
            val values = ContentValues().apply {
                put("token_enc", MovementQueueCrypto.encrypt(token, configAad(sessionId, "token")))
                put("updated_at_ms", System.currentTimeMillis())
            }
            database(context).update(TABLE_SESSIONS, values, "session_id=?", arrayOf(sessionId)) == 1
        } catch (e: Exception) {
            Log.e(TAG, "could not rotate movement control token", e)
            false
        }
    }

    /** Extends, but never shortens, the durable server-directed upload gate for this session. */
    fun deferUploadsUntil(context: Context, sessionId: String, notBeforeMs: Long): Boolean =
        synchronized(lock) {
            try {
                val db = database(context)
                val current = db.rawQuery(
                    "SELECT upload_not_before_ms FROM $TABLE_SESSIONS WHERE session_id=?",
                    arrayOf(sessionId),
                ).use { cursor -> if (cursor.moveToFirst()) cursor.getLong(0) else null }
                    ?: return@synchronized false
                val values = ContentValues().apply {
                    put("upload_not_before_ms", maxOf(current, notBeforeMs.coerceAtLeast(0L)))
                    put("updated_at_ms", System.currentTimeMillis())
                }
                db.update(TABLE_SESSIONS, values, "session_id=?", arrayOf(sessionId)) == 1
            } catch (e: Exception) {
                Log.e(TAG, "could not persist movement Retry-After gate", e)
                false
            }
        }

    /** Returns the bounded wait remaining and clears an elapsed gate opportunistically. */
    fun uploadRetryDelayMs(
        context: Context,
        sessionId: String,
        nowMs: Long = System.currentTimeMillis(),
    ): Long = synchronized(lock) {
        try {
            val db = database(context)
            val notBefore = db.rawQuery(
                "SELECT upload_not_before_ms FROM $TABLE_SESSIONS WHERE session_id=?",
                arrayOf(sessionId),
            ).use { cursor -> if (cursor.moveToFirst()) cursor.getLong(0) else 0L }
            val remaining = MovementUploadPolicy.retryGateRemainingMs(nowMs, notBefore)
            if (remaining == 0L && notBefore != 0L) {
                val values = ContentValues().apply { put("upload_not_before_ms", 0L) }
                db.update(TABLE_SESSIONS, values, "session_id=?", arrayOf(sessionId))
            }
            remaining
        } catch (e: Exception) {
            Log.e(TAG, "could not read movement Retry-After gate", e)
            0L
        }
    }

    /** Clears exactly one revoked session; every other active/final-drain queue remains untouched. */
    fun clearSession(context: Context, sessionId: String): Boolean = synchronized(lock) {
        try {
            database(context).delete(TABLE_SESSIONS, "session_id=?", arrayOf(sessionId)) >= 0
        } catch (e: Exception) {
            Log.e(TAG, "could not clear movement session", e)
            false
        }
    }

    /** Removes credentials for an empty stopped session, including failed-start remnants. */
    fun clearIfDrainedAndInactive(context: Context, sessionId: String) = synchronized(lock) {
        try {
            val db = database(context)
            val removable = db.rawQuery(
                "SELECT 1 FROM $TABLE_SESSIONS WHERE session_id=? AND active=0 AND upload_paused=0",
                arrayOf(sessionId),
            ).use(Cursor::moveToFirst)
            if (removable && queueCount(db, sessionId) == 0L) {
                db.delete(TABLE_SESSIONS, "session_id=?", arrayOf(sessionId))
            }
        } catch (e: Exception) {
            Log.w(TAG, "could not clean empty movement session", e)
        }
    }

    /** Pure monotonic allocator retained for deterministic local tests. */
    internal fun nextDevicePointId(lastPersisted: Long, currentTimeMillis: Long): Long {
        val incremented = if (lastPersisted == Long.MAX_VALUE) Long.MAX_VALUE else lastPersisted + 1L
        return maxOf(incremented, currentTimeMillis.coerceAtLeast(0L))
    }

    /** A failed read or any unreadable V1 value can never authorize the durable migrated marker. */
    internal fun legacyMigrationMayFinalize(readSucceeded: Boolean, hadUnreadableValue: Boolean): Boolean =
        readSucceeded && !hadUnreadableValue

    private fun encryptedConfigValues(config: SessionConfig, now: Long): ContentValues =
        ContentValues().apply {
            put("base_url_enc", MovementQueueCrypto.encrypt(config.baseUrl.trimEnd('/'), configAad(config.sessionId, "base_url")))
            put("token_enc", MovementQueueCrypto.encrypt(config.token, configAad(config.sessionId, "token")))
            put("purpose_enc", MovementQueueCrypto.encrypt(config.purpose, configAad(config.sessionId, "purpose")))
            put("interval_ms", MovementUploadPolicy.normalizedInterval(config.intervalMs))
            put("batch_max", config.batchMax.coerceIn(1, MovementUploadPolicy.MAX_BATCH))
            put("active", if (config.active) 1 else 0)
            put("upload_paused", if (config.uploadPaused) 1 else 0)
            if (config.pauseReason == null) putNull("pause_reason") else put("pause_reason", config.pauseReason)
            put("updated_at_ms", now)
        }

    private fun readConfig(db: SQLiteDatabase, sessionId: String): SessionConfig? {
        data class Raw(
            val baseUrl: ByteArray,
            val token: ByteArray,
            val purpose: ByteArray,
            val intervalMs: Long,
            val batchMax: Int,
            val active: Boolean,
            val paused: Boolean,
            val pauseReason: String?,
        )
        val raw = db.rawQuery(
            "SELECT base_url_enc, token_enc, purpose_enc, interval_ms, batch_max, active, " +
                "upload_paused, pause_reason FROM $TABLE_SESSIONS WHERE session_id=?",
            arrayOf(sessionId),
        ).use { cursor ->
            if (!cursor.moveToFirst()) return null
            Raw(
                cursor.getBlob(0), cursor.getBlob(1), cursor.getBlob(2), cursor.getLong(3),
                cursor.getInt(4), cursor.getInt(5) == 1, cursor.getInt(6) == 1,
                if (cursor.isNull(7)) null else cursor.getString(7),
            )
        }
        return try {
            SessionConfig(
                sessionId = sessionId,
                baseUrl = MovementQueueCrypto.decrypt(raw.baseUrl, configAad(sessionId, "base_url")),
                token = MovementQueueCrypto.decrypt(raw.token, configAad(sessionId, "token")),
                intervalMs = MovementUploadPolicy.normalizedInterval(raw.intervalMs),
                batchMax = raw.batchMax.coerceIn(1, MovementUploadPolicy.MAX_BATCH),
                purpose = MovementQueueCrypto.decrypt(raw.purpose, configAad(sessionId, "purpose")),
                active = raw.active,
                uploadPaused = raw.paused,
                pauseReason = raw.pauseReason,
            )
        } catch (e: Exception) {
            pauseSessionInternal(db, sessionId, "encrypted_config_unreadable")
            Log.e(TAG, "paused movement session after encrypted config read failed", e)
            null
        }
    }

    private fun pauseSessionInternal(db: SQLiteDatabase, sessionId: String, reason: String) {
        val values = ContentValues().apply {
            put("active", 0)
            put("upload_paused", 1)
            put("pause_reason", reason.take(160))
            put("updated_at_ms", System.currentTimeMillis())
        }
        db.update(TABLE_SESSIONS, values, "session_id=?", arrayOf(sessionId))
    }

    private fun isUploadPaused(db: SQLiteDatabase, sessionId: String): Boolean =
        db.rawQuery(
            "SELECT upload_paused FROM $TABLE_SESSIONS WHERE session_id=?",
            arrayOf(sessionId),
        ).use { cursor -> !cursor.moveToFirst() || cursor.getInt(0) == 1 }

    private fun queueCount(db: SQLiteDatabase, sessionId: String): Long =
        db.rawQuery(
            "SELECT queue_count FROM $TABLE_SESSIONS WHERE session_id=?",
            arrayOf(sessionId),
        ).use { cursor -> if (cursor.moveToFirst()) cursor.getLong(0) else 0L }

    private fun sessionQueueMetric(db: SQLiteDatabase, sessionId: String, column: String): Long {
        require(column == "queue_count" || column == "queue_bytes")
        return db.rawQuery(
            "SELECT $column FROM $TABLE_SESSIONS WHERE session_id=?",
            arrayOf(sessionId),
        ).use { cursor -> if (cursor.moveToFirst()) cursor.getLong(0) else 0L }
    }

    private fun totalQueueMetrics(db: SQLiteDatabase): Pair<Long, Long> =
        db.rawQuery(
            "SELECT COALESCE(sum(queue_count),0), COALESCE(sum(queue_bytes),0) " +
                "FROM $TABLE_SESSIONS",
            null,
        ).use { cursor ->
            if (cursor.moveToFirst()) Pair(cursor.getLong(0), cursor.getLong(1))
            else Pair(0L, 0L)
        }

    private fun recalculateSessionMetrics(db: SQLiteDatabase, sessionId: String) {
        val metrics = db.rawQuery(
            "SELECT count(*), COALESCE(sum(length(payload_enc)),0), min(created_at_ms) " +
                "FROM $TABLE_POINTS WHERE session_id=?",
            arrayOf(sessionId),
        ).use { cursor ->
            cursor.moveToFirst()
            Triple(
                cursor.getLong(0),
                cursor.getLong(1),
                if (cursor.isNull(2)) null else cursor.getLong(2),
            )
        }
        val values = ContentValues().apply {
            put("queue_count", metrics.first)
            put("queue_bytes", metrics.second)
            if (metrics.third == null) putNull("oldest_pending_at_ms")
            else put("oldest_pending_at_ms", metrics.third)
        }
        db.update(TABLE_SESSIONS, values, "session_id=?", arrayOf(sessionId))
    }

    internal fun queueMetricAfterRemoval(current: Long, removed: Long): Long =
        (current.coerceAtLeast(0L) - removed.coerceAtLeast(0L)).coerceAtLeast(0L)

    private fun sessionExists(db: SQLiteDatabase, sessionId: String): Boolean =
        db.rawQuery(
            "SELECT 1 FROM $TABLE_SESSIONS WHERE session_id=?",
            arrayOf(sessionId),
        ).use(Cursor::moveToFirst)

    private fun database(context: Context): SQLiteDatabase {
        val appContext = context.applicationContext
        val localHelper = helper ?: synchronized(this) {
            helper ?: QueueDatabase(appContext).also { helper = it }
        }
        val db = localHelper.writableDatabase
        ensureLegacyMigrated(appContext, db)
        return db
    }

    private fun ensureLegacyMigrated(context: Context, db: SQLiteDatabase) {
        if (migrationChecked) return
        if (SystemClock.elapsedRealtime() < migrationRetryAtElapsedMs) return
        synchronized(migrationLock) {
            if (migrationChecked) return
            if (SystemClock.elapsedRealtime() < migrationRetryAtElapsedMs) return
            if (metaValue(db, META_LEGACY_MIGRATED) == "1") {
                migrationChecked = true
                return
            }
            val legacy = try {
                val masterKey = MasterKey.Builder(context)
                    .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
                    .build()
                EncryptedSharedPreferences.create(
                    context,
                    LEGACY_FILE,
                    masterKey,
                    EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
                    EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM,
                )
            } catch (e: Exception) {
                // Do not mark the durable migration complete when the legacy key is temporarily
                // unavailable. Preserve V1 and retry after a bounded cooldown without hot-looping.
                Log.w(TAG, "legacy movement queue could not be opened", e)
                deferLegacyMigration()
                return
            }

            val all = try {
                legacy.all
            } catch (e: Exception) {
                Log.w(TAG, "legacy movement queue could not be read; V1 retained", e)
                deferLegacyMigration()
                return
            }
            if (all.isEmpty()) {
                putMeta(db, META_LEGACY_MIGRATED, "1")
                migrationChecked = true
                return
            }

            var hadUnreadableLegacyValue = false
            try {
                val sessionIds = LinkedHashSet<String>()
                try {
                    val index = JSONArray(legacy.getString(LEGACY_SESSION_INDEX, "[]") ?: "[]")
                    for (i in 0 until index.length()) {
                        index.optString(i).takeIf(String::isNotBlank)?.let(sessionIds::add)
                    }
                } catch (_: Exception) {
                    hadUnreadableLegacyValue = true
                }
                all.keys
                    .filter { it.startsWith(LEGACY_CONFIG_PREFIX) }
                    .mapTo(sessionIds) { it.removePrefix(LEGACY_CONFIG_PREFIX) }
                val activeId = legacy.getString(LEGACY_ACTIVE_SESSION, null)

                db.beginTransaction()
                try {
                    for (sessionId in sessionIds) {
                        val rawConfig = legacy.getString("$LEGACY_CONFIG_PREFIX$sessionId", null)
                        if (rawConfig == null) {
                            hadUnreadableLegacyValue = true
                            continue
                        }
                        val parsed = try { JSONObject(rawConfig) } catch (_: Exception) {
                            hadUnreadableLegacyValue = true
                            continue
                        }
                        val config = SessionConfig(
                            sessionId = sessionId,
                            baseUrl = parsed.optString("base_url").trimEnd('/'),
                            token = parsed.optString("token"),
                            intervalMs = MovementUploadPolicy.normalizedInterval(
                                parsed.optLong("interval_ms", MovementUploadPolicy.DEFAULT_INTERVAL_MS),
                            ),
                            batchMax = parsed.optInt("batch_max", MovementUploadPolicy.MAX_BATCH)
                                .coerceIn(1, MovementUploadPolicy.MAX_BATCH),
                            purpose = parsed.optString("purpose", "Field movement"),
                            active = parsed.optBoolean("active", false) && activeId == sessionId,
                        )
                        if (config.baseUrl.isBlank() || config.token.isBlank()) {
                            hadUnreadableLegacyValue = true
                            continue
                        }
                        upsertMigratedSession(db, config)

                        val head = legacy.getLong("$LEGACY_HEAD_PREFIX$sessionId", 0L)
                        val tail = legacy.getLong("$LEGACY_TAIL_PREFIX$sessionId", 0L)
                        var lastDeviceId = legacy.getLong("$LEGACY_DEVICE_ID_PREFIX$sessionId", 0L)
                        var sequence = head
                        while (sequence < tail) {
                            val rawPoint = legacy.getString("$LEGACY_POINT_PREFIX$sessionId:$sequence", null)
                            if (rawPoint == null) {
                                hadUnreadableLegacyValue = true
                                sequence += 1L
                                continue
                            }
                            val point = try { JSONObject(rawPoint) } catch (_: Exception) {
                                hadUnreadableLegacyValue = true
                                sequence += 1L
                                continue
                            }
                            val pointId = if (point.has("device_point_id")) {
                                point.optLong("device_point_id", 0L)
                            } else {
                                // Stable across incomplete-migration retries: wall-clock allocation
                                // would assign a new id and duplicate this same legacy queue record.
                                nextDevicePointId(lastDeviceId, sequence + 1L)
                            }
                            if (pointId <= 0L) {
                                hadUnreadableLegacyValue = true
                                sequence += 1L
                                continue
                            }
                            point.put("device_point_id", pointId)
                            lastDeviceId = maxOf(lastDeviceId, pointId)
                            val values = ContentValues().apply {
                                put("session_id", sessionId)
                                put("device_point_id", pointId)
                                put(
                                    "payload_enc",
                                    MovementQueueCrypto.encrypt(
                                        point.toString(),
                                        pointAad(sessionId, pointId),
                                    ),
                                )
                                put("created_at_ms", System.currentTimeMillis())
                            }
                            db.insertWithOnConflict(
                                TABLE_POINTS,
                                null,
                                values,
                                SQLiteDatabase.CONFLICT_IGNORE,
                            )
                            sequence += 1L
                        }
                        db.execSQL(
                            "UPDATE $TABLE_SESSIONS SET last_device_point_id=" +
                                "CASE WHEN last_device_point_id<? THEN ? ELSE last_device_point_id END " +
                                "WHERE session_id=?",
                            arrayOf<Any>(lastDeviceId, lastDeviceId, sessionId),
                        )
                        recalculateSessionMetrics(db, sessionId)
                    }
                    if (legacyMigrationMayFinalize(
                            readSucceeded = true,
                            hadUnreadableValue = hadUnreadableLegacyValue,
                        )
                    ) {
                        putMeta(db, META_LEGACY_MIGRATED, "1")
                    }
                    db.setTransactionSuccessful()
                } finally {
                    db.endTransaction()
                }
                if (legacyMigrationMayFinalize(true, hadUnreadableLegacyValue)) {
                    // Clear V1 only when every value moved and the durable marker committed.
                    legacy.edit().clear().commit()
                    migrationChecked = true
                    migrationRetryAtElapsedMs = 0L
                    Log.i(TAG, "legacy movement queue migration completed")
                } else {
                    Log.w(TAG, "legacy movement queue migration incomplete; V1 retained for retry")
                    deferLegacyMigration()
                }
            } catch (e: Exception) {
                Log.e(TAG, "legacy movement queue migration failed; V1 data retained", e)
                deferLegacyMigration()
            }
        }
    }

    private fun deferLegacyMigration() {
        migrationRetryAtElapsedMs = SystemClock.elapsedRealtime() + LEGACY_RETRY_DELAY_MS
    }

    private fun upsertMigratedSession(db: SQLiteDatabase, config: SessionConfig) {
        val now = System.currentTimeMillis()
        val values = encryptedConfigValues(config, now)
        if (!sessionExists(db, config.sessionId)) {
            values.put("session_id", config.sessionId)
            values.put("last_device_point_id", 0L)
            values.put("created_at_ms", now)
            db.insertOrThrow(TABLE_SESSIONS, null, values)
        }
    }

    private fun metaValue(db: SQLiteDatabase, key: String): String? =
        db.rawQuery("SELECT value FROM $TABLE_META WHERE key=?", arrayOf(key)).use { cursor ->
            if (cursor.moveToFirst()) cursor.getString(0) else null
        }

    private fun putMeta(db: SQLiteDatabase, key: String, value: String) {
        val values = ContentValues().apply {
            put("key", key)
            put("value", value)
        }
        db.insertWithOnConflict(TABLE_META, null, values, SQLiteDatabase.CONFLICT_REPLACE)
    }

    private fun configAad(sessionId: String, field: String) = MovementQueueAad.config(sessionId, field)
    private fun pointAad(sessionId: String, devicePointId: Long) =
        MovementQueueAad.point(sessionId, devicePointId)

    private data class EncryptedPoint(
        val sequence: Long,
        val devicePointId: Long,
        val payload: ByteArray,
    )

    private data class SessionAppendRow(
        val lastDevicePointId: Long,
        val queueCount: Long,
    )

    private class QueueDatabase(context: Context) :
        SQLiteOpenHelper(context, DATABASE, null, DATABASE_VERSION) {
        init {
            setWriteAheadLoggingEnabled(true)
        }

        override fun onConfigure(db: SQLiteDatabase) {
            super.onConfigure(db)
            db.setForeignKeyConstraintsEnabled(true)
        }

        override fun onCreate(db: SQLiteDatabase) {
            db.execSQL(
                """
                CREATE TABLE $TABLE_SESSIONS (
                  session_id TEXT PRIMARY KEY NOT NULL,
                  base_url_enc BLOB NOT NULL,
                  token_enc BLOB NOT NULL,
                  purpose_enc BLOB NOT NULL,
                  interval_ms INTEGER NOT NULL,
                  batch_max INTEGER NOT NULL,
                  active INTEGER NOT NULL DEFAULT 0,
                  upload_paused INTEGER NOT NULL DEFAULT 0,
                  pause_reason TEXT,
                  upload_not_before_ms INTEGER NOT NULL DEFAULT 0,
                  last_device_point_id INTEGER NOT NULL DEFAULT 0,
                  queue_count INTEGER NOT NULL DEFAULT 0,
                  queue_bytes INTEGER NOT NULL DEFAULT 0,
                  oldest_pending_at_ms INTEGER,
                  created_at_ms INTEGER NOT NULL,
                  updated_at_ms INTEGER NOT NULL
                )
                """.trimIndent(),
            )
            db.execSQL(
                """
                CREATE TABLE $TABLE_POINTS (
                  seq INTEGER PRIMARY KEY AUTOINCREMENT,
                  session_id TEXT NOT NULL REFERENCES $TABLE_SESSIONS(session_id) ON DELETE CASCADE,
                  device_point_id INTEGER NOT NULL,
                  payload_enc BLOB NOT NULL,
                  created_at_ms INTEGER NOT NULL,
                  UNIQUE(session_id, device_point_id)
                )
                """.trimIndent(),
            )
            db.execSQL(
                "CREATE INDEX ix_movement_queue_session_seq ON $TABLE_POINTS(session_id, seq)",
            )
            db.execSQL(
                "CREATE INDEX ix_movement_queue_pending ON $TABLE_SESSIONS(upload_paused, active)",
            )
            db.execSQL(
                "CREATE TABLE $TABLE_META (key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL)",
            )
        }

        override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
            var version = oldVersion
            if (version < 2) {
                db.execSQL(
                    "ALTER TABLE $TABLE_SESSIONS ADD COLUMN " +
                        "upload_not_before_ms INTEGER NOT NULL DEFAULT 0",
                )
                version = 2
            }
            if (version < 3) {
                db.execSQL(
                    "ALTER TABLE $TABLE_SESSIONS ADD COLUMN " +
                        "queue_count INTEGER NOT NULL DEFAULT 0",
                )
                db.execSQL(
                    "ALTER TABLE $TABLE_SESSIONS ADD COLUMN " +
                        "queue_bytes INTEGER NOT NULL DEFAULT 0",
                )
                db.execSQL(
                    "ALTER TABLE $TABLE_SESSIONS ADD COLUMN oldest_pending_at_ms INTEGER",
                )
                db.execSQL(
                    "UPDATE $TABLE_SESSIONS SET " +
                        "queue_count=(SELECT count(*) FROM $TABLE_POINTS p " +
                        "WHERE p.session_id=$TABLE_SESSIONS.session_id), " +
                        "queue_bytes=COALESCE((SELECT sum(length(payload_enc)) " +
                        "FROM $TABLE_POINTS p WHERE p.session_id=$TABLE_SESSIONS.session_id),0), " +
                        "oldest_pending_at_ms=(SELECT min(created_at_ms) FROM $TABLE_POINTS p " +
                        "WHERE p.session_id=$TABLE_SESSIONS.session_id)",
                )
                version = 3
            }
            if (version != newVersion) {
                throw IllegalStateException("unsupported movement queue schema $oldVersion->$newVersion")
            }
        }
    }
}
