package com.anvatrix.anvatrix_crm

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class CallTimingReconcilerTest {
    private val hangup = 2_000_000L
    private val talkSeconds = 90L
    private val talkMs = talkSeconds * 1000L

    @Test
    fun `hangup DATE derives start from idle minus talk`() {
        val call = CallTimingReconciler.CallInput(
            key = "a",
            dateMs = hangup,
            durationSeconds = talkSeconds,
            type = "incoming",
        )
        val interval = CallTimingReconciler.Interval(
            id = "i1",
            ringingAt = hangup - talkMs - 20_000L,
            offhookAt = hangup - talkMs,
            idleAt = hangup,
            connected = true,
        )
        val timing = CallTimingReconciler.reconcile(listOf(call), listOf(interval))["a"]!!
        assertEquals(interval.ringingAt, timing.startedAtMs)
        assertEquals(hangup, timing.endedAtMs)
        assertEquals(hangup, call.dateMs)
        assertEquals(talkSeconds, timing.durationSeconds)
        assertEquals(CallTimingReconciler.SOURCE_PHONE_STATE, timing.source)
        assertFalse(CallTimingReconciler.looksLikeStartDate(call, interval))
    }

    @Test
    fun `start DATE uses idle as hangup`() {
        val start = hangup - talkMs
        val call = CallTimingReconciler.CallInput(
            key = "a",
            dateMs = start,
            durationSeconds = talkSeconds,
            type = "outgoing",
        )
        val interval = CallTimingReconciler.Interval(
            id = "i1",
            ringingAt = start,
            offhookAt = start + 3_000L,
            idleAt = hangup,
            connected = true,
        )
        val timing = CallTimingReconciler.reconcile(listOf(call), listOf(interval))["a"]!!
        assertEquals(start, timing.startedAtMs)
        assertEquals(hangup, timing.endedAtMs)
        assertEquals(talkSeconds, timing.durationSeconds)
        assertTrue(CallTimingReconciler.looksLikeStartDate(call, interval))
    }

    @Test
    fun `outgoing talk stays CallLog duration not idle minus offhook`() {
        val start = hangup - 200_000L
        val call = CallTimingReconciler.CallInput(
            key = "out",
            dateMs = start,
            durationSeconds = 40L,
            type = "outgoing",
        )
        val interval = CallTimingReconciler.Interval(
            id = "i1",
            ringingAt = start,
            offhookAt = start,
            idleAt = hangup,
            connected = true,
        )
        val timing = CallTimingReconciler.reconcile(listOf(call), listOf(interval))["out"]!!
        assertEquals(40L, timing.durationSeconds)
        assertNotEquals(160L, timing.durationSeconds)
    }

    @Test
    fun `incoming duration 0 uses idle minus offhook`() {
        val offhook = hangup - 90_000L
        val call = CallTimingReconciler.CallInput(
            key = "in",
            dateMs = offhook - 15_000L,
            durationSeconds = 0L,
            type = "incoming",
        )
        val interval = CallTimingReconciler.Interval(
            id = "i1",
            ringingAt = offhook - 15_000L,
            offhookAt = offhook,
            idleAt = hangup,
            connected = true,
        )
        val timing = CallTimingReconciler.reconcile(listOf(call), listOf(interval))["in"]!!
        assertEquals(90L, timing.durationSeconds)
        assertEquals(offhook, timing.connectedAtMs)
    }

    @Test
    fun `overlapping intervals skip timing fields`() {
        val call = CallTimingReconciler.CallInput(
            key = "a",
            dateMs = hangup - talkMs,
            durationSeconds = talkSeconds,
            type = "incoming",
        )
        val first = CallTimingReconciler.Interval(
            id = "i1",
            ringingAt = hangup - talkMs,
            offhookAt = hangup - talkMs,
            idleAt = hangup,
            connected = true,
        )
        val second = first.copy(id = "i2", idleAt = hangup + 5_000L)
        assertTrue(CallTimingReconciler.reconcile(listOf(call), listOf(first, second)).isEmpty())
    }

    @Test
    fun `two calls sharing one interval skip timing fields`() {
        val interval = CallTimingReconciler.Interval(
            id = "i1",
            ringingAt = hangup - talkMs,
            offhookAt = hangup - talkMs,
            idleAt = hangup,
            connected = true,
        )
        val a = CallTimingReconciler.CallInput("a", hangup - talkMs, talkSeconds, "incoming")
        val b = CallTimingReconciler.CallInput("b", hangup - talkMs + 1_000L, talkSeconds, "outgoing")
        assertTrue(CallTimingReconciler.reconcile(listOf(a, b), listOf(interval)).isEmpty())
    }

    @Test
    fun `call whose own interval is missing never borrows a neighbours interval`() {
        // Busy day: call A's interval was evicted by the 20-interval cap (or its receiver never
        // fired). Call B, ten minutes later, still has its interval. A must get NO timing rather
        // than B's start/end/duration.
        val bStart = hangup
        val intervalB = CallTimingReconciler.Interval(
            id = "b",
            ringingAt = bStart,
            offhookAt = bStart + 5_000L,
            idleAt = bStart + 65_000L,
            connected = true,
        )
        val a = CallTimingReconciler.CallInput("a", bStart - 10L * 60 * 1000, 0L, "incoming")
        val timings = CallTimingReconciler.reconcile(listOf(a), listOf(intervalB))
        assertTrue(timings.isEmpty())
    }

    @Test
    fun `personal sim call competing for the same interval blocks the office call`() {
        val interval = CallTimingReconciler.Interval(
            id = "p",
            ringingAt = hangup - talkMs,
            offhookAt = hangup - talkMs,
            idleAt = hangup,
            connected = true,
        )
        val office = CallTimingReconciler.CallInput("office", hangup - talkMs + 2_000L, talkSeconds, "outgoing")
        val personal = CallTimingReconciler.CallInput("competitor:0", hangup - talkMs, talkSeconds, "incoming")
        val timings = CallTimingReconciler.reconcile(listOf(office, personal), listOf(interval))
        assertTrue(timings["office"] == null)
    }

    @Test
    fun `identity date_ms is never rewritten`() {
        val dateMs = hangup
        val call = CallTimingReconciler.CallInput("a", dateMs, talkSeconds, "incoming")
        val interval = CallTimingReconciler.Interval(
            id = "i1",
            ringingAt = hangup - talkMs,
            offhookAt = hangup - talkMs,
            idleAt = hangup,
            connected = true,
        )
        val timing = CallTimingReconciler.reconcile(listOf(call), listOf(interval))["a"]!!
        assertEquals(dateMs, call.dateMs)
        assertEquals(hangup, timing.endedAtMs)
    }
}
