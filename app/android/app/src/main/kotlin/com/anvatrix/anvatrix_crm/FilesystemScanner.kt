package com.anvatrix.anvatrix_crm

import android.content.ContentUris
import android.content.ContentResolver
import android.content.Context
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.DocumentsContract
import android.provider.MediaStore
import java.io.File
import java.util.Calendar
import java.util.ArrayDeque
import java.util.Locale
import java.util.PriorityQueue
import kotlin.math.abs

object FilesystemScanner {
    // A filename timestamp is the call START or END → match it to either bound.
    private const val FILENAME_WINDOW_MS = 180_000L
    // A file's last-modified time is ≈ the call END, or MediaStore index time (often later).
    // Some recorders instead stamp it near the start, so we accept the mtime ANYWHERE inside the
    // call's span ± this grace — works whichever convention the OEM uses (same device, no clock skew).
    private const val MTIME_GRACE_MS = 300_000L
    private const val MAX_RAW_FILES = 1_500
    private const val MAX_DEPTH = 4
    private const val MAX_SAF_DEPTH = 12
    private const val QUERY_PAGE_SIZE = 500
    // Do not offer a file while an OEM recorder may still be appending/finalising it. The native
    // uploader re-checks the same snapshot immediately before confirm as the second safety net.
    private const val MIN_STABLE_FILE_AGE_MS = 8_000L
    private const val MIN_CALL_FINALIZATION_DELAY_MS = 8_000L
    // Recording may include ring/setup that CallLog DURATION (talk) omits.
    private const val RING_SLACK_MS = 180_000L
    // When two same-number calls are almost equally plausible, skipping is safer than associating
    // one customer's audio with the other call.
    private const val NUMBERED_AMBIGUITY_MARGIN_MS = 5_000L
    // Time-only (numberless) files: outgoing ring a recorder may include on top of talk time.
    private const val TIME_ONLY_RING_SLACK_MS = 90_000L
    // Personal-SIM competitor keys; never a real call key (those are dc_/dcv2_ hashes or indexes).
    private const val COMPETITOR_KEY_PREFIX = "\u0000competitor:"
    // Background discovery aligns with the durable 30-day waiting-for-file window. A foreground
    // caller that explicitly passes a six-month floor still retains that wider reconciliation.
    // The floor also protects filename-time matches when MediaStore mtime changed after a move.
    private const val RECORDING_LOOKBACK_MS = 30L * 24 * 60 * 60 * 1000

    // Extensions we accept AND the backend's ALLOWED_RECORDING_TYPES can ingest (amr/m4a/wav/mp3 +
    // 3gp/aac — common OEM call-recorder outputs). An ext outside this set is never offered, so the
    // upload-url request can't 400 on `unsupported_media_type`.
    private val audioExtensions = setOf("amr", "m4a", "wav", "mp3", "3gp", "aac", "ogg")

    data class RecordingCandidate(
        val path: String,
        val fileName: String,
        val sourceRoot: String,
        val timestampMs: Long,
        // true  → [timestampMs] was parsed from the filename (= call START).
        // false → it is the file's last-modified time (≈ call END), the universal fallback.
        val fromFilenameTime: Boolean,
        // The dialled number IF the filename carried one; null when the name has no number (then we
        // fall back to a time-only match).
        val counterpartNumber: String?,
        val durationMs: Long?,
        val sizeBytes: Long,
        val mimeType: String,
        /** Actual filesystem/MediaStore modification time, independent of filename timestamp. */
        val modifiedAtMs: Long = timestampMs,
        /** Numberless audio may use time-only matching only with call-recorder provenance. */
        val timeOnlyMatchAllowed: Boolean = true,
        /** Stable MediaStore handle used on scoped-storage devices where the raw DATA path is unreadable. */
        val contentUri: String? = null,
    ) {
        fun toMap(deltaMs: Long): Map<String, Any?> = mapOf(
            "path" to path,
            "fileName" to fileName,
            "sourceRoot" to sourceRoot,
            "timestampMs" to timestampMs,
            "counterpartNumber" to counterpartNumber,
            "durationMs" to durationMs,
            "sizeBytes" to sizeBytes,
            "mimeType" to mimeType,
            "matchedDeltaMs" to deltaMs,
            "contentUri" to contentUri,
        )

        fun isStable(nowMs: Long = System.currentTimeMillis()): Boolean =
            sizeBytes > 0L && modifiedAtMs > 0L && modifiedAtMs <= nowMs - MIN_STABLE_FILE_AGE_MS
    }

    data class CallForMatching(
        val key: String,
        val number: String,
        val startMs: Long,
        val durationMs: Long,
        val startedAtMs: Long? = null,
        val endedAtMs: Long? = null,
    )

    private data class FileRef(val file: File, val sourceRoot: String, val rankMs: Long)

