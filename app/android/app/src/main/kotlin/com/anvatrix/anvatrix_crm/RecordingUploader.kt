package com.anvatrix.anvatrix_crm

import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.Locale

/** Native R2 upload used by the headless call worker. */
object RecordingUploader {
    private const val MULTIPART_THRESHOLD_BYTES = 10L * 1024 * 1024
    private const val CONNECT_TIMEOUT_MS = 20_000
    private const val READ_TIMEOUT_MS = 60_000
    private const val IO_BUFFER = 64 * 1024
    private const val MIN_STABLE_FILE_AGE_MS = 10_000L
    private const val FINAL_STABILITY_RECHECK_MS = 500L
    private const val MATERIALIZED_CACHE_DIR = "call-recording-uploads"
    private const val MATERIALIZED_CACHE_TTL_MS = 6L * 60 * 60 * 1000
    private val ALLOWED_RECORDING_TYPES = setOf(
        "audio/aac",
        "audio/amr",
        "audio/mp4",
        "audio/mpeg",
        "audio/ogg",
        "audio/wav",
        "audio/x-wav",
        "audio/3gpp",
        "video/3gpp",
    )
    private val TERMINAL_PERMISSION_CODES = setOf(
        "auto_attest_not_enabled",
        "recording_upload_not_allowed",
    )
    // 403s that are an admin policy state (or a transient user-row read), NOT a dead
    // credential and NOT a permanent property of this recording. Previously these fell
    // into the bare-403 AUTH_DEAD arm: two strikes ten minutes apart wiped the device
    // token and cancelled every worker — killing capture over a state an admin can flip
    // back tomorrow. RETRY keeps the job; upload resumes when the policy re-enables.
    private val RETRYABLE_POLICY_CODES = setOf(
        "crm_call_tracking_disabled",
    )
    private val TERMINAL_RECORDING_CODES = setOf(
        "invalid_body",
        "invalid_call_id",
        "invalid_part_number",
        "not_found",
        "recording_disclosure_preamble_missing",
        "recording_disclosure_required",
        "recording_not_allowed_for_call",
        "recording_retention_expired",
        "recording_size_mismatch",
        "recording_too_short_for_disclosure",
        "recording_too_small_for_multipart",
        "unsupported_media_type",
    )
    private val REINITIALIZE_RECORDING_CODES = setOf(
        "multipart_session_expired",
        "recording_not_found",
    )
    private val RETRYABLE_RECORDING_CODES = setOf(
        "recording_not_uploaded",
        "recording_parts_incomplete",
    )

    data class Disclosure(
        val preambleVersion: String,
        val language: String,
        val acceptedAtIso: String,
    )

    data class MultipartProgress(
        val partSizeBytes: Long,
        val partCount: Int,
        val completedParts: Map<Int, String> = emptyMap(),
    )

    enum class StepStatus { COMPLETE, IN_PROGRESS, RETRY, REINITIALIZE, AUTH_DEAD, TERMINAL }

    data class StepResult(
        val status: StepStatus,
        val progress: MultipartProgress? = null,
        val reason: String? = null,
        val retryAfterMs: Long? = null,
    )

    internal enum class HttpDisposition {
        SUCCESS,
        COMPLETE,
        RETRY,
        REINITIALIZE,
        AUTH_DEAD,
        TERMINAL,
    }

    internal data class HttpClassification(
        val disposition: HttpDisposition,
        val reason: String? = null,
        val retryAfterMs: Long? = null,
    )

    private sealed class JsonHttpResult {
        data class Success(val body: JSONObject) : JsonHttpResult()
        data class Classified(val classification: HttpClassification) : JsonHttpResult()
    }

    internal sealed class MultipartStatusReconciliation {
        data class Ready(val progress: MultipartProgress) : MultipartStatusReconciliation()
        data class Stop(val step: StepResult) : MultipartStatusReconciliation()
    }

    internal data class MultipartStatusPayload(
        val status: String,
        val sizeBytes: Long? = null,
        val partSizeBytes: Long? = null,
        val partCount: Int? = null,
        val uploadedParts: Map<Int, String>? = null,
    )

    internal data class FileSnapshot(val size: Long, val modifiedAtMs: Long?)

    fun upload(
        context: Context,
        baseUrl: String,
        token: String,
        callId: String,
        rec: FilesystemScanner.RecordingCandidate,
        disclosure: Disclosure,
        continueCheck: () -> Boolean = { true },
    ): Boolean {
        if (!continueCheck()) return false
        val contentType = normalizedRecordingContentType(rec.mimeType, rec.fileName) ?: return false
        val snapshot = try {
            stableSnapshot(context, rec)
        } catch (_: Exception) {
            null
        } ?: return false
        if (snapshot.size > CallSyncPolicy.MAX_RECORDING_BYTES) return false
        val root = baseUrl.trimEnd('/')
        return try {
            if (snapshot.size > MULTIPART_THRESHOLD_BYTES) {
                uploadMultipart(
                    context,
                    root,
                    token,
                    callId,
                    snapshot,
                    rec,
                    contentType,
                    disclosure,
                    continueCheck,
                )
            } else {
                uploadSinglePut(
                    context,
                    root,
                    token,
                    callId,
                    snapshot,
                    rec,
                    contentType,
                    disclosure,
                    null,
                    continueCheck,
                ).status == StepStatus.COMPLETE
            }
        } catch (_: Exception) {
            false
        }
    }

