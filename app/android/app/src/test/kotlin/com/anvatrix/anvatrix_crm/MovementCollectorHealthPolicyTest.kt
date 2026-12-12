package com.anvatrix.anvatrix_crm

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MovementCollectorHealthPolicyTest {
    @Test
    fun `five second collector tolerates six missed fixes before recycle`() {
        assertEquals(30_000L, MovementUploadPolicy.staleFixAfterMs(5_000L))
        assertEquals(180_000L, MovementUploadPolicy.staleFixAfterMs(30_000L))
    }

    @Test
    fun `provider recovery backoff is bounded`() {
        assertEquals(5_000L, MovementUploadPolicy.resubscribeDelayMs(1))
        assertEquals(10_000L, MovementUploadPolicy.resubscribeDelayMs(2))
        assertEquals(60_000L, MovementUploadPolicy.resubscribeDelayMs(20))
    }

    @Test
    fun `missing subscription retries immediately but never before gate`() {
        assertTrue(
            MovementUploadPolicy.shouldResubscribe(
                sessionActive = true,
                subscribed = false,
                nowElapsedMs = 10_000L,
                lastFixElapsedMs = 0L,
                subscriptionStartedElapsedMs = 0L,
                nextAllowedElapsedMs = 0L,
                intervalMs = 5_000L,
            ),
        )
        assertFalse(
            MovementUploadPolicy.shouldResubscribe(
                sessionActive = true,
                subscribed = false,
                nowElapsedMs = 10_000L,
                lastFixElapsedMs = 0L,
                subscriptionStartedElapsedMs = 0L,
                nextAllowedElapsedMs = 15_000L,
                intervalMs = 5_000L,
            ),
        )
    }

    @Test
    fun `active subscription recycles only when stale`() {
        assertFalse(
            MovementUploadPolicy.shouldResubscribe(
                sessionActive = true,
                subscribed = true,
                nowElapsedMs = 34_999L,
                lastFixElapsedMs = 5_000L,
                subscriptionStartedElapsedMs = 1_000L,
                nextAllowedElapsedMs = 0L,
                intervalMs = 5_000L,
            ),
        )
        assertTrue(
            MovementUploadPolicy.shouldResubscribe(
                sessionActive = true,
                subscribed = true,
                nowElapsedMs = 35_000L,
                lastFixElapsedMs = 5_000L,
                subscriptionStartedElapsedMs = 1_000L,
                nextAllowedElapsedMs = 0L,
                intervalMs = 5_000L,
            ),
        )
        assertFalse(
            MovementUploadPolicy.shouldResubscribe(
                sessionActive = false,
                subscribed = false,
                nowElapsedMs = 99_000L,
                lastFixElapsedMs = 0L,
                subscriptionStartedElapsedMs = 0L,
                nextAllowedElapsedMs = 0L,
                intervalMs = 5_000L,
            ),
        )
    }

    @Test
    fun `local append retries are bounded`() {
        assertEquals(3, MovementUploadPolicy.LOCAL_APPEND_ATTEMPTS)
        assertEquals(250L, MovementUploadPolicy.localAppendRetryDelayMs(1))
        assertEquals(1_000L, MovementUploadPolicy.localAppendRetryDelayMs(2))
        assertEquals(1_000L, MovementUploadPolicy.localAppendRetryDelayMs(99))
    }
}
