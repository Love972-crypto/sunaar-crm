package com.anvatrix.anvatrix_crm

import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.locks.ReentrantLock

internal enum class MovementWorkerRetryMode { SUSPEND_UNTIL_GATE, WORK_MANAGER_BACKOFF }

/** Pure cadence/protocol helpers shared by the foreground collector and local tests. */
internal object MovementUploadPolicy {
    const val DEFAULT_INTERVAL_MS = 5_000L
    const val MIN_INTERVAL_MS = 5_000L
    const val MAX_INTERVAL_MS = 600_000L
    const val MAX_BATCH = 100
    const val BASE_RETRY_MS = 5_000L
    const val MAX_RETRY_MS = 5 * 60_000L
    const val HEALTH_CHECK_MS = 5_000L
    const val MIN_STALE_FIX_MS = 30_000L
    const val MAX_RESUBSCRIBE_DELAY_MS = 60_000L
    const val LOCAL_APPEND_ATTEMPTS = 3

    fun normalizedInterval(intervalMs: Long): Long =
        intervalMs.coerceIn(MIN_INTERVAL_MS, MAX_INTERVAL_MS)

    fun retryDelayMs(failureCount: Int): Long {
        if (failureCount <= 1) return BASE_RETRY_MS
        var delay = BASE_RETRY_MS
        repeat((failureCount - 1).coerceAtMost(30)) {
            delay = (delay * 2L).coerceAtMost(MAX_RETRY_MS)
        }
        return delay
    }

    /** A healthy five-second collector gets six intervals before a subscription is recycled. */
    fun staleFixAfterMs(intervalMs: Long): Long =
        (normalizedInterval(intervalMs) * 6L).coerceAtLeast(MIN_STALE_FIX_MS)

    /** Provider recovery backs off independently from HTTP upload retries. */
    fun resubscribeDelayMs(attempt: Int): Long {
        if (attempt <= 1) return BASE_RETRY_MS
        var delay = BASE_RETRY_MS
        repeat((attempt - 1).coerceAtMost(16)) {
            delay = (delay * 2L).coerceAtMost(MAX_RESUBSCRIBE_DELAY_MS)
        }
        return delay
    }

    fun localAppendRetryDelayMs(failedAttempt: Int): Long = when {
        failedAttempt <= 0 -> 0L
        failedAttempt == 1 -> 250L
        else -> 1_000L
    }

    fun shouldResubscribe(
        sessionActive: Boolean,
        subscribed: Boolean,
        nowElapsedMs: Long,
        lastFixElapsedMs: Long,
        subscriptionStartedElapsedMs: Long,
        nextAllowedElapsedMs: Long,
        intervalMs: Long,
    ): Boolean {
        if (!sessionActive || nowElapsedMs < nextAllowedElapsedMs) return false
        if (!subscribed) return true
        val anchor = maxOf(lastFixElapsedMs, subscriptionStartedElapsedMs)
        if (anchor <= 0L || nowElapsedMs < anchor) return false
        return nowElapsedMs - anchor >= staleFixAfterMs(intervalMs)
    }

    /** Pure wall-clock helpers for the durable server Retry-After gate. */
    fun retryGateDeadlineMs(nowMs: Long, retryAfterMs: Long): Long {
        val bounded = retryAfterMs.coerceIn(0L, MAX_RETRY_MS)
        return if (nowMs > Long.MAX_VALUE - bounded) Long.MAX_VALUE else nowMs + bounded
    }

    fun retryGateRemainingMs(nowMs: Long, notBeforeMs: Long): Long {
        if (notBeforeMs <= nowMs) return 0L
        val difference = notBeforeMs - nowMs
        return if (difference < 0L) MAX_RETRY_MS else difference.coerceAtMost(MAX_RETRY_MS)
    }

    fun workerRetryMode(retryAfterMs: Long?): MovementWorkerRetryMode =
        if (retryAfterMs != null && retryAfterMs > 0L) {
            MovementWorkerRetryMode.SUSPEND_UNTIL_GATE
        } else {
            MovementWorkerRetryMode.WORK_MANAGER_BACKOFF
        }

    fun acknowledgementMatches(
        expectedSessionId: String,
        submitted: Int,
        responseSessionId: String?,
        accepted: Int?,
        duplicates: Int?,
        rejected: Int?,
    ): Boolean {
        if (responseSessionId != expectedSessionId || submitted < 0) return false
        if (accepted == null || duplicates == null || rejected == null) return false
        if (accepted < 0 || duplicates < 0 || rejected < 0) return false
        return accepted.toLong() + duplicates.toLong() + rejected.toLong() == submitted.toLong()
    }

    fun callbackMatches(
        activeSessionId: String,
        activeGeneration: Long,
        callbackSessionId: String,
        callbackGeneration: Long,
    ): Boolean = activeSessionId == callbackSessionId && activeGeneration == callbackGeneration
}

/**
 * One running upload plus one conflated pending signal. A hundred location callbacks while a POST is
 * blocked still create one running task and one follow-up, never a Runnable backlog.
 */
internal class MovementConflatedSignal {
    private val running = AtomicBoolean(false)
    private val pending = AtomicBoolean(false)

    /** Returns true only for the caller that must start the drain loop. */
    fun signal(): Boolean {
        pending.set(true)
        return running.compareAndSet(false, true)
    }

    fun takePending(): Boolean = pending.getAndSet(false)

    /**
     * Releases ownership. Returns true when a signal raced with release and the caller should try to
     * acquire/start the loop again.
     */
    fun release(): Boolean {
        running.set(false)
        return pending.get()
    }
}

/** One process-wide HTTP critical section per session, shared by service and WorkManager. */
internal object MovementSessionUploadGate {
    private val locks = ConcurrentHashMap<String, ReentrantLock>()

    fun <T> withSession(sessionId: String, block: () -> T): T {
        val lock = locks.computeIfAbsent(sessionId) { ReentrantLock() }
        lock.lockInterruptibly()
        return try {
            block()
        } finally {
            lock.unlock()
        }
    }
}
