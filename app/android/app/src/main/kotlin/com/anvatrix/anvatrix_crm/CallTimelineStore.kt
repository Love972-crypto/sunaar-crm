package com.anvatrix.anvatrix_crm

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

/**
 * Durable PHONE_STATE timeline. No counterpart number is stored (Android 10+ withholds it
 * from a non-default-dialer). Last ~20 closed intervals are kept for 36 hours.
 */
object CallTimelineStore {
    private const val PREFS = "anvatrix_call_log"
    private const val KEY_CURRENT = "timeline_current_json"
    private const val KEY_INTERVALS = "timeline_intervals_json"
    private const val MAX_INTERVALS = 20
    private const val TTL_MS = 36L * 60 * 60 * 1000
    private val lock = Any()

    fun onRinging(context: Context, nowMs: Long = System.currentTimeMillis()) = synchronized(lock) {
        val current = readCurrent(context)
        val ringingAt = current?.ringingAt ?: nowMs
        writeCurrent(context, Current(ringingAt = ringingAt, offhookAt = current?.offhookAt))
    }

    fun onOffhook(context: Context, nowMs: Long = System.currentTimeMillis()) = synchronized(lock) {
        val current = readCurrent(context)
        val offhookAt = current?.offhookAt ?: nowMs
        writeCurrent(
            context,
            Current(ringingAt = current?.ringingAt, offhookAt = offhookAt),
        )
    }

    fun onIdle(context: Context, nowMs: Long = System.currentTimeMillis()): CallTimingReconciler.Interval? =
        synchronized(lock) {
            val current = readCurrent(context)
            writeCurrent(context, null)
            if (current == null) return@synchronized null
            if (current.ringingAt == null && current.offhookAt == null) return@synchronized null
            val interval = CallTimingReconciler.Interval(
                id = UUID.randomUUID().toString(),
                ringingAt = current.ringingAt,
                offhookAt = current.offhookAt,
                idleAt = nowMs,
                connected = current.offhookAt != null,
            )
            val kept = (readIntervals(context) + interval)
                .filter { nowMs - it.idleAt <= TTL_MS }
                .takeLast(MAX_INTERVALS)
            writeIntervals(context, kept)
            interval
        }

    fun intervals(
        context: Context,
        nowMs: Long = System.currentTimeMillis(),
    ): List<CallTimingReconciler.Interval> = synchronized(lock) {
        val kept = readIntervals(context).filter { nowMs - it.idleAt <= TTL_MS }
        if (kept.size != readIntervals(context).size) writeIntervals(context, kept)
        kept
    }

    private data class Current(val ringingAt: Long?, val offhookAt: Long?)

    private fun prefs(context: Context) =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun readCurrent(context: Context): Current? {
        val raw = prefs(context).getString(KEY_CURRENT, null) ?: return null
        return try {
            val json = JSONObject(raw)
            Current(
                ringingAt = json.optLongOrNull("ringingAt"),
                offhookAt = json.optLongOrNull("offhookAt"),
            )
        } catch (_: Exception) {
            null
        }
    }

    private fun writeCurrent(context: Context, current: Current?) {
        val editor = prefs(context).edit()
        if (current == null) {
            editor.remove(KEY_CURRENT)
        } else {
            val json = JSONObject()
            current.ringingAt?.let { json.put("ringingAt", it) }
            current.offhookAt?.let { json.put("offhookAt", it) }
            editor.putString(KEY_CURRENT, json.toString())
        }
        editor.commit()
    }

    private fun readIntervals(context: Context): List<CallTimingReconciler.Interval> {
        val raw = prefs(context).getString(KEY_INTERVALS, null) ?: return emptyList()
        return try {
            val array = JSONArray(raw)
            val out = ArrayList<CallTimingReconciler.Interval>(array.length())
            for (i in 0 until array.length()) {
                val json = array.optJSONObject(i) ?: continue
                val id = json.optString("id").trim()
                val idleAt = json.optLong("idleAt", -1L)
                if (id.isEmpty() || idleAt < 0L) continue
                out += CallTimingReconciler.Interval(
                    id = id,
                    ringingAt = json.optLongOrNull("ringingAt"),
                    offhookAt = json.optLongOrNull("offhookAt"),
                    idleAt = idleAt,
                    connected = json.optBoolean("connected", json.has("offhookAt")),
                )
            }
            out
        } catch (_: Exception) {
            emptyList()
        }
    }

    private fun writeIntervals(context: Context, intervals: List<CallTimingReconciler.Interval>) {
        val array = JSONArray()
        for (interval in intervals) {
            val json = JSONObject()
                .put("id", interval.id)
                .put("idleAt", interval.idleAt)
                .put("connected", interval.connected)
            interval.ringingAt?.let { json.put("ringingAt", it) }
            interval.offhookAt?.let { json.put("offhookAt", it) }
            array.put(json)
        }
        prefs(context).edit().putString(KEY_INTERVALS, array.toString()).commit()
    }

    private fun JSONObject.optLongOrNull(key: String): Long? {
        if (!has(key) || isNull(key)) return null
        val value = optLong(key, Long.MIN_VALUE)
        return value.takeIf { it != Long.MIN_VALUE }
    }
}
