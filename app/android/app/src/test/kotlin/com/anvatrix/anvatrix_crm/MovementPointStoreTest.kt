package com.anvatrix.anvatrix_crm

import org.junit.Assert.assertEquals
import org.junit.Test

class MovementPointStoreTest {
    @Test
    fun `device point id advances when device clock repeats or moves backwards`() {
        assertEquals(1_701L, MovementPointStore.nextDevicePointId(1_700L, 1_600L))
        assertEquals(1_702L, MovementPointStore.nextDevicePointId(1_701L, 1_701L))
    }

    @Test
    fun `device point id starts from current wall clock floor`() {
        assertEquals(
            1_750_000_000_000L,
            MovementPointStore.nextDevicePointId(0L, 1_750_000_000_000L),
        )
    }

    @Test
    fun `acknowledged queue metrics never underflow`() {
        assertEquals(75L, MovementPointStore.queueMetricAfterRemoval(100L, 25L))
        assertEquals(0L, MovementPointStore.queueMetricAfterRemoval(10L, 10L))
        assertEquals(0L, MovementPointStore.queueMetricAfterRemoval(10L, 11L))
        assertEquals(10L, MovementPointStore.queueMetricAfterRemoval(10L, -1L))
    }
}