    /**
     * Bounded durable-worker entry point. Large files upload only a few parts per invocation and
     * persist every ETag before yielding, so process death does not restart completed parts.
     */
    fun uploadStep(
        context: Context,
        baseUrl: String,
        token: String,
        callId: String,
        rec: FilesystemScanner.RecordingCandidate,
        disclosure: Disclosure,
        priorProgress: MultipartProgress?,
        persistProgress: (MultipartProgress) -> Boolean,
        continueCheck: () -> Boolean = { true },
        maxPartsPerRun: Int = CallSyncPolicy.MULTIPART_PARTS_PER_RUN,
    ): StepResult {
        if (!continueCheck()) return StepResult(StepStatus.RETRY, priorProgress, "cancelled")
        val contentType = normalizedRecordingContentType(rec.mimeType, rec.fileName)
            ?: return StepResult(StepStatus.TERMINAL, priorProgress, "unsupported_media_type")
        val snapshot = try {
            stableSnapshot(context, rec)
        } catch (_: SecurityException) {
            return StepResult(StepStatus.TERMINAL, priorProgress, "recording_permission_denied")
        } ?: return StepResult(
            StepStatus.RETRY,
            priorProgress,
            // "file_missing" only when the source is provably GONE (path absent / provider has
            // no row) — the drain escalates repeated confirmations to a terminal loss. A merely
            // unstable or unreadable file stays the plain "file_not_stable" retry.
            if (sourceMissing(context, rec)) "file_missing" else "file_not_stable",
        )
        if (snapshot.size > CallSyncPolicy.MAX_RECORDING_BYTES) {
            return StepResult(StepStatus.TERMINAL, priorProgress, "recording_too_large")
        }
        val root = baseUrl.trimEnd('/')
        return try {
            if (snapshot.size <= MULTIPART_THRESHOLD_BYTES) {
                uploadSinglePut(
                    context,
                    root,
                    token,
                    callId,
                    snapshot,
                    rec,
                    contentType,
                    disclosure,
                    priorProgress,
                    continueCheck,
                )
            } else {
                uploadMultipartStep(
                    context,
                    root,
                    token,
                    callId,
                    snapshot,
                    rec,
                    contentType,
                    disclosure,
                    priorProgress,
                    persistProgress,
                    continueCheck,
                    maxPartsPerRun,
                )
            }
        } catch (_: SecurityException) {
            StepResult(StepStatus.TERMINAL, priorProgress, "recording_permission_denied")
        } catch (_: Exception) {
            StepResult(StepStatus.RETRY, priorProgress, "recording_io")
        }
    }

    /** Rolling-deploy safe: a pre-endpoint backend returns null and the normal upload continues. */
    fun remoteStatus(baseUrl: String, token: String, callId: String): String? {
        var connection: HttpURLConnection? = null
        return try {
            connection = (URL("${baseUrl.trimEnd('/')}/v1/calls/$callId/recording/status")
                .openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = CONNECT_TIMEOUT_MS
                setRequestProperty("Authorization", "Bearer $token")
            }
            if (connection.responseCode !in 200..299) return null
            val text = connection.inputStream.bufferedReader().use { it.readText() }
            if (text.isEmpty()) null else JSONObject(text).optString("status", "").takeIf { it.isNotEmpty() }
        } catch (_: Exception) {
            null
        } finally {
            connection?.disconnect()
        }
    }

    /** Canonicalizes OEM aliases, then enforces the backend recording allowlist exactly. */
    internal fun normalizedRecordingContentType(raw: String?, fileName: String): String? {
        val clean = raw
            ?.substringBefore(';')
            ?.trim()
            ?.lowercase(Locale.US)
            .orEmpty()
        val canonical = when (clean) {
            "audio/m4a", "audio/x-m4a", "audio/x-mp4" -> "audio/mp4"
            "audio/mp3", "audio/x-mp3" -> "audio/mpeg"
            "audio/x-aac" -> "audio/aac"
            "audio/x-amr" -> "audio/amr"
            else -> clean
        }
        if (canonical in ALLOWED_RECORDING_TYPES) return canonical
        if (canonical.isNotEmpty() && canonical != "application/octet-stream") return null
        return when (fileName.substringAfterLast('.', "").lowercase(Locale.US)) {
            "aac" -> "audio/aac"
            "amr" -> "audio/amr"
            "m4a", "mp4" -> "audio/mp4"
            "mp3" -> "audio/mpeg"
            "ogg" -> "audio/ogg"
            "wav" -> "audio/wav"
            "3gp" -> "audio/3gpp"
            else -> null
        }
    }

    /** Error-code-aware classification shared by single and multipart JSON handshakes. */
    internal fun classifyHttpResponse(
        statusCode: Int,
        errorCode: String?,
        retryAfterMs: Long? = null,
    ): HttpClassification {
        val code = normalizedErrorCode(errorCode)
        return when {
            statusCode in 200..299 -> HttpClassification(HttpDisposition.SUCCESS)
            statusCode == 408 || statusCode == 425 || statusCode == 429 || statusCode in 500..599 -> {
                val reason = when (statusCode) {
                    408, 425 -> "recording_request_timeout"
                    429 -> "recording_rate_limited"
                    else -> "recording_server_retry"
                }
                HttpClassification(HttpDisposition.RETRY, reason, retryAfterMs)
            }
            statusCode == 401 -> HttpClassification(HttpDisposition.AUTH_DEAD, "auth_dead")
            statusCode == 403 && code != null && code in TERMINAL_PERMISSION_CODES -> {
                HttpClassification(HttpDisposition.TERMINAL, code)
            }
            statusCode == 403 && code != null && code in RETRYABLE_POLICY_CODES -> {
                HttpClassification(HttpDisposition.RETRY, code, retryAfterMs)
            }
            statusCode == 403 -> HttpClassification(HttpDisposition.AUTH_DEAD, "auth_dead")
            code == "recording_already_active" -> {
                HttpClassification(HttpDisposition.COMPLETE, code)
            }
            code != null && code in REINITIALIZE_RECORDING_CODES -> {
                HttpClassification(HttpDisposition.REINITIALIZE, code)
            }
            code != null && code in RETRYABLE_RECORDING_CODES -> {
                HttpClassification(HttpDisposition.RETRY, code, retryAfterMs)
            }
            code != null && code in TERMINAL_RECORDING_CODES -> {
                HttpClassification(HttpDisposition.TERMINAL, code)
            }
            statusCode == 410 -> {
                HttpClassification(HttpDisposition.TERMINAL, code ?: "recording_gone")
            }
            statusCode == 413 -> {
                HttpClassification(HttpDisposition.TERMINAL, code ?: "recording_too_large")
            }
            statusCode == 415 -> {
                HttpClassification(HttpDisposition.TERMINAL, code ?: "unsupported_media_type")
            }
            else -> HttpClassification(
                HttpDisposition.RETRY,
                code ?: "recording_http_$statusCode",
                retryAfterMs,
            )
        }
    }

