package com.anvatrix.anvatrix_crm

import org.json.JSONException
import java.io.IOException

/** Typed top-level classification: no headless exception is silently converted to success. */
internal object CallWorkerExecution {
    enum class Action { RETRY, HALT }
    data class Failure(val action: Action, val status: String)

    fun classify(error: Throwable): Failure = when (error) {
        is SecurityException -> Failure(Action.HALT, "permission_denied")
        is IOException -> Failure(Action.RETRY, "network")
        is JSONException -> Failure(Action.HALT, "queue_payload_invalid")
        else -> Failure(Action.RETRY, "worker_exception")
    }
}
