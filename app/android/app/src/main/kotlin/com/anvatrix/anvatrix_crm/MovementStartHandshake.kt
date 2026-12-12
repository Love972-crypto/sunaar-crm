package com.anvatrix.anvatrix_crm

import java.util.concurrent.ConcurrentHashMap

/**
 * One-shot acknowledgement bridge between [MovementTrackingService] and the
 * Flutter MethodChannel call that requested a session start.
 *
 * Starting a foreground service is asynchronous. Returning success directly
 * from `Context.startForegroundService` creates a false-positive window where
 * foreground startup or provider subscription can still fail. The activity
 * registers a callback here; the service resolves it only after both steps
 * succeed (or with the concrete failure). A UI-side timeout removes abandoned
 * callbacks so an Activity is never retained indefinitely.
 */
object MovementStartHandshake {
    data class Outcome(
        val code: String,
        val message: String? = null,
    )

    private val callbacks = ConcurrentHashMap<String, (Outcome) -> Unit>()

    fun register(sessionId: String, callback: (Outcome) -> Unit) {
        callbacks.remove(sessionId)?.invoke(
            Outcome("start_superseded", "A newer start request replaced this one."),
        )
        callbacks[sessionId] = callback
    }

    fun resolve(sessionId: String, code: String, message: String? = null) {
        callbacks.remove(sessionId)?.invoke(Outcome(code, message))
    }

    fun cancel(sessionId: String) {
        callbacks.remove(sessionId)
    }
}