    /**
     * Reconciles durable local multipart state with the provider-backed server list. A successful
     * status response is authoritative: local-only ETags are deliberately removed and re-uploaded.
     */
    private fun reconcileMultipartStatus(
        response: JSONObject,
        priorProgress: MultipartProgress,
        snapshotSize: Long,
    ): MultipartStatusReconciliation = reconcileMultipartStatus(
        multipartStatusPayload(response),
        priorProgress,
        snapshotSize,
    )

    internal fun reconcileMultipartStatus(
        payload: MultipartStatusPayload,
        priorProgress: MultipartProgress,
        snapshotSize: Long,
    ): MultipartStatusReconciliation {
        val status = payload.status
        if (status == "active" || status == "deleted") {
            return MultipartStatusReconciliation.Stop(StepResult(StepStatus.COMPLETE))
        }
        if (status == "not_initialized" || status == "failed") {
            // 'failed' = the cleanup sweeper reaped the stranded row while this device was
            // dark. The session is unusable but init's UPSERT flips failed→pending, so the
            // only way forward is a fresh init. Treating it as RETRY wedged the job forever:
            // status kept answering 'failed' and RETRY never resets multipart progress.
            return MultipartStatusReconciliation.Stop(
                StepResult(StepStatus.REINITIALIZE, priorProgress, "multipart_not_initialized"),
            )
        }
        if (status != "pending") {
            return MultipartStatusReconciliation.Stop(
                StepResult(StepStatus.RETRY, priorProgress, "multipart_status_invalid"),
            )
        }

        val sizeBytes = payload.sizeBytes
        val partSize = payload.partSizeBytes
        val partCount = payload.partCount
        if (
            sizeBytes == null ||
            partSize == null ||
            partCount == null ||
            sizeBytes <= 0L ||
            partSize <= 0L ||
            partCount <= 0
        ) {
            return MultipartStatusReconciliation.Stop(
                StepResult(StepStatus.RETRY, priorProgress, "multipart_status_invalid"),
            )
        }
        val expectedPartCount = ((snapshotSize + partSize - 1L) / partSize).toInt()
        if (
            sizeBytes != snapshotSize ||
            expectedPartCount != partCount
        ) {
            return MultipartStatusReconciliation.Stop(
                StepResult(StepStatus.REINITIALIZE, priorProgress, "multipart_contract_changed"),
            )
        }
        if (
            priorProgress.partSizeBytes != partSize ||
            priorProgress.partCount != partCount ||
            priorProgress.completedParts.any { (number, etag) ->
                number !in 1..partCount || etag.isBlank()
            }
        ) {
            return MultipartStatusReconciliation.Stop(
                StepResult(StepStatus.REINITIALIZE, priorProgress, "multipart_contract_changed"),
            )
        }

        val uploadedParts = payload.uploadedParts
            ?: return MultipartStatusReconciliation.Stop(
                StepResult(StepStatus.RETRY, priorProgress, "multipart_status_invalid"),
            )
        val authoritativeParts = LinkedHashMap<Int, String>()
        for ((number, etag) in uploadedParts) {
            if (number !in 1..partCount || etag.isBlank()) {
                return MultipartStatusReconciliation.Stop(
                    StepResult(StepStatus.RETRY, priorProgress, "multipart_status_invalid"),
                )
            }
            authoritativeParts[number] = etag
        }
        return MultipartStatusReconciliation.Ready(
            MultipartProgress(partSize, partCount, authoritativeParts),
        )
    }

    private fun multipartStatusPayload(response: JSONObject): MultipartStatusPayload {
        val uploaded = response.optJSONArray("uploaded_parts")?.let { array ->
            val parts = LinkedHashMap<Int, String>()
            for (index in 0 until array.length()) {
                val item = array.optJSONObject(index) ?: return@let null
                val number = item.optInt("part_number", 0)
                val etag = item.optString("etag", "")
                if (number <= 0 || etag.isBlank()) return@let null
                parts[number] = etag
            }
            parts
        }
        return MultipartStatusPayload(
            status = response.optString("status", ""),
            sizeBytes = response.optLong("size_bytes").takeIf { response.has("size_bytes") },
            partSizeBytes = response.optLong("part_size_bytes").takeIf {
                response.has("part_size_bytes")
            },
            partCount = response.optInt("part_count").takeIf { response.has("part_count") },
            uploadedParts = uploaded,
        )
    }

    private fun normalizedErrorCode(value: String?): String? = value
        ?.trim()
        ?.lowercase(Locale.US)
        ?.takeIf { it.matches(Regex("[a-z0-9_]{1,64}")) }

    /** Purely observable snapshot gate, exposed internally for regression tests. */
    internal fun stableSnapshot(
        file: File,
        candidateModifiedAtMs: Long,
        nowMs: Long = System.currentTimeMillis(),
    ): FileSnapshot? {
        if (!file.exists() || !file.isFile) return null
        val size = file.length()
        if (size <= 0L) return null
        val fileModified = file.lastModified().takeIf { it > 0L }
        val effectiveModified = fileModified ?: candidateModifiedAtMs.takeIf { it > 0L } ?: return null
        if (effectiveModified > nowMs - MIN_STABLE_FILE_AGE_MS) return null
        return FileSnapshot(size, fileModified)
    }

