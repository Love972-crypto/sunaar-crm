package com.anvatrix.anvatrix_crm

import org.json.JSONException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException

class CallWorkerExecutionTest {
    @Test
    fun `transient failures retry while deterministic failures halt`() {
        assertEquals(
            CallWorkerExecution.Action.RETRY,
            CallWorkerExecution.classify(IOException("offline")).action,
        )
        assertEquals(
            CallWorkerExecution.Action.HALT,
            CallWorkerExecution.classify(SecurityException("revoked")).action,
        )
        assertEquals(
            "queue_payload_invalid",
            CallWorkerExecution.classify(JSONException("bad payload")).status,
        )
    }

    @Test
    fun `recording retry backoff is bounded`() {
        assertEquals(30_000L, CallSyncWorker.recordingBackoffMs(0))
        assertTrue(CallSyncWorker.recordingBackoffMs(5) > CallSyncWorker.recordingBackoffMs(2))
        assertEquals(6L * 60 * 60 * 1000, CallSyncWorker.recordingBackoffMs(99))
    }

    @Test
    fun `diagnostic statuses map to existing server heartbeat protocol`() {
        assertEquals("ok", CallSyncDiagnostics.heartbeatStatus("idle"))
        assertEquals("permission_denied", CallSyncDiagnostics.heartbeatStatus("permission_denied"))
        assertEquals("token_expired", CallSyncDiagnostics.heartbeatStatus("auth_dead"))
        assertEquals("network", CallSyncDiagnostics.heartbeatStatus("rate_limited"))
        assertEquals("error", CallSyncDiagnostics.heartbeatStatus("office_sim_missing"))
    }

    @Test
    fun `duration 0 then talk time changes the outbox payload hash`() {
        val first = mapOf(
            "device_call_id" to "dc_test",
            "duration_seconds" to 0,
            "date_ms" to 1_700_000_000_000L,
        )
        val second = mapOf(
            "device_call_id" to "dc_test",
            "duration_seconds" to 90,
            "date_ms" to 1_700_000_000_000L,
            "started_at_ms" to 1_700_000_000_000L,
            "ended_at_ms" to 1_700_000_090_000L,
            "timing_source" to "phone_state",
        )
        assertNotEquals(
            CallOutboxStore.payloadHashForTest(first),
            CallOutboxStore.payloadHashForTest(second),
        )
    }
}
