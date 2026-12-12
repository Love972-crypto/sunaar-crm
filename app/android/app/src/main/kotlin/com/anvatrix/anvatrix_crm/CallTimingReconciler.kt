package com.anvatrix.anvatrix_crm

import kotlin.math.abs

/**
 * Pure CallLog DATE + PHONE_STATE interval binder.
 *
 * Identity (`date_ms` / device_call_id) is never rewritten here. This only derives
 * started/ended/connected instants when exactly one unused interval uniquely overlaps
 * a call row. Ambiguous dual-SIM / overlapping calls get no timing fields.
 */
object CallTimingReconciler {
    const val DATE_NEAR_MS = 15_000L
    const val START_SPAN_NEAR_MS = 30_000L
    const val SOURCE_PHONE_STATE = "phone_state"
    const val SOURCE_INFERRED = "call_log_inferred"

    data class Interval(
        val id: String,
        val ringingAt: Long?,
        val offhookAt: Long?,
        val idleAt: Long,
        val connected: Boolean,
    )

    data class CallInput(
        val key: String,
        val dateMs: Long,
        val durationSeconds: Long,
        val type: String,
    )

    data class Timing(
        val startedAtMs: Long,
        val endedAtMs: Long,
        val connectedAtMs: Long?,
        val durationSeconds: Long,
        val source: String,
        val intervalId: String,
    )

    fun reconcile(
        calls: List<CallInput>,
        intervals: List<Interval>,
    ): Map<String, Timing> {
        if (calls.isEmpty() || intervals.isEmpty()) return emptyMap()
        val uniqueByCall = LinkedHashMap<String, Interval>()
        for (call in calls) {
            if (call.key.isEmpty()) continue
            val matches = intervals.filter { intervalOverlaps(call, it) }
            if (matches.size == 1) uniqueByCall[call.key] = matches[0]
        }
        val intervalOwners = uniqueByCall.entries.groupBy { it.value.id }
        val result = LinkedHashMap<String, Timing>()
        val usedIntervals = HashSet<String>()
        for (call in calls) {
            val interval = uniqueByCall[call.key] ?: continue
            if ((intervalOwners[interval.id]?.size ?: 0) != 1) continue
            if (!usedIntervals.add(interval.id)) continue
            val timing = timingFor(call, interval) ?: continue
            result[call.key] = timing
        }
        return result
    }

    /**
     * True only when [interval] is provably THIS call's PHONE_STATE span: CallLog DATE sits within
     * [DATE_NEAR_MS] of the ring/off-hook edge (AOSP start convention), of the idle edge (OEM hangup
     * convention), or DATE + talk lands on idle. The former ±15-minute overlap pad let a call bind to
     * a NEIGHBOURING call's interval whenever its own interval was missing (receiver not fired,
     * personal-SIM call, or evicted by the 20-interval cap on a busy day), which wrote another
     * call's start/end/duration onto it and then steered recording matching to the wrong file.
     */
    internal fun intervalOverlaps(call: CallInput, interval: Interval): Boolean {
        val talkMs = call.durationSeconds.coerceAtLeast(0L) * 1000L
        val nearRing = interval.ringingAt != null &&
            abs(call.dateMs - interval.ringingAt) <= DATE_NEAR_MS
        val nearOffhook = interval.offhookAt != null &&
            abs(call.dateMs - interval.offhookAt) <= DATE_NEAR_MS
        val nearIdle = abs(call.dateMs - interval.idleAt) <= DATE_NEAR_MS
        val spanEndsAtIdle = talkMs > 0L &&
            abs(call.dateMs + talkMs - interval.idleAt) <= START_SPAN_NEAR_MS
        if (!(nearRing || nearOffhook || nearIdle || spanEndsAtIdle)) return false
        // The interval must also be long enough to have carried the logged talk time.
        val intervalStart = interval.ringingAt ?: interval.offhookAt ?: interval.idleAt
        return interval.idleAt - intervalStart + START_SPAN_NEAR_MS >= talkMs
    }

    internal fun timingFor(call: CallInput, interval: Interval): Timing? {
        val talkMs = call.durationSeconds.coerceAtLeast(0L) * 1000L
        val hangupDate = talkMs > 0L && abs(call.dateMs - interval.idleAt) <= DATE_NEAR_MS
        val startedAt = when {
            hangupDate -> {
                val implied = interval.idleAt - talkMs
                val ring = interval.ringingAt
                if (ring != null && ring <= implied) ring else implied
            }
            else -> interval.ringingAt ?: interval.offhookAt ?: call.dateMs
        }
        val endedAt = interval.idleAt
        if (endedAt < startedAt) return null
        val connectedAt = if (interval.connected) interval.offhookAt else null
        var durationSeconds = call.durationSeconds.coerceAtLeast(0L)
        if (durationSeconds == 0L &&
            call.type == "incoming" &&
            interval.connected &&
            interval.offhookAt != null &&
            interval.idleAt > interval.offhookAt
        ) {
            durationSeconds = ((interval.idleAt - interval.offhookAt) / 1000L).coerceAtLeast(0L)
        }
        return Timing(
            startedAtMs = startedAt,
            endedAtMs = endedAt,
            connectedAtMs = connectedAt,
            durationSeconds = durationSeconds,
            source = SOURCE_PHONE_STATE,
            intervalId = interval.id,
        )
    }

    /** True when CallLog DATE is the AOSP-style start (ring/dial), not hangup. */
    internal fun looksLikeStartDate(call: CallInput, interval: Interval): Boolean {
        val talkMs = call.durationSeconds.coerceAtLeast(0L) * 1000L
        if (talkMs > 0L && abs(call.dateMs - interval.idleAt) <= DATE_NEAR_MS) return false
        val nearRing = interval.ringingAt != null &&
            abs(call.dateMs - interval.ringingAt) <= DATE_NEAR_MS
        val nearOffhook = interval.offhookAt != null &&
            abs(call.dateMs - interval.offhookAt) <= DATE_NEAR_MS
        val spanEndsAtIdle = talkMs > 0L &&
            abs(call.dateMs + talkMs - interval.idleAt) <= START_SPAN_NEAR_MS
        return nearRing || nearOffhook || spanEndsAtIdle
    }
}