    internal fun unchanged(file: File, snapshot: FileSnapshot): Boolean {
        if (!file.exists() || file.length() != snapshot.size) return false
        val expectedModified = snapshot.modifiedAtMs
        return expectedModified == null || file.lastModified() == expectedModified
    }

    /**
     * Copies one MediaStore-only recording into an immutable app-cache snapshot for the Flutter
     * foreground uploader. Android 10 cannot reliably open the synthetic raw path returned by
     * MediaStore, while a regulated tenant's per-call disclosure proof only exists in Flutter.
     *
     * The source must already be old/stable, must match the scanner's expected size, and is checked
     * twice after the copy. A changing OEM file is rejected and retried on the next sync pass.
     */
    fun materializeContentUri(
        context: Context,
        rawUri: String,
        fileName: String,
        expectedSize: Long,
        fallbackModifiedAtMs: Long,
        nowMs: Long = System.currentTimeMillis(),
    ): String? {
        val uri = try {
            Uri.parse(rawUri)
        } catch (_: Exception) {
            return null
        }
        if (uri.scheme != "content") return null

        val first = contentSnapshot(context, rawUri, fallbackModifiedAtMs) ?: return null
        val effectiveModified = first.modifiedAtMs ?: return null
        if (
            first.size <= 0L ||
            first.size > CallSyncPolicy.MAX_RECORDING_BYTES ||
            (expectedSize > 0L && first.size != expectedSize) ||
            effectiveModified > nowMs - MIN_STABLE_FILE_AGE_MS
        ) {
            return null
        }

        val directory = File(context.cacheDir, MATERIALIZED_CACHE_DIR)
        if ((!directory.exists() && !directory.mkdirs()) || !directory.isDirectory) return null
        pruneMaterializedCache(directory, nowMs)

        val safeName = File(fileName).name
            .replace(Regex("[^A-Za-z0-9._-]"), "_")
            .takeLast(96)
            .ifEmpty { "recording.bin" }
        var temp: File? = null
        var keep = false
        return try {
            // Encode cache creation time in the name. We later preserve the SOURCE mtime on the
            // file for Flutter's stability gate, so lastModified cannot safely drive TTL pruning.
            val outputFile = File.createTempFile("call_${nowMs}_", "_$safeName", directory)
            temp = outputFile
            val input = context.contentResolver.openInputStream(uri) ?: return null
            var copied = 0L
            input.use { source ->
                FileOutputStream(outputFile).use { output ->
                    val buffer = ByteArray(IO_BUFFER)
                    while (true) {
                        val read = source.read(buffer)
                        if (read < 0) break
                        if (read == 0) continue
                        copied += read
                        if (copied > first.size || copied > CallSyncPolicy.MAX_RECORDING_BYTES) {
                            return null
                        }
                        output.write(buffer, 0, read)
                    }
                    output.flush()
                    output.fd.sync()
                }
            }
            if (copied != first.size || outputFile.length() != first.size) return null
            if (!contentUnchanged(context, rawUri, fallbackModifiedAtMs, first)) return null
            try {
                Thread.sleep(FINAL_STABILITY_RECHECK_MS)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
                return null
            }
            if (!contentUnchanged(context, rawUri, fallbackModifiedAtMs, first)) return null
            // Flutter applies its own age/size stability gate before presign. Preserve the source
            // modification time so this already-verified snapshot is not mistaken for a new file.
            if (!outputFile.setLastModified(effectiveModified)) return null
            keep = true
            outputFile.canonicalPath
        } catch (_: Exception) {
            null
        } finally {
            if (!keep) temp?.delete()
        }
    }

    /** Deletes only files created by [materializeContentUri], never an arbitrary caller path. */
    fun releaseMaterializedRecording(context: Context, rawPath: String?): Boolean {
        if (rawPath.isNullOrBlank()) return false
        return try {
            val directory = File(context.cacheDir, MATERIALIZED_CACHE_DIR).canonicalFile
            val candidate = File(rawPath).canonicalFile
            if (candidate.parentFile != directory) return false
            !candidate.exists() || candidate.delete()
        } catch (_: Exception) {
            false
        }
    }

    private fun pruneMaterializedCache(directory: File, nowMs: Long) {
        directory.listFiles()?.forEach { file ->
            val createdAt = file.name
                .removePrefix("call_")
                .substringBefore('_')
                .toLongOrNull()
                ?: file.lastModified()
            if (file.isFile && createdAt < nowMs - MATERIALIZED_CACHE_TTL_MS) {
                file.delete()
            }
        }
    }

    private fun contentUnchanged(
        context: Context,
        rawUri: String,
        fallbackModifiedAtMs: Long,
        snapshot: FileSnapshot,
    ): Boolean {
        val current = contentSnapshot(context, rawUri, fallbackModifiedAtMs) ?: return false
        return current.size == snapshot.size && current.modifiedAtMs == snapshot.modifiedAtMs
    }