    fun scan(
        roots: List<String>,
        timeOnlyTrustedRoots: List<String> = roots,
    ): List<RecordingCandidate> {
        // FileTreeWalk order is OEM/filesystem dependent. Capping the walk as soon as it reaches
        // 1,500 can therefore retain the oldest recordings and completely miss today's file. Keep
        // a bounded newest-first heap, then pay the metadata-retriever cost only for those files.
        val newest = PriorityQueue<FileRef>(compareBy { it.rankMs })
        for (rootPath in roots) {
            val root = File(rootPath)
            if (!root.exists() || !root.isDirectory) continue
            try {
                root
                    .walkTopDown()
                    .maxDepth(MAX_DEPTH)
                    .onFail { _, _ -> }
                    .forEach { file ->
                        if (!file.isFile) return@forEach
                        val ext = file.extension.lowercase(Locale.US)
                        if (!audioExtensions.contains(ext)) return@forEach
                        val rank = parseTimestamp(file.nameWithoutExtension) ?: file.lastModified()
                        val ref = FileRef(file, root.absolutePath, rank)
                        if (newest.size < MAX_RAW_FILES) {
                            newest.add(ref)
                        } else if (rank > (newest.peek()?.rankMs ?: Long.MIN_VALUE)) {
                            newest.poll()
                            newest.add(ref)
                        }
                    }
            } catch (_: SecurityException) {
                continue
            } catch (_: Exception) {
                continue
            }
        }
        return newest
            .asSequence()
            .mapNotNull {
                parseFile(
                    it.file,
                    it.sourceRoot,
                    timeOnlyMatchAllowed(
                        it.file.absolutePath,
                        it.file.name,
                        timeOnlyTrustedRoots,
                    ),
                )
            }
            .sortedByDescending { it.timestampMs }
            .toList()
    }

    // Day 108 — recording discovery that works on ANY phone WITHOUT "All files access". Queries
    // [MediaStore] for audio under call-recording-ish folders (the media-read permission —
    // READ_MEDIA_AUDIO on 13+, READ_EXTERNAL_STORAGE on ≤12 — is enough, so MANAGE_EXTERNAL_STORAGE
    // is no longer required for the common case). The raw-file [scan] stays as an OPTIONAL power
    // path for the long tail (folders MediaStore doesn't index), used only when all-files access
    // happens to be granted. Both feed the SAME [bestMatch] engine; de-duped by absolute path.
    fun discover(
        context: Context,
        roots: List<String>,
        sinceMs: Long,
        useMediaStore: Boolean,
        useRawScan: Boolean,
        timeOnlyTrustedRoots: List<String> = roots,
        safTreeUri: String? = null,
    ): List<RecordingCandidate> {
        val byPath = LinkedHashMap<String, RecordingCandidate>()
        val mediaStoreCovered = HashSet<String>()
        if (useMediaStore) {
            for (c in scanViaMediaStore(context, sinceMs, roots, timeOnlyTrustedRoots)) {
                byPath[c.path] = mergeCandidate(byPath[c.path], c)
                mediaStoreCovered.add(coverageKey(c.fileName, c.sizeBytes))
            }
        }
        if (useRawScan) {
            for (c in scan(roots, timeOnlyTrustedRoots)) {
                // MediaStore duration/size can still be null/zero while indexing. Do not discard a
                // richer raw-file view of the same path; disclosure-gated recordings depend on it.
                byPath[c.path] = mergeCandidate(byPath[c.path], c)
            }
        }
        if (!safTreeUri.isNullOrBlank()) {
            // The SAF tree is a GAP-FILLER for files MediaStore did not index. A user-picked folder
            // is very often MediaStore-indexed anyway (e.g. Music/Recordings/Call Recordings), and
            // the SAF walk pays a per-file MediaMetadataRetriever duration read — on a phone with
            // thousands of recordings that alone runs for minutes, blowing the foreground scan
            // budget so EVERY match was discarded (observed: 4,201-file folder → "Recordings 0").
            // Skipping files MediaStore already returned keeps the SAF pass to the rare unindexed
            // remainder, so the whole discover() fits the budget with durations intact.
            for (c in scanViaSaf(context, safTreeUri, sinceMs, alreadyCovered = mediaStoreCovered)) {
                byPath[c.path] = mergeCandidate(byPath[c.path], c)
            }
        }
        return byPath.values.sortedByDescending { it.timestampMs }
    }

    private fun mergeCandidate(
        current: RecordingCandidate?,
        incoming: RecordingCandidate,
    ): RecordingCandidate {
        if (current == null) return incoming
        val preferred = when {
            current.fromFilenameTime && !incoming.fromFilenameTime -> current
            incoming.fromFilenameTime && !current.fromFilenameTime -> incoming
            else -> current
        }
        return preferred.copy(
            counterpartNumber = current.counterpartNumber ?: incoming.counterpartNumber,
            durationMs = listOfNotNull(current.durationMs, incoming.durationMs).maxOrNull(),
            sizeBytes = maxOf(current.sizeBytes, incoming.sizeBytes),
            modifiedAtMs = maxOf(current.modifiedAtMs, incoming.modifiedAtMs),
            mimeType = if (preferred.mimeType == "application/octet-stream") incoming.mimeType else preferred.mimeType,
            timeOnlyMatchAllowed = current.timeOnlyMatchAllowed || incoming.timeOnlyMatchAllowed,
            contentUri = current.contentUri ?: incoming.contentUri,
        )
    }

    // Cross-scanner identity for "same physical file": display name + byte size. MediaStore and
    // SAF report different path spellings (filesystem path vs content:// document URI) for one
    // file, so path can never be the dedupe key here. A 0-byte size never suppresses the SAF twin:
    // a half-indexed MediaStore row (size 0) keys differently from the SAF row's real size.
    private fun coverageKey(fileName: String, sizeBytes: Long): String =
        "${fileName.lowercase(Locale.US)}|$sizeBytes"

