package com.anvatrix.anvatrix_crm

import org.junit.Assert.assertFalse
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class RecordingUploaderTest {
    @Test
    fun `recent file is not considered stable`() {
        val file = File.createTempFile("anvatrix-recording", ".m4a")
        try {
            file.writeBytes(ByteArray(32) { 1 })
            val now = System.currentTimeMillis()
            file.setLastModified(now)
            assertNull(RecordingUploader.stableSnapshot(file, now, now))
        } finally {
            file.delete()
        }
    }

    @Test
    fun `append after snapshot prevents confirm`() {
        val file = File.createTempFile("anvatrix-recording", ".m4a")
        try {
            file.writeBytes(ByteArray(32) { 1 })
            val now = System.currentTimeMillis()
            file.setLastModified(now - 20_000L)
            val snapshot = RecordingUploader.stableSnapshot(file, now - 20_000L, now)
            assertNotNull(snapshot)
            file.appendBytes(ByteArray(8) { 2 })
            assertFalse(RecordingUploader.unchanged(file, snapshot!!))
        } finally {
            file.delete()
        }
    }

    @Test
    fun `OEM mime aliases normalize to the backend recording allowlist`() {
        assertEquals(
            "audio/mp4",
            RecordingUploader.normalizedRecordingContentType("audio/x-m4a", "call.m4a"),
        )
        assertEquals(
            "audio/mpeg",
            RecordingUploader.normalizedRecordingContentType(" Audio/MP3; charset=binary ", "call.mp3"),
        )
        assertEquals(
            "audio/mp4",
            RecordingUploader.normalizedRecordingContentType("application/octet-stream", "call.m4a"),
        )
        assertNull(RecordingUploader.normalizedRecordingContentType("audio/flac", "call.flac"))
    }

    @Test
    fun `network class statuses retry and retain Retry-After`() {
        for (status in listOf(408, 425, 429, 500, 503, 599)) {
            val result = RecordingUploader.classifyHttpResponse(status, "storage_not_configured", 42_000L)
            assertEquals(status.toString(), RecordingUploader.HttpDisposition.RETRY, result.disposition)
            assertEquals(status.toString(), 42_000L, result.retryAfterMs)
        }
    }

    /**
     * Audit 26-Aug-2026 (P3-20). This test asserted AUTH_DEAD for
     * 403 crm_call_tracking_disabled long after production deliberately moved it to RETRY --
     * see the rationale at RecordingUploader.kt: a 403 that is an admin POLICY state must not
     * wipe the device token and cancel every worker over something an admin can switch back on
     * tomorrow. The code was right and the test was stale, so the suite sat permanently red.
     * All three arms are pinned here so the distinction cannot quietly collapse again.
     */
    @Test
    fun `authentication, policy and recording permission failures are separated`() {
        // 1 - a dead credential.
        assertEquals(
            RecordingUploader.HttpDisposition.AUTH_DEAD,
            RecordingUploader.classifyHttpResponse(401, "invalid_token").disposition,
        )
        // 2 - an admin policy state: RETRY, and the reason must survive so the outbox records
        //     WHY the job is waiting rather than logging a generic retry.
        RecordingUploader.classifyHttpResponse(403, "crm_call_tracking_disabled").let { result ->
            assertEquals(RecordingUploader.HttpDisposition.RETRY, result.disposition)
            assertEquals("crm_call_tracking_disabled", result.reason)
        }
        // 3 - a permanent property of THIS recording: terminal, never retried.
        for (code in listOf("recording_upload_not_allowed", "auto_attest_not_enabled")) {
            val result = RecordingUploader.classifyHttpResponse(403, code)
            assertEquals(code, RecordingUploader.HttpDisposition.TERMINAL, result.disposition)
            assertEquals(code, result.reason)
        }
        // 4 - a bare or unrecognised 403 stays AUTH_DEAD: an unknown rejection must fail closed.
        assertEquals(
            RecordingUploader.HttpDisposition.AUTH_DEAD,
            RecordingUploader.classifyHttpResponse(403, null).disposition,
        )
        assertEquals(
            RecordingUploader.HttpDisposition.AUTH_DEAD,
            RecordingUploader.classifyHttpResponse(403, "some_unmapped_code").disposition,
        )
    }

    @Test
    fun `deterministic backend recording errors are quarantined`() {
        val cases = listOf(
            400 to "invalid_body",
            400 to "unsupported_media_type",
            404 to "not_found",
            409 to "recording_disclosure_preamble_missing",
            410 to "recording_retention_expired",
            413 to null,
            415 to null,
            422 to "recording_not_allowed_for_call",
            422 to "recording_size_mismatch",
        )
        for ((status, code) in cases) {
            val result = RecordingUploader.classifyHttpResponse(status, code)
            assertEquals("$status/$code", RecordingUploader.HttpDisposition.TERMINAL, result.disposition)
        }
    }

    @Test
    fun `idempotent and recoverable recording errors keep their semantics`() {
        assertEquals(
            RecordingUploader.HttpDisposition.COMPLETE,
            RecordingUploader.classifyHttpResponse(409, "recording_already_active").disposition,
        )
        for (code in listOf("multipart_session_expired", "recording_not_found")) {
            assertEquals(
                code,
                RecordingUploader.HttpDisposition.REINITIALIZE,
                RecordingUploader.classifyHttpResponse(409, code).disposition,
            )
        }
        for (code in listOf("recording_not_uploaded", "recording_parts_incomplete")) {
            assertEquals(
                code,
                RecordingUploader.HttpDisposition.RETRY,
                RecordingUploader.classifyHttpResponse(422, code).disposition,
            )
        }
        assertEquals(
            RecordingUploader.HttpDisposition.RETRY,
            RecordingUploader.classifyHttpResponse(422, "future_server_code").disposition,
        )
    }

    @Test
    fun `ordinary retry preserves completed multipart parts`() {
        val progress = RecordingUploader.MultipartProgress(
            partSizeBytes = 5L * 1024 * 1024,
            partCount = 3,
            completedParts = mapOf(1 to "etag-one", 2 to "etag-two"),
        )
        val classification = RecordingUploader.classifyHttpResponse(
            503,
            "storage_not_configured",
            60_000L,
        )
        val step = RecordingUploader.stepResultForClassification(classification, progress)
        assertEquals(RecordingUploader.StepStatus.RETRY, step.status)
        assertSame(progress, step.progress)
        assertEquals(60_000L, step.retryAfterMs)
    }

    @Test
    fun `multipart status server parts replace stale local ETags`() {
        val partSize = 5L * 1024 * 1024
        val size = 12L * 1024 * 1024
        val local = RecordingUploader.MultipartProgress(
            partSizeBytes = partSize,
            partCount = 3,
            completedParts = mapOf(1 to "local-old", 2 to "local-only"),
        )
        val response = RecordingUploader.MultipartStatusPayload(
            status = "pending",
            sizeBytes = size,
            partSizeBytes = partSize,
            partCount = 3,
            uploadedParts = mapOf(1 to "server-one", 3 to "server-three"),
        )

        val result = RecordingUploader.reconcileMultipartStatus(response, local, size)
        assertTrue(result is RecordingUploader.MultipartStatusReconciliation.Ready)
        val ready = result as RecordingUploader.MultipartStatusReconciliation.Ready
        assertEquals(mapOf(1 to "server-one", 3 to "server-three"), ready.progress.completedParts)
        assertFalse(ready.progress.completedParts.containsKey(2))
    }

    @Test
    fun `malformed multipart status retries without discarding local ETags`() {
        val progress = RecordingUploader.MultipartProgress(
            partSizeBytes = 5L * 1024 * 1024,
            partCount = 2,
            completedParts = mapOf(1 to "local-one"),
        )
        for (response in listOf(
            RecordingUploader.MultipartStatusPayload(status = ""),
            RecordingUploader.MultipartStatusPayload(
                status = "pending",
                sizeBytes = 8L * 1024 * 1024,
                partSizeBytes = progress.partSizeBytes,
                partCount = progress.partCount,
                uploadedParts = null,
            ),
        )) {
            val result = RecordingUploader.reconcileMultipartStatus(
                response,
                progress,
                8L * 1024 * 1024,
            )
            assertTrue(result is RecordingUploader.MultipartStatusReconciliation.Stop)
            val step = (result as RecordingUploader.MultipartStatusReconciliation.Stop).step
            assertEquals(RecordingUploader.StepStatus.RETRY, step.status)
            assertSame(progress, step.progress)
        }
    }

    @Test
    fun `explicit missing or incompatible multipart session reinitializes`() {
        val progress = RecordingUploader.MultipartProgress(
            partSizeBytes = 5L * 1024 * 1024,
            partCount = 2,
            completedParts = mapOf(1 to "local-one"),
        )
        val missing = RecordingUploader.reconcileMultipartStatus(
            RecordingUploader.MultipartStatusPayload(
                status = "not_initialized",
                uploadedParts = emptyMap(),
            ),
            progress,
            8L * 1024 * 1024,
        )
        assertEquals(
            RecordingUploader.StepStatus.REINITIALIZE,
            (missing as RecordingUploader.MultipartStatusReconciliation.Stop).step.status,
        )

        val incompatible = RecordingUploader.reconcileMultipartStatus(
            RecordingUploader.MultipartStatusPayload(
                status = "pending",
                sizeBytes = 8L * 1024 * 1024,
                partSizeBytes = 4L * 1024 * 1024,
                partCount = 2,
                uploadedParts = emptyMap(),
            ),
            progress,
            8L * 1024 * 1024,
        )
        assertEquals(
            RecordingUploader.StepStatus.REINITIALIZE,
            (incompatible as RecordingUploader.MultipartStatusReconciliation.Stop).step.status,
        )
    }
}
