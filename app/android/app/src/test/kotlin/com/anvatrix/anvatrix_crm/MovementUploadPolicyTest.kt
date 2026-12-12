package com.anvatrix.anvatrix_crm

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.assertEquals
import org.junit.Test
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

class MovementUploadPolicyTest {
    @Test
    fun `production cadence clamps to five seconds`() {
        assertEquals(5_000L, MovementUploadPolicy.normalizedInterval(1_000L))
        assertEquals(5_000L, MovementUploadPolicy.normalizedInterval(5_000L))
        assertEquals(30_000L, MovementUploadPolicy.normalizedInterval(30_000L))
        assertEquals(600_000L, MovementUploadPolicy.normalizedInterval(900_000L))
    }

    @Test
    fun `foreground transient retry grows exponentially and caps`() {
        assertEquals(5_000L, MovementUploadPolicy.retryDelayMs(1))
        assertEquals(10_000L, MovementUploadPolicy.retryDelayMs(2))
        assertEquals(20_000L, MovementUploadPolicy.retryDelayMs(3))
        assertEquals(300_000L, MovementUploadPolicy.retryDelayMs(20))
    }

    @Test
    fun `acknowledgement must match session and account for every submitted point`() {
        assertTrue(
            MovementUploadPolicy.acknowledgementMatches(
                "session-1", 4, "session-1", accepted = 2, duplicates = 1, rejected = 1,
            ),
        )
        assertFalse(
            MovementUploadPolicy.acknowledgementMatches(
                "session-1", 4, "session-2", accepted = 2, duplicates = 1, rejected = 1,
            ),
        )
        assertFalse(
            MovementUploadPolicy.acknowledgementMatches(
                "session-1", 4, "session-1", accepted = 2, duplicates = 1, rejected = 0,
            ),
        )
    }

    @Test
    fun `callback requires both current session and subscription generation`() {
        assertTrue(MovementUploadPolicy.callbackMatches("s1", 8L, "s1", 8L))
        assertFalse(MovementUploadPolicy.callbackMatches("s2", 8L, "s1", 8L))
        assertFalse(MovementUploadPolicy.callbackMatches("s1", 9L, "s1", 8L))
    }

    @Test
    fun `AES GCM AAD is stable across reload and independent of SQLite sequence`() {
        assertEquals(
            "movement:session-7:config:token",
            MovementQueueAad.config("session-7", "token"),
        )
        assertEquals(
            MovementQueueAad.point("session-7", 1_750_000_000_123L),
            MovementQueueAad.point("session-7", 1_750_000_000_123L),
        )
        assertFalse(
            MovementQueueAad.point("session-7", 42L) ==
                MovementQueueAad.point("session-8", 42L),
        )
    }

    @Test
    fun `upload signals conflate to one runner and one pending bit`() {
        val signal = MovementConflatedSignal()
        assertTrue(signal.signal())
        repeat(100) { assertFalse(signal.signal()) }
        assertTrue(signal.takePending())
        assertFalse(signal.takePending())

        // A fix arriving while the runner still owns the gate becomes one follow-up.
        assertFalse(signal.signal())
        assertTrue(signal.takePending())
        assertFalse(signal.release())
    }

    @Test
    fun `foreground and worker HTTP calls share one per-session gate`() {
        val active = AtomicInteger(0)
        val maximum = AtomicInteger(0)
        val pool = Executors.newFixedThreadPool(6)
        val tasks = (0 until 20).map {
            pool.submit {
                MovementSessionUploadGate.withSession("session-shared") {
                    val now = active.incrementAndGet()
                    maximum.updateAndGet { old -> maxOf(old, now) }
                    Thread.sleep(2)
                    active.decrementAndGet()
                }
            }
        }
        tasks.forEach { it.get(5, TimeUnit.SECONDS) }
        pool.shutdownNow()
        assertEquals(1, maximum.get())
    }

    @Test
    fun `idempotency and unknown conflicts retry while terminal session conflicts pause`() {
        assertEquals(
            MovementBatchUploader.Outcome.TRANSIENT,
            MovementBatchUploader.classifyHttpFailure(409, "request_in_progress"),
        )
        assertEquals(
            MovementBatchUploader.Outcome.TRANSIENT,
            MovementBatchUploader.classifyHttpFailure(409, null),
        )
        assertEquals(
            MovementBatchUploader.Outcome.TRANSIENT,
            MovementBatchUploader.classifyHttpFailure(409, "future_conflict_code"),
        )
        assertEquals(
            MovementBatchUploader.Outcome.PERMANENT,
            MovementBatchUploader.classifyHttpFailure(409, "no_active_session"),
        )
        assertEquals(
            MovementBatchUploader.Outcome.UNAUTHORIZED,
            MovementBatchUploader.classifyHttpFailure(401, null),
        )
    }

