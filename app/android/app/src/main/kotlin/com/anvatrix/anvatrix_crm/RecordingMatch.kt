package com.anvatrix.anvatrix_crm

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Environment

/**
 * Day 107 — headless recording-folder access for the background [CallSyncWorker].
 *
 * The foreground [CallLogReader] scans + matches recordings from an Activity. The worker has only an
 * applicationContext, so this object re-exposes the two small, Context-only pieces it needs — the
 * permission gate and the search roots. The heavy matching engine ([FilesystemScanner]) is already a
 * pure, context-free object the worker calls directly.
 *
 * The logic here MUST mirror [CallLogReader.canScanRecordings] + [CallLogReader.recordingSearchRoots]
 * so the worker matches against the EXACT same recording set the foreground UI does.
 */
object RecordingMatch {
    private const val CALL_LOG_PREFS = "anvatrix_call_log"
    private const val KEY_USER_FOLDER = "recording_folder"

    private fun hasPermission(ctx: Context, permission: String): Boolean =
        ctx.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    /** Media-read permission → the MediaStore scan path (mirrors CallLogReader.hasMediaReadPermission). */
    fun hasMediaReadPermission(ctx: Context): Boolean {
        // Android 10 raw DATA paths are scoped, but the MediaStore content URI remains readable.
        // FilesystemScanner preserves that URI and RecordingUploader streams it via ContentResolver.
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            hasPermission(ctx, Manifest.permission.READ_MEDIA_AUDIO)
        } else {
            hasPermission(ctx, Manifest.permission.READ_EXTERNAL_STORAGE)
        }
    }

    /** All-files access → the optional raw-file power path (mirrors CallLogReader.canRawScan). */
    fun canRawScan(ctx: Context): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Environment.isExternalStorageManager()
        } else if (Build.VERSION.SDK_INT == Build.VERSION_CODES.Q) {
            false
        } else {
            hasMediaReadPermission(ctx)
        }

    /** Persisted SAF access remains valid for the headless worker across process death and reboot. */
    fun safTreeUri(ctx: Context): String? = SafRecordingFolder.selection(ctx)?.uri

    /** Same gate as CallLogReader.canScanRecordings, but Context-based (no Activity). */
    fun canScan(ctx: Context): Boolean =
        hasMediaReadPermission(ctx) || canRawScan(ctx) || safTreeUri(ctx) != null

    /** OEM default roots + the user-picked folder FIRST (mirrors CallLogReader.recordingSearchRoots). */
    fun searchRoots(ctx: Context): List<String> {
        val manufacturer = Build.MANUFACTURER.trim().ifEmpty { "Android" }
        val roots = OemRecordingPaths.pathStringsFor(manufacturer).toMutableList()
        val userFolder = ctx.getSharedPreferences(CALL_LOG_PREFS, Context.MODE_PRIVATE)
            .getString(KEY_USER_FOLDER, null)?.trim()
        if (!userFolder.isNullOrEmpty() && !roots.contains(userFolder)) roots.add(0, userFolder)
        return roots
    }

    /** Call-specific OEM roots plus the folder the user explicitly selected as call recordings. */
    fun timeOnlyTrustedRoots(ctx: Context): List<String> {
        val manufacturer = Build.MANUFACTURER.trim().ifEmpty { "Android" }
        val roots = OemRecordingPaths.timeOnlyTrustedPathStringsFor(manufacturer).toMutableList()
        val userFolder = ctx.getSharedPreferences(CALL_LOG_PREFS, Context.MODE_PRIVATE)
            .getString(KEY_USER_FOLDER, null)?.trim()
        if (!userFolder.isNullOrEmpty() && !roots.contains(userFolder)) roots.add(0, userFolder)
        return roots
    }
}
