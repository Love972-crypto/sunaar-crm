package com.anvatrix.anvatrix_crm

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract

/** Persisted, Play-safe recording tree used when an OEM folder is not visible in MediaStore. */
object SafRecordingFolder {
    data class Selection(val uri: String, val label: String) {
        fun toMap(): Map<String, String> = mapOf("uri" to uri, "label" to label)
    }

    private const val PREFS = "anvatrix_call_log"
    private const val KEY_URI = "recording_tree_uri"
    private const val KEY_LABEL = "recording_tree_label"

    fun selection(context: Context): Selection? {
        val prefs = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val rawUri = prefs.getString(KEY_URI, null)?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        val uri = try {
            Uri.parse(rawUri)
        } catch (_: Exception) {
            clear(context)
            return null
        }
        if (uri.scheme != "content") {
            clearStoredValues(context)
            return null
        }
        when (persistedReadGrant(context, uri)) {
            GrantState.GRANTED -> Unit
            GrantState.REVOKED -> {
                // The system provably no longer lists the grant — the stored tree is dead.
                clearStoredValues(context)
                return null
            }
            GrantState.UNKNOWN -> {
                // A transient binder/system-pressure failure used to be indistinguishable from
                // revocation, so one background flake permanently deleted the user's folder
                // pick and every later scan silently degraded to MediaStore-only (audit
                // 21-Aug-2026). Keep the stored value; skip the SAF pass for this run only.
                return null
            }
        }
        val label = prefs.getString(KEY_LABEL, null)?.trim()?.takeIf { it.isNotEmpty() }
            ?: displayLabel(context, uri)
        return Selection(rawUri, label)
    }

    /** Takes the system-returned grant before committing the tree URI, so storage is atomic. */
    fun persist(context: Context, uri: Uri, returnedFlags: Int): Selection? {
        if (uri.scheme != "content") return null
        val ctx = context.applicationContext
        val resolver = ctx.contentResolver
        val readFlag = returnedFlags and Intent.FLAG_GRANT_READ_URI_PERMISSION
        if (readFlag == 0) return null
        return try {
            resolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            val selection = Selection(uri.toString(), displayLabel(context, uri))
            val storedUri = ctx
                .getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .getString(KEY_URI, null)
            val previousUri = storedUri?.takeIf { it != selection.uri }
            val committed = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .edit()
                .putString(KEY_URI, selection.uri)
                .putString(KEY_LABEL, selection.label)
                .commit()
            if (committed) {
                if (!previousUri.isNullOrBlank()) {
                    try {
                        resolver.releasePersistableUriPermission(
                            Uri.parse(previousUri),
                            Intent.FLAG_GRANT_READ_URI_PERMISSION,
                        )
                    } catch (_: Exception) {}
                }
                selection
            } else {
                if (storedUri != selection.uri) {
                    try {
                        resolver.releasePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    } catch (_: Exception) {}
                }
                null
            }
        } catch (_: Exception) {
            null
        }
    }

    fun clear(context: Context): Boolean {
        val ctx = context.applicationContext
        val rawUri = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY_URI, null)
        if (!rawUri.isNullOrBlank()) {
            try {
                ctx.contentResolver.releasePersistableUriPermission(
                    Uri.parse(rawUri),
                    Intent.FLAG_GRANT_READ_URI_PERMISSION,
                )
            } catch (_: Exception) {}
        }
        return clearStoredValues(ctx)
    }

    private fun clearStoredValues(context: Context): Boolean = context.applicationContext
        .getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        .edit()
        .remove(KEY_URI)
        .remove(KEY_LABEL)
        .commit()

    private enum class GrantState { GRANTED, REVOKED, UNKNOWN }

    private fun persistedReadGrant(context: Context, uri: Uri): GrantState = try {
        val granted = context.applicationContext.contentResolver.persistedUriPermissions.any {
            it.isReadPermission && it.uri == uri
        }
        if (granted) GrantState.GRANTED else GrantState.REVOKED
    } catch (_: Exception) {
        GrantState.UNKNOWN
    }

    private fun displayLabel(context: Context, treeUri: Uri): String {
        val documentUri = try {
            DocumentsContract.buildDocumentUriUsingTree(
                treeUri,
                DocumentsContract.getTreeDocumentId(treeUri),
            )
        } catch (_: Exception) {
            treeUri
        }
        try {
            context.applicationContext.contentResolver.query(
                documentUri,
                arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val index = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                    if (index >= 0) {
                        val value = cursor.getString(index)?.trim()
                        if (!value.isNullOrEmpty()) return value.take(120)
                    }
                }
            }
        } catch (_: Exception) {}
        return Uri.decode(treeUri.lastPathSegment.orEmpty())
            .substringAfterLast(':')
            .trim()
            .take(120)
            .ifEmpty { "Selected recording folder" }
    }
}