    @Test
    fun `legacy migration marker requires a successful fully readable V1 snapshot`() {
        assertTrue(MovementPointStore.legacyMigrationMayFinalize(true, false))
        assertFalse(MovementPointStore.legacyMigrationMayFinalize(false, false))
        assertFalse(MovementPointStore.legacyMigrationMayFinalize(true, true))
        assertFalse(MovementPointStore.legacyMigrationMayFinalize(false, true))
    }

    @Test
    fun `server retry after uses durable gate instead of generic worker backoff`() {
        val now = 1_750_000_000_000L
        val notBefore = MovementUploadPolicy.retryGateDeadlineMs(now, 300_000L)
        assertEquals(now + 300_000L, notBefore)
        assertEquals(300_000L, MovementUploadPolicy.retryGateRemainingMs(now, notBefore))
        assertEquals(120_000L, MovementUploadPolicy.retryGateRemainingMs(now + 180_000L, notBefore))
        assertEquals(0L, MovementUploadPolicy.retryGateRemainingMs(notBefore, notBefore))
        assertEquals(
            MovementWorkerRetryMode.SUSPEND_UNTIL_GATE,
            MovementUploadPolicy.workerRetryMode(300_000L),
        )
        assertEquals(
            MovementWorkerRetryMode.WORK_MANAGER_BACKOFF,
            MovementUploadPolicy.workerRetryMode(null),
        )
    }

    @Test
    fun `movement upload health is independent and failures cannot become healthy collection`() {
        assertEquals(
            "token_expired",
            MovementUploadHealthPolicy.statusCode(
                MovementBatchUploader.Outcome.UNAUTHORIZED,
                "upload_unauthorized",
                backlogCount = 4L,
                pauseReason = null,
            ),
        )
        assertEquals(
            "network_unavailable",
            MovementUploadHealthPolicy.statusCode(
                MovementBatchUploader.Outcome.TRANSIENT,
                "raw-network-text-must-not-escape",
                backlogCount = 4L,
                pauseReason = null,
            ),
        )
        assertEquals(
            "error",
            MovementUploadHealthPolicy.statusCode(
                MovementBatchUploader.Outcome.PERMANENT,
                "invalid_acknowledgement",
                backlogCount = 4L,
                pauseReason = "invalid_acknowledgement",
            ),
        )
        assertEquals(
            "healthy",
            MovementUploadHealthPolicy.statusCode(
                MovementBatchUploader.Outcome.SUCCESS,
                null,
                backlogCount = 0L,
                pauseReason = null,
            ),
        )
        assertEquals(
            "token_expired",
            MovementUploadHealthPolicy.effectiveCurrentStatus(
                storedStatus = "token_expired",
                backlogCount = 0L,
                pauseReason = null,
            ),
        )
        assertTrue(
            MovementUploadHealthPolicy.shouldReport(
                previousStatus = "token_expired",
                nextStatus = "healthy",
                lastReportedAtMs = 1_000L,
                nowMs = 1_001L,
            ),
        )
    }

    @Test
    fun `movement upload health payload is a PII free explicit allowlist`() {
        val fields = MovementUploadHealthPolicy.healthEntryFields(
            status = "network_unavailable",
            lastAttemptAtMs = 1_750_000_000_000L,
            lastSuccessAtMs = 1_749_999_000_000L,
            queue = MovementPointStore.QueueStats(
                sessionCount = 7L,
                sessionBytes = 4_096L,
                oldestPendingAtMs = 1_749_998_000_000L,
                totalCount = 7L,
                totalBytes = 4_096L,
            ),
            batteryRestricted = true,
            tokenExpiresAtMs = 1_750_100_000_000L,
        )
        assertEquals(
            setOf(
                "pipeline",
                "status_code",
                "last_attempt_at",
                "last_success_at",
                "backlog_count",
                "oldest_pending_at",
                "battery_restricted",
                "token_expires_at",
            ),
            fields.keys,
        )
        assertEquals("movement_upload", fields["pipeline"])
        assertEquals("network_unavailable", fields["status_code"])
        assertEquals(7L, fields["backlog_count"])
        assertFalse(fields.keys.any { key ->
            key.contains("lat") || key.contains("lng") || key.contains("session") ||
                key.contains("token_value") || key.contains("error") || key.contains("detail")
        })
        assertFalse(fields.values.any { it == "raw-network-text-must-not-escape" })
    }
}