    // MediaStore audio modified on/after [sinceMs], restricted to call-recording-ish locations: a
    // path containing "/call" or "record" (covers Recordings/Call, MIUI/sound_recorder/call_rec,
    // CallRecord, PhoneRecord, Record/Call, …) OR sitting under an explicit OEM/user [roots] entry.
    // SQLite LIKE is case-insensitive for ASCII, so "%/call%" also matches "/Call". Metadata comes
    // straight from MediaStore columns (no per-file reads); the DATA path is what the uploader opens.
    fun scanViaMediaStore(
        context: Context,
        sinceMs: Long,
        roots: List<String>,
        timeOnlyTrustedRoots: List<String> = roots,
    ): List<RecordingCandidate> {
        val out = mutableListOf<RecordingCandidate>()
        val usesRelativePath = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q
        val pathColumn = if (usesRelativePath) {
            MediaStore.MediaColumns.RELATIVE_PATH
        } else {
            MediaStore.Audio.Media.DATA
        }
        val projection = arrayOf(
            MediaStore.Audio.Media._ID,
            pathColumn,
            MediaStore.Audio.Media.DISPLAY_NAME,
            MediaStore.Audio.Media.DATE_MODIFIED,
            MediaStore.Audio.Media.SIZE,
            MediaStore.Audio.Media.DURATION,
        )
        val likeClauses = mutableListOf<String>()
        val likeArgs = mutableListOf<String>()
        likeClauses.add("$pathColumn LIKE ?"); likeArgs.add("%call%")
        likeClauses.add("$pathColumn LIKE ?"); likeArgs.add("%record%")
        for (r in roots) {
            val clean = r.trim().trimEnd('/')
            if (clean.isEmpty()) continue
            val queryRoot = if (usesRelativePath) {
                clean.removePrefix("/storage/emulated/0").trim('/').let {
                    if (it.isEmpty()) "%" else "$it/%"
                }
            } else {
                "$clean/%"
            }
            likeClauses.add("$pathColumn LIKE ?"); likeArgs.add(queryRoot)
        }
        // Never search recordings over a window tighter than the call lookback (see RECORDING_LOOKBACK_MS):
        // the background worker passes a 1–2 day incremental `since`, but a recent call's recording may
        // carry an older mtime. DATE_MODIFIED is in epoch SECONDS.
        val floorMs = minOf(sinceMs, System.currentTimeMillis() - RECORDING_LOOKBACK_MS)
        val sinceSec = (floorMs / 1000L).coerceAtLeast(0L)
        val selection = "${MediaStore.Audio.Media.DATE_MODIFIED} >= ? AND (${likeClauses.joinToString(" OR ")})"
        val args = (listOf(sinceSec.toString()) + likeArgs).toTypedArray()
        val sortOrder = "${MediaStore.Audio.Media.DATE_MODIFIED} DESC, ${MediaStore.Audio.Media._ID} DESC"
        val seenIds = HashSet<Long>()
        fun consume(cursor: android.database.Cursor): Pair<Int, Int> {
            var rowCount = 0
            var addedCount = 0
            val idCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media._ID)
            val pathCol = cursor.getColumnIndexOrThrow(pathColumn)
            val nameCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.DISPLAY_NAME)
            val dateCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.DATE_MODIFIED)
            val sizeCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.SIZE)
            val durCol = cursor.getColumnIndex(MediaStore.Audio.Media.DURATION)
            while (cursor.moveToNext()) {
                rowCount += 1
                val id = cursor.getLong(idCol)
                if (!seenIds.add(id)) continue
                val storedPath = cursor.getString(pathCol)?.trim()
                if (storedPath.isNullOrEmpty()) continue
                val fallbackName = if (usesRelativePath) "recording" else File(storedPath).name
                val name = cursor.getString(nameCol)?.trim()?.ifEmpty { fallbackName } ?: fallbackName
                val path = if (usesRelativePath) {
                    "/storage/emulated/0/${storedPath.trim('/')}/$name"
                } else {
                    storedPath
                }
                val ext = name.substringAfterLast('.', "").lowercase(Locale.US)
                if (!audioExtensions.contains(ext)) continue
                val mtimeMs = cursor.getLong(dateCol) * 1000L
                val sizeBytes = cursor.getLong(sizeCol)
                val durationMs =
                    if (durCol >= 0 && !cursor.isNull(durCol)) cursor.getLong(durCol).takeIf { it > 0L } else null
                val contentUri = ContentUris.withAppendedId(
                    MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                    id,
                ).toString()
                buildCandidate(
                    path,
                    name,
                    File(path).parent ?: "",
                    mtimeMs,
                    sizeBytes,
                    durationMs,
                    timeOnlyMatchAllowed(path, name, timeOnlyTrustedRoots),
                    contentUri,
                )?.let {
                    out.add(it)
                    addedCount += 1
                }
            }
            return rowCount to addedCount
        }

        val resolver = context.contentResolver
        fun queryUnpaged() {
            resolver.query(
                MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                projection,
                selection,
                args,
                sortOrder,
            )?.use(::consume)
        }

        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                var offset = 0
                while (true) {
                    val queryArgs = Bundle().apply {
                        putString(ContentResolver.QUERY_ARG_SQL_SELECTION, selection)
                        putStringArray(ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS, args)
                        putStringArray(
                            ContentResolver.QUERY_ARG_SORT_COLUMNS,
                            arrayOf(MediaStore.Audio.Media.DATE_MODIFIED, MediaStore.Audio.Media._ID),
                        )
                        putInt(
                            ContentResolver.QUERY_ARG_SORT_DIRECTION,
                            ContentResolver.QUERY_SORT_DIRECTION_DESCENDING,
                        )
                        putInt(ContentResolver.QUERY_ARG_LIMIT, QUERY_PAGE_SIZE)
                        putInt(ContentResolver.QUERY_ARG_OFFSET, offset)
                    }
                    val counts = resolver.query(
                        MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                        projection,
                        queryArgs,
                        null,
                    )?.use(::consume) ?: break
                    // Providers may ignore LIMIT/OFFSET and return the full set. The seen-id gate
                    // makes that safe and prevents an infinite loop while still retaining all rows.
                    if (counts.first == 0 || counts.second == 0 || counts.first < QUERY_PAGE_SIZE) break
                    offset += counts.first
                }
            } else {
                queryUnpaged()
            }
        } catch (_: Exception) {
            // Some OEM MediaProviders reject structured query args. Fall back to one unbounded
            // cursor; seenIds de-duplicates any pages consumed before the rejection.
            try {
                queryUnpaged()
            } catch (_: Exception) {}
        }
        return out
    }

    /**
     * Walks a user-approved Storage Access Framework tree. The persisted URI permission is enough
     * for a headless worker after reboot; raw filesystem paths and all-files access are never used.
     * Each directory is paged where the DocumentsProvider supports paging, with a safe unpaged
     * fallback for OEM providers that ignore or reject structured query arguments.
     */
    fun scanViaSaf(
        context: Context,
        rawTreeUri: String,
        sinceMs: Long,
        alreadyCovered: Set<String> = emptySet(),
    ): List<RecordingCandidate> {
        val treeUri = try {
            Uri.parse(rawTreeUri)
        } catch (_: Exception) {
            return emptyList()
        }
        if (treeUri.scheme != "content") return emptyList()
        val rootDocumentId = try {
            DocumentsContract.getTreeDocumentId(treeUri)
        } catch (_: Exception) {
            return emptyList()
        }
        data class Directory(val documentId: String, val relativePath: String, val depth: Int)

        val resolver = context.contentResolver
        val result = ArrayList<RecordingCandidate>()
        val pending = ArrayDeque<Directory>()
        val seenDocumentIds = HashSet<String>()
        pending.add(Directory(rootDocumentId, "", 0))
        seenDocumentIds.add(rootDocumentId)
        val floorMs = minOf(sinceMs, System.currentTimeMillis() - RECORDING_LOOKBACK_MS)
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED,
            DocumentsContract.Document.COLUMN_SIZE,
        )

        while (pending.isNotEmpty()) {
            val directory = pending.removeFirst()
            val childrenUri = try {
                DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, directory.documentId)
            } catch (_: Exception) {
                continue
            }

            fun consume(cursor: android.database.Cursor): Pair<Int, Int> {
                var rowCount = 0
                var addedDocumentCount = 0
                val idCol = cursor.getColumnIndexOrThrow(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
                val nameCol = cursor.getColumnIndexOrThrow(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                val mimeCol = cursor.getColumnIndexOrThrow(DocumentsContract.Document.COLUMN_MIME_TYPE)
                val modifiedCol = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_LAST_MODIFIED)
                val sizeCol = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE)
                while (cursor.moveToNext()) {
                    rowCount += 1
                    val documentId = cursor.getString(idCol)?.trim().orEmpty()
                    if (documentId.isEmpty() || !seenDocumentIds.add(documentId)) continue
                    addedDocumentCount += 1
                    val name = cursor.getString(nameCol)?.trim().orEmpty()
                    if (name.isEmpty()) continue
                    val mimeType = cursor.getString(mimeCol)?.trim().orEmpty()
                    val relativePath = if (directory.relativePath.isEmpty()) {
                        name
                    } else {
                        "${directory.relativePath}/$name"
                    }
                    if (mimeType == DocumentsContract.Document.MIME_TYPE_DIR) {
                        if (directory.depth < MAX_SAF_DEPTH) {
                            pending.add(Directory(documentId, relativePath, directory.depth + 1))
                        }
                        continue
                    }
                    val ext = name.substringAfterLast('.', "").lowercase(Locale.US)
                    if (!audioExtensions.contains(ext) && !mimeType.lowercase(Locale.US).startsWith("audio/")) {
                        continue
                    }
                    val documentUri = try {
                        DocumentsContract.buildDocumentUriUsingTree(treeUri, documentId)
                    } catch (_: Exception) {
                        continue
                    }
                    val modifiedMs = if (modifiedCol >= 0 && !cursor.isNull(modifiedCol)) {
                        cursor.getLong(modifiedCol).coerceAtLeast(0L)
                    } else {
                        0L
                    }
                    val sizeBytes = if (sizeCol >= 0 && !cursor.isNull(sizeCol)) {
                        cursor.getLong(sizeCol).coerceAtLeast(0L)
                    } else {
                        0L
                    }
                    // MediaStore already returned this exact file (same name + byte size) with its
                    // duration read from an indexed column. Re-processing it here would pay a
                    // MediaMetadataRetriever open per file — minutes on multi-thousand-file
                    // folders — for a strictly worse (duration-less) duplicate candidate.
                    if (alreadyCovered.contains(coverageKey(name, sizeBytes))) continue
                    val candidate = buildCandidate(
                        path = documentUri.toString(),
                        fileName = name,
                        sourceRoot = rawTreeUri,
                        fallbackMtimeMs = modifiedMs,
                        sizeBytes = sizeBytes,
                        durationMs = null,
                        timeOnlyMatchAllowed = true,
                        contentUri = documentUri.toString(),
                        mimeTypeOverride = mimeType.takeIf { it.lowercase(Locale.US).startsWith("audio/") },
                    ) ?: continue
                    if (candidate.timestampMs >= floorMs || candidate.modifiedAtMs >= floorMs) {
                        result.add(candidate.copy(durationMs = readDurationMs(context, documentUri)))
                    }
                }
                return rowCount to addedDocumentCount
            }

            fun queryUnpaged() {
                resolver.query(childrenUri, projection, null, null, null)?.use(::consume)
            }

            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    var offset = 0
                    while (true) {
                        val queryArgs = Bundle().apply {
                            putStringArray(
                                ContentResolver.QUERY_ARG_SORT_COLUMNS,
                                arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
                            )
                            putInt(
                                ContentResolver.QUERY_ARG_SORT_DIRECTION,
                                ContentResolver.QUERY_SORT_DIRECTION_ASCENDING,
                            )
                            putInt(ContentResolver.QUERY_ARG_LIMIT, QUERY_PAGE_SIZE)
                            putInt(ContentResolver.QUERY_ARG_OFFSET, offset)
                        }
                        val counts = resolver.query(childrenUri, projection, queryArgs, null)
                            ?.use(::consume) ?: break
                        if (counts.first == 0 || counts.second == 0 || counts.first < QUERY_PAGE_SIZE) break
                        offset += counts.first
                    }
                } else {
                    queryUnpaged()
                }
            } catch (_: Exception) {
                try {
                    queryUnpaged()
                } catch (_: Exception) {}
            }
        }
        return result.sortedByDescending { it.timestampMs }
    }

    private data class MatchEdge(
        val call: CallForMatching,
        val candidate: RecordingCandidate,
        val rankMs: Long,
        val score: Long,
    )

    data class MatchOutcome(
        val matches: Map<String, Pair<RecordingCandidate, Long>>,
        /** Stable time-only candidates declined as ambiguous — surfaced so the loss is visible. */
        val ambiguousSkipped: Int,
    )

    /**
     * Assign recordings across the complete call batch. Time-only files require an exact one-to-one
     * relation. Number-bearing ties are ACCEPTED at the best rank (audit 21-Aug-2026): every edge of
     * a numbered candidate already proved the same last-10-digit counterpart, so a near-tie is two
     * calls with the SAME customer — attaching to the best-ranked one risks a minor timing offset,
     * never a cross-customer link, whereas the old deterministic skip repeated identically on every
     * scan and silently lost the audio forever. Missing audio remains safer than cross-linking for
     * the time-only path, where the counterpart is unknown.
     */
    fun matchAll(
        calls: List<CallForMatching>,
        candidates: List<RecordingCandidate>,
        nowMs: Long = System.currentTimeMillis(),
    ): Map<String, Pair<RecordingCandidate, Long>> = matchAllDetailed(calls, candidates, nowMs).matches

    /**
     * [competitorCalls] are connected calls that must NOT receive audio (the personal SIM on a
     * dual-SIM phone). They take part in every edge so their own recording is recognised as
     * theirs — a file whose best/only plausible call is a competitor is never handed to an office
     * call. Their keys never appear in the result.
     */
    fun matchAllDetailed(
        calls: List<CallForMatching>,
        candidates: List<RecordingCandidate>,
        nowMs: Long = System.currentTimeMillis(),
        competitorCalls: List<CallForMatching> = emptyList(),
    ): MatchOutcome {
        val eligibleCalls = calls
            .filter {
                it.key.isNotEmpty() &&
                    it.durationMs > 0L &&
                    isFinalized(it, nowMs)
            }
            .distinctBy { it.key }
        val competitors = competitorCalls
            .filter { it.durationMs > 0L }
            .mapIndexed { index, call -> call.copy(key = "$COMPETITOR_KEY_PREFIX$index") }
        val available = candidates
            .filter { it.isStable(nowMs) }
            .distinctBy { it.path }
        if (eligibleCalls.isEmpty() || available.isEmpty()) return MatchOutcome(emptyMap(), 0)

        val result = LinkedHashMap<String, Pair<RecordingCandidate, Long>>()
        val usedPaths = HashSet<String>()
        val ownedNumbered = mutableListOf<MatchEdge>()

        for (candidate in available.filter { it.counterpartNumber != null }) {
            val edges = (eligibleCalls + competitors).mapNotNull { call ->
                val callNumber = normalizePhone(call.number) ?: return@mapNotNull null
                if (!phoneMatches(callNumber, candidate.counterpartNumber!!)) return@mapNotNull null
                if (!durationPlausible(candidate.durationMs, call.durationMs)) return@mapNotNull null
                val rank = matchRank(candidate, call) ?: return@mapNotNull null
                MatchEdge(call, candidate, rank, rank + durationDistance(candidate.durationMs, call.durationMs))
            }.sortedBy { it.score }
            // A candidate's near-tied calls all share its counterpart number — same customer,
            // so the best-ranked call takes it instead of the audio being skipped forever.
            // A competitor winning means the file is the personal-SIM call's own audio.
            val best = edges.firstOrNull() ?: continue
            if (isCompetitor(best.call)) {
                usedPaths.add(candidate.path)
                continue
            }
            ownedNumbered.add(best)
        }

        for ((callKey, edges) in ownedNumbered.groupBy { it.call.key }) {
            // Two files near-tied on one call are both this counterpart's audio (e.g. an OEM
            // writing two segments); the best-ranked file wins rather than neither uploading.
            val best = edges.minByOrNull { it.score } ?: continue
            result[callKey] = best.candidate to best.rankMs
            usedPaths.add(best.candidate.path)
        }

        var ambiguousSkipped = 0
        val remainingCalls = eligibleCalls.filter { !result.containsKey(it.key) }
        val proposals = HashMap<String, MutableList<MatchEdge>>()
        for (
            candidate in available.filter {
                it.counterpartNumber == null &&
                    it.timeOnlyMatchAllowed &&
                    it.path !in usedPaths
            }
        ) {
            val edges = (remainingCalls + competitors).mapNotNull { call ->
                if (!timeOnlyDurationPlausible(candidate.durationMs, call.durationMs)) return@mapNotNull null
                val rank = matchRank(candidate, call) ?: return@mapNotNull null
                MatchEdge(call, candidate, rank, rank + durationDistance(candidate.durationMs, call.durationMs))
            }
            // The only plausible owner is a personal-SIM call: that is its audio, not ours.
            if (edges.size == 1 && isCompetitor(edges[0].call)) continue
            if (edges.size == 1) {
                proposals.getOrPut(edges[0].call.key) { mutableListOf() }.add(edges[0])
            } else if (edges.size > 1) {
                ambiguousSkipped += 1
            }
        }
        for ((callKey, edges) in proposals) {
            if (edges.size != 1) {
                ambiguousSkipped += edges.size
                continue
            }
            val edge = edges[0]
            result[callKey] = edge.candidate to edge.rankMs
        }
        return MatchOutcome(result, ambiguousSkipped)
    }

    fun bestMatch(
        callNumber: String,
        callDateMs: Long,
        callDurationMs: Long,
        candidates: List<RecordingCandidate>,
        usedPaths: Set<String>,
    ): Pair<RecordingCandidate, Long>? = matchAll(
        listOf(CallForMatching("single", callNumber, callDateMs, callDurationMs)),
        candidates.filter { it.path !in usedPaths },
    )["single"]

    // A number-less candidate is matched on TIME alone, so guard against unrelated audio: a genuine
    // call recording is ≈ the call's length (± ring/setup), never several times longer. Unknown
    // duration → don't reject (keep coverage); the number-matched path 1 is unaffected.
    private fun durationPlausible(recordingMs: Long?, callDurationMs: Long): Boolean {
        if (callDurationMs <= 0L) return false
        if (recordingMs == null) return true
        val lower = (callDurationMs / 4L - 30_000L).coerceAtLeast(0L)
        val upper = callDurationMs * 3L + RING_SLACK_MS
        return recordingMs in lower..upper
    }

    /**
     * Time-only files carry NO counterpart proof, so their length must closely track the call's
     * talk time: a recorder captures talk (some also the outgoing ring, hence the +90s). The old
     * ¼×…3×+3min band let a 4-minute file land on a 40-second call that merely sat nearby in time.
     */
    private fun timeOnlyDurationPlausible(recordingMs: Long?, callDurationMs: Long): Boolean {
        if (callDurationMs <= 0L) return false
        if (recordingMs == null) return true
        val lower = (callDurationMs * 3L / 4L - 15_000L).coerceAtLeast(0L)
        val upper = callDurationMs * 5L / 4L + TIME_ONLY_RING_SLACK_MS
        return recordingMs in lower..upper
    }

    private fun isCompetitor(call: CallForMatching): Boolean =
        call.key.startsWith(COMPETITOR_KEY_PREFIX)

    private fun durationDistance(recordingMs: Long?, callDurationMs: Long): Long =
        recordingMs?.let { abs(it - callDurationMs).coerceAtMost(60_000L) / 10L } ?: 0L

    private fun isFinalized(call: CallForMatching, nowMs: Long): Boolean {
        val delay = MIN_CALL_FINALIZATION_DELAY_MS
        val ended = call.endedAtMs
        if (ended != null) return ended + delay <= nowMs
        return call.startMs + delay <= nowMs
    }

    private fun matchWindows(call: CallForMatching): List<Pair<Long, Long>> {
        val started = call.startedAtMs
        val ended = call.endedAtMs
        if (started != null && ended != null && ended >= started) {
            return listOf(started to ended)
        }
        val dateStart = call.startMs
        val dateEnd = call.startMs + call.durationMs
        val hangupStart = call.startMs - call.durationMs
        val hangupEnd = call.startMs
        return listOf(dateStart to dateEnd, hangupStart to hangupEnd)
    }

    // Returns a rank (lower = better) when [c] plausibly belongs to the call. Timeline
    // started/ended wins; otherwise try DATE-as-start and DATE-as-end windows and take the
    // better rank. A filename timestamp is matched to either bound; an mtime fallback is
    // accepted anywhere inside the span ± grace.
    private fun matchRank(c: RecordingCandidate, call: CallForMatching): Long? =
        matchWindows(call).mapNotNull { (start, end) -> rankInWindow(c, start, end) }.minOrNull()

    private fun rankInWindow(c: RecordingCandidate, callStartMs: Long, callEndMs: Long): Long? {
        if (callEndMs < callStartMs) return null
        if (c.fromFilenameTime) {
            val d = minOf(abs(c.timestampMs - callStartMs), abs(c.timestampMs - callEndMs))
            return if (d <= FILENAME_WINDOW_MS) d else null
        }
        val lo = callStartMs - MTIME_GRACE_MS
        val hi = callEndMs + MTIME_GRACE_MS
        if (c.timestampMs < lo || c.timestampMs > hi) return null
        return when {
            c.timestampMs < callStartMs -> callStartMs - c.timestampMs
            c.timestampMs > callEndMs -> c.timestampMs - callEndMs
            else -> 0L
        }
    }

    private fun parseFile(
        file: File,
        sourceRoot: String,
        timeOnlyMatchAllowed: Boolean,
    ): RecordingCandidate? = buildCandidate(
        path = file.absolutePath,
        fileName = file.name,
        sourceRoot = sourceRoot,
        fallbackMtimeMs = file.lastModified(),
        sizeBytes = file.length(),
        durationMs = readDurationMs(file),
        timeOnlyMatchAllowed = timeOnlyMatchAllowed,
    )

    // Build a candidate from already-resolved parts — shared by the raw-file [scan] (which reads
    // mtime/size/duration off the File) and [scanViaMediaStore] (which takes them from MediaStore
    // columns). Universal fallback: when the filename carries no parseable timestamp, use the file's
    // last-modified time (≈ when the recording finished), so a recording from ANY phone / naming
    // scheme stays a match candidate instead of being silently skipped.
    private fun buildCandidate(
        path: String,
        fileName: String,
        sourceRoot: String,
        fallbackMtimeMs: Long,
        sizeBytes: Long,
        durationMs: Long?,
        timeOnlyMatchAllowed: Boolean,
        contentUri: String? = null,
        mimeTypeOverride: String? = null,
    ): RecordingCandidate? {
        val baseName = fileName.substringBeforeLast('.')
        val ext = fileName.substringAfterLast('.', "").lowercase(Locale.US)
        val nameTs = parseTimestamp(baseName)
        val timestampMs = nameTs ?: fallbackMtimeMs.takeIf { it > 0L } ?: return null
        return RecordingCandidate(
            path = path,
            fileName = fileName,
            sourceRoot = sourceRoot,
            timestampMs = timestampMs,
            fromFilenameTime = nameTs != null,
            counterpartNumber = parseCounterpartNumber(baseName),
            durationMs = durationMs,
            sizeBytes = sizeBytes.coerceAtLeast(0L),
            mimeType = mimeTypeOverride?.trim()?.lowercase(Locale.US)?.takeIf { it.startsWith("audio/") }
                ?: mimeTypeFor(ext),
            modifiedAtMs = fallbackMtimeMs,
            timeOnlyMatchAllowed = timeOnlyMatchAllowed,
            contentUri = contentUri,
        )
    }

    private fun parseTimestamp(name: String): Long? {
        val compact = Regex("""(?<!\d)(20\d{12})(?!\d)""").find(name)
        if (compact != null) {
            val raw = compact.groupValues[1]
            return calendarMs(
                raw.substring(0, 4).toIntOrNull(),
                raw.substring(4, 6).toIntOrNull(),
                raw.substring(6, 8).toIntOrNull(),
                raw.substring(8, 10).toIntOrNull(),
                raw.substring(10, 12).toIntOrNull(),
                raw.substring(12, 14).toIntOrNull(),
            )
        }

        val joined = Regex("""(?<!\d)(20\d{2})([01]\d)([0-3]\d)[_\-. ]+([0-2]\d)([0-5]\d)([0-5]\d)(?!\d)""")
            .find(name)
        if (joined != null) {
            return calendarMs(
                joined.groupValues[1].toIntOrNull(),
                joined.groupValues[2].toIntOrNull(),
                joined.groupValues[3].toIntOrNull(),
                joined.groupValues[4].toIntOrNull(),
                joined.groupValues[5].toIntOrNull(),
                joined.groupValues[6].toIntOrNull(),
            )
        }

        val separated = Regex("""(?<!\d)(20\d{2})[-_.]([01]\d)[-_.]([0-3]\d)[ T_-]+([0-2]\d)[-_.:]([0-5]\d)[-_.:]([0-5]\d)(?!\d)""")
            .find(name)
        if (separated != null) {
            return calendarMs(
                separated.groupValues[1].toIntOrNull(),
                separated.groupValues[2].toIntOrNull(),
                separated.groupValues[3].toIntOrNull(),
                separated.groupValues[4].toIntOrNull(),
                separated.groupValues[5].toIntOrNull(),
                separated.groupValues[6].toIntOrNull(),
            )
        }

        // Some recorders name files with a 2-DIGIT year, e.g. "<number>-YYMMDDHHMM(SS)" →
        // "+919358402382-2606201803" = 2026-06-20 18:03. The 4-digit-year patterns above miss
        // these, so the recording was silently skipped (never matched to its call). Read a bounded
        // 10- or 12-digit run as YYMMDD HHMM (SS), with YY restricted to 20–39 (→2020–2039) so a
        // phone number — Indian mobiles start 6–9, i.e. YY 60–99 — can never be misread as a date.
        val twoDigitYear =
            Regex("""(?<!\d)([2-3]\d)([01]\d)([0-3]\d)([0-2]\d)([0-5]\d)([0-5]\d)?(?!\d)""")
                .find(name)
        if (twoDigitYear != null) {
            val g = twoDigitYear.groupValues
            return calendarMs(
                g[1].toIntOrNull()?.let { 2000 + it },
                g[2].toIntOrNull(),
                g[3].toIntOrNull(),
                g[4].toIntOrNull(),
                g[5].toIntOrNull(),
                if (g[6].isEmpty()) 0 else g[6].toIntOrNull(),
            )
        }

        return null
    }

    private fun calendarMs(
        year: Int?,
        month: Int?,
        day: Int?,
        hour: Int?,
        minute: Int?,
        second: Int?,
    ): Long? {
        if (year == null || month == null || day == null || hour == null || minute == null || second == null) {
            return null
        }
        if (month !in 1..12 || day !in 1..31 || hour !in 0..23 || minute !in 0..59 || second !in 0..59) {
            return null
        }
        return try {
            Calendar.getInstance().apply {
                isLenient = false
                set(Calendar.YEAR, year)
                set(Calendar.MONTH, month - 1)
                set(Calendar.DAY_OF_MONTH, day)
                set(Calendar.HOUR_OF_DAY, hour)
                set(Calendar.MINUTE, minute)
                set(Calendar.SECOND, second)
                set(Calendar.MILLISECOND, 0)
            }.timeInMillis
        } catch (_: IllegalArgumentException) {
            null
        }
    }

    private fun parseCounterpartNumber(name: String): String? {
        val matches = Regex("""(?<!\d)(\+?\d[\d\s().-]{7,18}\d)(?!\d)""")
            .findAll(name)
            .mapNotNull {
                val raw = it.groupValues[1]
                val normalized = normalizePhone(raw) ?: return@mapNotNull null
                raw to normalized
            }
            // A date-first filename such as 2606201803_<number> previously treated the YYMMDDHHMM
            // token as the counterpart and then refused to match the real number later in the name.
            .filterNot { (raw, _) -> timestampLikeNumberToken(raw) }
            .map { it.second }
            .toList()
        return matches.firstOrNull()
    }

    internal fun parseCounterpartForTest(name: String): String? = parseCounterpartNumber(name)

    internal fun isFinalizedForTest(call: CallForMatching, nowMs: Long): Boolean =
        isFinalized(call, nowMs)

    private fun timestampLikeNumberToken(raw: String): Boolean {
        val digits = raw.filter(Char::isDigit)
        if (parseTimestamp(digits) != null) return true
        return Regex("""^20\d{2}[-_.][01]\d[-_.][0-3]\d$""")
            .matches(raw.trim())
    }

    private fun timeOnlyMatchAllowed(
        path: String,
        fileName: String,
        trustedRoots: List<String>,
    ): Boolean {
        val normalizedPath = path.replace('\\', '/').trimEnd('/').lowercase(Locale.US)
        val underTrustedRoot = trustedRoots.any { root ->
            val normalizedRoot = root.replace('\\', '/').trimEnd('/').lowercase(Locale.US)
            normalizedRoot.isNotEmpty() &&
                (normalizedPath == normalizedRoot || normalizedPath.startsWith("$normalizedRoot/"))
        }
        if (underTrustedRoot) return true
        val markerText = "$normalizedPath/${fileName.lowercase(Locale.US)}"
        return Regex(
            """(^|[/_. -])(call|calls|call[_-]?rec(?:ord)?|phone[_-]?(?:call|record))(?=$|[/_. -])""",
        ).containsMatchIn(markerText)
    }

    internal fun timeOnlyMatchAllowedForTest(
        path: String,
        fileName: String,
        trustedRoots: List<String>,
    ): Boolean = timeOnlyMatchAllowed(path, fileName, trustedRoots)

    private fun normalizePhone(raw: String): String? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        val digits = trimmed.replace(Regex("""\D+"""), "")
        if (digits.length == 10 && Regex("""^[6-9]""").containsMatchIn(digits)) {
            return "+91$digits"
        }
        if (digits.length == 11 &&
            digits.startsWith("0") &&
            Regex("""^[6-9]""").containsMatchIn(digits.substring(1))
        ) {
            return "+91${digits.substring(1)}"
        }
        if (digits.length == 12 &&
            digits.startsWith("91") &&
            Regex("""^[6-9]""").containsMatchIn(digits.substring(2))
        ) {
            return "+$digits"
        }
        if (trimmed.startsWith("+") && digits.length in 8..15) return "+$digits"
        return if (digits.length in 8..15) digits else null
    }

    private fun phoneMatches(a: String, b: String): Boolean {
        if (a == b) return true
        val ad = a.filter(Char::isDigit)
        val bd = b.filter(Char::isDigit)
        return ad.length >= 10 && bd.length >= 10 && ad.takeLast(10) == bd.takeLast(10)
    }

    /**
     * On-demand duration for a matched candidate whose MediaStore DURATION was still null
     * (extraction pending, or a format the indexer rejects). Media-read permission is enough
     * for the contentUri form, so disclosure-required tenants no longer permanently block a
     * perfectly long recording over an unextracted column (audit 21-Aug-2026).
     */
    fun probeDurationMs(context: Context, candidate: RecordingCandidate): Long? {
        val uri = candidate.contentUri?.takeIf { it.isNotBlank() }?.let {
            try {
                Uri.parse(it)
            } catch (_: Exception) {
                null
            }
        }
        val fromUri = uri?.let { readDurationMs(context, it) }?.takeIf { it > 0L }
        if (fromUri != null) return fromUri
        return try {
            readDurationMs(File(candidate.path))?.takeIf { it > 0L }
        } catch (_: Exception) {
            null
        }
    }

    private fun readDurationMs(file: File): Long? {
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(file.absolutePath)
            retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull()
        } catch (_: Exception) {
            null
        } finally {
            try {
                retriever.release()
            } catch (_: Exception) {
            }
        }
    }

    private fun readDurationMs(context: Context, uri: Uri): Long? {
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(context, uri)
            retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull()
        } catch (_: Exception) {
            null
        } finally {
            try {
                retriever.release()
            } catch (_: Exception) {
            }
        }
    }

    private fun mimeTypeFor(ext: String): String = when (ext) {
        "amr" -> "audio/amr"
        "m4a" -> "audio/mp4"
        "wav" -> "audio/wav"
        "mp3" -> "audio/mpeg"
        "3gp" -> "audio/3gpp"
        "aac" -> "audio/aac"
        "ogg" -> "audio/ogg"
        else -> "application/octet-stream"
    }
}