    // True only when the SOURCE is provably gone: the raw path does not exist, or the content
    // provider answers with zero rows. Query failures and exceptions are NOT "missing" — a
    // provider flake or an unmounted SD card must stay a plain retry, never a declared loss.
    private fun sourceMissing(context: Context, rec: FilesystemScanner.RecordingCandidate): Boolean {
        val contentUri = rec.contentUri?.takeIf { it.isNotBlank() }
        if (contentUri == null) {
            return try {
                !File(rec.path).exists()
            } catch (_: Exception) {
                false
            }
        }
        val uri = try {
            Uri.parse(contentUri)
        } catch (_: Exception) {
            return false
        }
        return try {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)
                ?.use { !it.moveToFirst() } ?: false
        } catch (_: Exception) {
            false
        }
    }

    private fun stableSnapshot(
        context: Context,
        rec: FilesystemScanner.RecordingCandidate,
        nowMs: Long = System.currentTimeMillis(),
    ): FileSnapshot? {
        val contentUri = rec.contentUri?.takeIf { it.isNotBlank() }
        if (contentUri == null) return stableSnapshot(File(rec.path), rec.modifiedAtMs, nowMs)
        val snapshot = contentSnapshot(context, contentUri, rec.modifiedAtMs) ?: return null
        val effectiveModified = snapshot.modifiedAtMs ?: rec.modifiedAtMs.takeIf { it > 0L } ?: return null
        if (snapshot.size <= 0L || effectiveModified > nowMs - MIN_STABLE_FILE_AGE_MS) return null
        return snapshot
    }

    private fun contentSnapshot(
        context: Context,
        rawUri: String,
        fallbackModifiedAtMs: Long,
    ): FileSnapshot? {
        val uri = try {
            Uri.parse(rawUri)
        } catch (_: Exception) {
            return null
        }
        val isDocument = try {
            DocumentsContract.isDocumentUri(context, uri)
        } catch (_: Exception) {
            false
        }
        val modifiedColumn = if (isDocument) {
            DocumentsContract.Document.COLUMN_LAST_MODIFIED
        } else {
            MediaStore.MediaColumns.DATE_MODIFIED
        }
        try {
            context.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.SIZE, modifiedColumn),
                null,
                null,
                null,
            )?.use { cursor ->
                if (!cursor.moveToFirst()) return@use null
                val sizeCol = cursor.getColumnIndex(OpenableColumns.SIZE)
                val modifiedCol = cursor.getColumnIndex(modifiedColumn)
                val size = if (sizeCol >= 0 && !cursor.isNull(sizeCol)) cursor.getLong(sizeCol) else 0L
                val modified = if (modifiedCol >= 0 && !cursor.isNull(modifiedCol)) {
                    cursor.getLong(modifiedCol).takeIf { it > 0L }?.let {
                        if (isDocument) it else it * 1000L
                    }
                } else {
                    null
                }
                if (size > 0L) {
                    return FileSnapshot(size, modified ?: fallbackModifiedAtMs.takeIf { it > 0L })
                }
            }
        } catch (error: SecurityException) {
            throw error
        } catch (_: Exception) {}

        // A few OEM DocumentsProviders reject COLUMN_LAST_MODIFIED even though they expose a
        // readable stream. Retry the universally supported size column before giving up.
        return try {
            context.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.SIZE),
                null,
                null,
                null,
            )?.use { cursor ->
                if (!cursor.moveToFirst()) return@use null
                val sizeCol = cursor.getColumnIndex(OpenableColumns.SIZE)
                val size = if (sizeCol >= 0 && !cursor.isNull(sizeCol)) cursor.getLong(sizeCol) else 0L
                if (size > 0L) FileSnapshot(size, fallbackModifiedAtMs.takeIf { it > 0L }) else null
            }
        } catch (error: SecurityException) {
            throw error
        } catch (_: Exception) {
            null
        }
    }

    private fun unchanged(
        context: Context,
        rec: FilesystemScanner.RecordingCandidate,
        snapshot: FileSnapshot,
    ): Boolean {
        val contentUri = rec.contentUri?.takeIf { it.isNotBlank() }
        if (contentUri == null) return unchanged(File(rec.path), snapshot)
        val current = contentSnapshot(context, contentUri, rec.modifiedAtMs) ?: return false
        return current.size == snapshot.size &&
            (snapshot.modifiedAtMs == null || current.modifiedAtMs == snapshot.modifiedAtMs)
    }

    private fun finallyStable(
        context: Context,
        rec: FilesystemScanner.RecordingCandidate,
        snapshot: FileSnapshot,
        continueCheck: () -> Boolean,
    ): Boolean {
        if (!continueCheck() || !unchanged(context, rec, snapshot)) return false
        try {
            Thread.sleep(FINAL_STABILITY_RECHECK_MS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            return false
        }
        return continueCheck() && unchanged(context, rec, snapshot)
    }

    private fun uploadSinglePut(
        context: Context,
        root: String,
        token: String,
        callId: String,
        snapshot: FileSnapshot,
        rec: FilesystemScanner.RecordingCandidate,
        contentType: String,
        disclosure: Disclosure,
        priorProgress: MultipartProgress?,
        continueCheck: () -> Boolean,
    ): StepResult {
        if (!continueCheck()) return StepResult(StepStatus.RETRY, priorProgress, "cancelled")
        val presign = when (val response = postJson(
            "$root/v1/calls/$callId/recording/upload-url",
            token,
            presignBody(rec, snapshot.size, contentType, disclosure),
        )) {
            is JsonHttpResult.Success -> response.body
            is JsonHttpResult.Classified -> return stepResultForClassification(response.classification, priorProgress)
        }
        if (!continueCheck() || !unchanged(context, rec, snapshot)) {
            return StepResult(StepStatus.RETRY, priorProgress, "file_changed")
        }
        val uploadUrl = presign.optString("upload_url", "")
        if (uploadUrl.isEmpty()) {
            return StepResult(StepStatus.RETRY, priorProgress, "upload_url_invalid")
        }
        if (!putWhole(context, uploadUrl, contentType, rec, snapshot.size)) {
            return StepResult(StepStatus.RETRY, priorProgress, "single_put_failed")
        }
        // An OEM recorder that appended during the PUT must never have its prefix confirmed active.
        if (!finallyStable(context, rec, snapshot, continueCheck)) {
            return StepResult(StepStatus.RETRY, priorProgress, "file_changed")
        }
        val confirm = when (val response = postJson(
            "$root/v1/calls/$callId/recording/confirm",
            token,
            JSONObject(),
        )) {
            is JsonHttpResult.Success -> response.body
            is JsonHttpResult.Classified -> return stepResultForClassification(response.classification, priorProgress)
        }
        return if (confirm.optString("status", "") == "active") {
            StepResult(StepStatus.COMPLETE)
        } else {
            StepResult(StepStatus.RETRY, priorProgress, "recording_confirm_pending")
        }
    }

    private fun uploadMultipart(
        context: Context,
        root: String,
        token: String,
        callId: String,
        snapshot: FileSnapshot,
        rec: FilesystemScanner.RecordingCandidate,
        contentType: String,
        disclosure: Disclosure,
        continueCheck: () -> Boolean,
    ): Boolean {
        if (!continueCheck()) return false
        val init = postJson(
            "$root/v1/calls/$callId/recording/multipart/init",
            token,
            presignBody(rec, snapshot.size, contentType, disclosure),
        ).successBodyOrNull() ?: return false
        val partSize = init.optLong("part_size_bytes", 0L)
        val partCount = init.optInt("part_count", 0)
        if (partSize <= 0L || partCount <= 0) return false

        val parts = JSONArray()
        for (partNumber in 1..partCount) {
            if (!continueCheck() || !unchanged(context, rec, snapshot)) return false
            val partUrl = postJson(
                "$root/v1/calls/$callId/recording/multipart/part-url",
                token,
                JSONObject().put("part_number", partNumber),
            ).successBodyOrNull() ?: return false
            val uploadUrl = partUrl.optString("upload_url", "")
            if (uploadUrl.isEmpty()) return false
            val start = (partNumber - 1).toLong() * partSize
            val length = minOf(partSize, snapshot.size - start)
            if (length <= 0L) return false
            val etag = putPart(context, uploadUrl, contentType, rec, start, length) ?: return false
            parts.put(JSONObject().put("part_number", partNumber).put("etag", etag))
        }
        if (!finallyStable(context, rec, snapshot, continueCheck)) return false
        val complete = postJson(
            "$root/v1/calls/$callId/recording/multipart/complete",
            token,
            JSONObject().put("parts", parts),
        ).successBodyOrNull() ?: return false
        return complete.optString("status", "") == "active"
    }

    private fun uploadMultipartStep(
        context: Context,
        root: String,
        token: String,
        callId: String,
        snapshot: FileSnapshot,
        rec: FilesystemScanner.RecordingCandidate,
        contentType: String,
        disclosure: Disclosure,
        priorProgress: MultipartProgress?,
        persistProgress: (MultipartProgress) -> Boolean,
        continueCheck: () -> Boolean,
        maxPartsPerRun: Int,
    ): StepResult {
        var progress = priorProgress
        if (progress != null) {
            if (!continueCheck()) return StepResult(StepStatus.RETRY, progress, "cancelled")
            val savedProgress = progress
            val statusBody = when (val response = getJson(
                "$root/v1/calls/$callId/recording/multipart/status",
                token,
            )) {
                is JsonHttpResult.Success -> response.body
                is JsonHttpResult.Classified -> {
                    return stepResultForClassification(response.classification, savedProgress)
                }
            }
            when (val reconciliation = reconcileMultipartStatus(statusBody, savedProgress, snapshot.size)) {
                is MultipartStatusReconciliation.Stop -> return reconciliation.step
                is MultipartStatusReconciliation.Ready -> {
                    // Persist the authoritative list before another PUT. If the process dies now,
                    // stale local-only ETags stay removed and are safely uploaded again next run.
                    if (!persistProgress(reconciliation.progress)) {
                        return StepResult(
                            StepStatus.RETRY,
                            savedProgress,
                            "multipart_state_write_failed",
                        )
                    }
                    progress = reconciliation.progress
                }
            }
        }
        if (progress == null) {
            val init = when (val response = postJson(
                "$root/v1/calls/$callId/recording/multipart/init",
                token,
                presignBody(rec, snapshot.size, contentType, disclosure),
            )) {
                is JsonHttpResult.Success -> response.body
                is JsonHttpResult.Classified -> return stepResultForClassification(response.classification)
            }
            val partSize = init.optLong("part_size_bytes", 0L)
            val partCount = init.optInt("part_count", 0)
            if (partSize <= 0L || partCount <= 0) {
                return StepResult(StepStatus.RETRY, reason = "multipart_init_invalid")
            }
            progress = MultipartProgress(partSize, partCount, uploadedParts(init))
            if (!persistProgress(progress)) {
                return StepResult(StepStatus.RETRY, progress, "multipart_state_write_failed")
            }
        }

        var activeProgress = checkNotNull(progress)
        val completed = LinkedHashMap(activeProgress.completedParts)
        var uploadedThisRun = 0
        for (partNumber in 1..activeProgress.partCount) {
            if (completed.containsKey(partNumber)) continue
            if (uploadedThisRun >= maxPartsPerRun.coerceAtLeast(1)) break
            if (!continueCheck() || !unchanged(context, rec, snapshot)) {
                return StepResult(StepStatus.RETRY, activeProgress.copy(completedParts = completed), "cancelled")
            }
            val currentProgress = activeProgress.copy(completedParts = completed)
            val partUrl = when (val response = postJson(
                "$root/v1/calls/$callId/recording/multipart/part-url",
                token,
                JSONObject().put("part_number", partNumber),
            )) {
                is JsonHttpResult.Success -> response.body
                is JsonHttpResult.Classified -> return stepResultForClassification(response.classification, currentProgress)
            }
            val uploadUrl = partUrl.optString("upload_url", "")
            if (uploadUrl.isEmpty()) {
                return StepResult(StepStatus.RETRY, activeProgress.copy(completedParts = completed), "part_url_invalid")
            }
            val start = (partNumber - 1).toLong() * activeProgress.partSizeBytes
            val length = minOf(activeProgress.partSizeBytes, snapshot.size - start)
            if (length <= 0L) return StepResult(StepStatus.TERMINAL, activeProgress, "multipart_bounds")
            val etag = putPart(context, uploadUrl, contentType, rec, start, length)
                ?: return StepResult(StepStatus.RETRY, activeProgress.copy(completedParts = completed), "part_upload_failed")
            completed[partNumber] = etag
            activeProgress = activeProgress.copy(completedParts = completed.toMap())
            if (!persistProgress(activeProgress)) {
                return StepResult(StepStatus.RETRY, activeProgress, "multipart_state_write_failed")
            }
            uploadedThisRun += 1
        }

        if (completed.size < activeProgress.partCount) {
            return StepResult(StepStatus.IN_PROGRESS, activeProgress.copy(completedParts = completed))
        }
        if (!finallyStable(context, rec, snapshot, continueCheck)) {
            return StepResult(StepStatus.RETRY, activeProgress, "file_changed")
        }
        val parts = JSONArray()
        completed.toSortedMap().forEach { (number, etag) ->
            parts.put(JSONObject().put("part_number", number).put("etag", etag))
        }
        val complete = when (val response = postJson(
            "$root/v1/calls/$callId/recording/multipart/complete",
            token,
            JSONObject().put("parts", parts),
        )) {
            is JsonHttpResult.Success -> response.body
            is JsonHttpResult.Classified -> return stepResultForClassification(response.classification, activeProgress)
        }
        return if (complete.optString("status", "") == "active") {
            StepResult(StepStatus.COMPLETE)
        } else {
            StepResult(StepStatus.RETRY, activeProgress, "multipart_complete_pending")
        }
    }

    private fun presignBody(
        rec: FilesystemScanner.RecordingCandidate,
        size: Long,
        contentType: String,
        disclosure: Disclosure,
    ): JSONObject {
        val body = JSONObject()
            .put(
                "file_name",
                CallSyncPolicy.clampUtf16(rec.fileName, CallSyncPolicy.MAX_FILE_NAME_LENGTH),
            )
            .put(
                "content_type",
                CallSyncPolicy.clampUtf16(contentType, CallSyncPolicy.MAX_MIME_TYPE_LENGTH),
            )
            .put("size_bytes", size)
            .put("disclosure_language", if (disclosure.language == "hi") "hi" else "en")
        rec.durationMs
            ?.coerceIn(0L, CallSyncPolicy.MAX_RECORDING_DURATION_MS)
            ?.let { body.put("duration_ms", it) }
        if (disclosure.preambleVersion.isNotEmpty()) {
            body.put(
                "disclosure_preamble_version",
                CallSyncPolicy.clampUtf16(disclosure.preambleVersion, 80),
            )
            body.put("disclosure_accepted_at", disclosure.acceptedAtIso)
        }
        return body
    }

    internal fun stepResultForClassification(
        classification: HttpClassification,
        progress: MultipartProgress? = null,
    ): StepResult = when (classification.disposition) {
        HttpDisposition.SUCCESS -> StepResult(
            StepStatus.RETRY,
            progress,
            "recording_response_invalid",
        )
        HttpDisposition.COMPLETE -> StepResult(StepStatus.COMPLETE)
        HttpDisposition.RETRY -> StepResult(
            StepStatus.RETRY,
            progress,
            classification.reason ?: "recording_retry",
            classification.retryAfterMs,
        )
        HttpDisposition.REINITIALIZE -> StepResult(
            StepStatus.REINITIALIZE,
            progress,
            classification.reason ?: "recording_reinitialize",
            classification.retryAfterMs,
        )
        HttpDisposition.AUTH_DEAD -> StepResult(
            StepStatus.AUTH_DEAD,
            progress,
            classification.reason ?: "auth_dead",
        )
        HttpDisposition.TERMINAL -> StepResult(
            StepStatus.TERMINAL,
            progress,
            classification.reason ?: "recording_terminal",
        )
    }

    private fun JsonHttpResult.successBodyOrNull(): JSONObject? =
        (this as? JsonHttpResult.Success)?.body

    private fun uploadedParts(response: JSONObject): Map<Int, String> {
        val parts = LinkedHashMap<Int, String>()
        val array = response.optJSONArray("uploaded_parts") ?: return parts
        for (index in 0 until array.length()) {
            val item = array.optJSONObject(index) ?: continue
            val number = item.optInt("part_number", 0)
            val etag = item.optString("etag", "")
            if (number > 0 && etag.isNotEmpty()) parts[number] = etag
        }
        return parts
    }

    private fun putWhole(
        context: Context,
        url: String,
        contentType: String,
        rec: FilesystemScanner.RecordingCandidate,
        expectedSize: Long,
    ): Boolean {
        var connection: HttpURLConnection? = null
        return try {
            connection = (URL(url).openConnection() as HttpURLConnection).apply {
                requestMethod = "PUT"
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                doOutput = true
                setRequestProperty("Content-Type", contentType)
                setFixedLengthStreamingMode(expectedSize)
            }
            openInput(context, rec)?.use { input ->
                connection.outputStream.use { output ->
                    val buffer = ByteArray(IO_BUFFER)
                    var remaining = expectedSize
                    while (remaining > 0L) {
                        val read = input.read(buffer, 0, minOf(buffer.size.toLong(), remaining).toInt())
                        if (read <= 0) return false
                        output.write(buffer, 0, read)
                        remaining -= read
                    }
                }
            } ?: return false
            connection.responseCode in 200..299
        } catch (error: SecurityException) {
            throw error
        } catch (_: Exception) {
            false
        } finally {
            connection?.disconnect()
        }
    }

    private fun putPart(
        context: Context,
        url: String,
        contentType: String,
        rec: FilesystemScanner.RecordingCandidate,
        start: Long,
        length: Long,
    ): String? {
        var connection: HttpURLConnection? = null
        return try {
            connection = (URL(url).openConnection() as HttpURLConnection).apply {
                requestMethod = "PUT"
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                doOutput = true
                setRequestProperty("Content-Type", contentType)
                setFixedLengthStreamingMode(length)
            }
            openInputAt(context, rec, start)?.use { input ->
                val buffer = ByteArray(IO_BUFFER)
                var remaining = length
                connection.outputStream.use { output ->
                    while (remaining > 0L) {
                        val read = input.read(buffer, 0, minOf(buffer.size.toLong(), remaining).toInt())
                        if (read <= 0) return null
                        output.write(buffer, 0, read)
                        remaining -= read
                    }
                }
            } ?: return null
            if (connection.responseCode !in 200..299) return null
            connection.getHeaderField("ETag") ?: connection.getHeaderField("etag")
        } catch (error: SecurityException) {
            throw error
        } catch (_: Exception) {
            null
        } finally {
            connection?.disconnect()
        }
    }

    private fun openInput(
        context: Context,
        rec: FilesystemScanner.RecordingCandidate,
    ): InputStream? = try {
        rec.contentUri?.takeIf { it.isNotBlank() }?.let {
            context.contentResolver.openInputStream(Uri.parse(it))
        } ?: File(rec.path).inputStream()
    } catch (error: SecurityException) {
        throw error
    } catch (_: Exception) {
        null
    }

    /**
     * A stream already positioned at [start] — SEEK, never read-and-discard (fix 23-Jul-2026).
     * The old per-part flow re-opened the source and [skipFully]-discarded every preceding
     * byte, so part N of a multipart upload wasted (N-1)×partSize of local reads — O(N²)
     * across a large recording. MediaStore/SAF back their content URIs with regular files,
     * so `FileChannel.position()` lands in O(1); a provider that genuinely cannot seek falls
     * back to the old skip (correct, just slower). The returned stream owns the file
     * descriptor — closing it releases everything.
     */
    private fun openInputAt(
        context: Context,
        rec: FilesystemScanner.RecordingCandidate,
        start: Long,
    ): InputStream? {
        if (start <= 0L) return openInput(context, rec)
        val uriText = rec.contentUri?.takeIf { it.isNotBlank() }
        try {
            if (uriText == null) {
                val stream = File(rec.path).inputStream()
                return try {
                    stream.channel.position(start)
                    stream
                } catch (_: Exception) {
                    stream.close()
                    fallbackSkip(context, rec, start)
                }
            }
            val pfd = context.contentResolver.openFileDescriptor(Uri.parse(uriText), "r")
                ?: return fallbackSkip(context, rec, start)
            val stream = object : FileInputStream(pfd.fileDescriptor) {
                override fun close() {
                    try {
                        super.close()
                    } finally {
                        pfd.close()
                    }
                }
            }
            return try {
                stream.channel.position(start)
                stream
            } catch (_: Exception) {
                stream.close()
                fallbackSkip(context, rec, start)
            }
        } catch (error: SecurityException) {
            throw error
        } catch (_: Exception) {
            return fallbackSkip(context, rec, start)
        }
    }

    private fun fallbackSkip(
        context: Context,
        rec: FilesystemScanner.RecordingCandidate,
        start: Long,
    ): InputStream? {
        val stream = openInput(context, rec) ?: return null
        if (skipFully(stream, start)) return stream
        try {
            stream.close()
        } catch (_: Exception) {}
        return null
    }

    private fun skipFully(input: InputStream, byteCount: Long): Boolean {
        var remaining = byteCount
        val discard = ByteArray(IO_BUFFER)
        while (remaining > 0L) {
            val skipped = input.skip(remaining)
            if (skipped > 0L) {
                remaining -= skipped
                continue
            }
            val read = input.read(discard, 0, minOf(discard.size.toLong(), remaining).toInt())
            if (read <= 0) return false
            remaining -= read
        }
        return true
    }

    private fun postJson(url: String, token: String, body: JSONObject): JsonHttpResult {
        var connection: HttpURLConnection? = null
        return try {
            connection = (URL(url).openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                doOutput = true
                setRequestProperty("Content-Type", "application/json")
                setRequestProperty("Authorization", "Bearer $token")
            }
            connection.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
            readJsonResponse(connection)
        } catch (_: Exception) {
            networkFailure()
        } finally {
            connection?.disconnect()
        }
    }

    private fun getJson(url: String, token: String): JsonHttpResult {
        var connection: HttpURLConnection? = null
        return try {
            connection = (URL(url).openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                setRequestProperty("Authorization", "Bearer $token")
            }
            readJsonResponse(connection)
        } catch (_: Exception) {
            networkFailure()
        } finally {
            connection?.disconnect()
        }
    }

    private fun readJsonResponse(connection: HttpURLConnection): JsonHttpResult {
        val statusCode = connection.responseCode
        if (statusCode !in 200..299) {
            val errorText = try {
                connection.errorStream?.bufferedReader()?.use { it.readText() }
            } catch (_: Exception) {
                null
            }
            val errorCode = try {
                errorText
                    ?.takeIf { it.isNotBlank() }
                    ?.let { JSONObject(it).optString("error", "") }
            } catch (_: Exception) {
                null
            }
            return JsonHttpResult.Classified(
                classifyHttpResponse(
                    statusCode,
                    errorCode,
                    CallSyncPolicy.retryAfterMillis(connection.getHeaderField("Retry-After")),
                ),
            )
        }
        val text = connection.inputStream.bufferedReader().use { it.readText() }
        val response = try {
            if (text.isEmpty()) JSONObject() else JSONObject(text)
        } catch (_: Exception) {
            return JsonHttpResult.Classified(
                HttpClassification(HttpDisposition.RETRY, "recording_response_invalid"),
            )
        }
        return JsonHttpResult.Success(response)
    }

    private fun networkFailure(): JsonHttpResult = JsonHttpResult.Classified(
        HttpClassification(HttpDisposition.RETRY, "recording_network"),
    )
}
