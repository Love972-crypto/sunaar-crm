package com.anvatrix.anvatrix_crm

import android.content.Context
import android.util.Base64
import org.json.JSONObject
import java.security.MessageDigest

/**
 * Keystore-encrypted, account-scoped intent to finish an exact movement after re-authentication.
 * No coordinate, purpose text, or raw error is stored here.
 */
object MovementPendingStopStore {
    enum class LookupStatus {
        ABSENT,
        PRESENT,
        CORRUPT,
    }

    data class PendingStop(
        val scope: String,
        val sessionId: String,
        val requestId: String?,
        val requestedAtMs: Long,
        val eligibleThroughPointId: Long,
    )

    data class LookupResult(
        val status: LookupStatus,
        val pending: PendingStop? = null,
    )

    internal const val FILE = "anvatrix_movement_pending_stops_v1"
    private const val AAD_PREFIX = "anvatrix:movement:pending-stop:v1:"

    @Synchronized
    fun remember(
        context: Context,
        scope: String,
        sessionId: String,
        requestId: String?,
        eligibleThroughPointId: Long,
    ): Boolean {
        val cleanScope = scope.trim()
        val cleanSession = sessionId.trim()
        val cleanRequest = requestId?.trim()?.takeIf(String::isNotEmpty)
        if (cleanScope.isEmpty() || cleanSession.isEmpty()) return false
        val preferences = context.applicationContext.getSharedPreferences(FILE, Context.MODE_PRIVATE)
        val lookup = lookup(context, cleanScope)
        if (lookup.status == LookupStatus.CORRUPT) return false
        val existing = lookup.pending
        if (!canRemember(existing?.sessionId, cleanSession)) return false
        return try {
            val payload = JSONObject()
                .put("scope", cleanScope)
                .put("session_id", cleanSession)
                .put("request_id", cleanRequest ?: existing?.requestId ?: JSONObject.NULL)
                .put("requested_at_ms", existing?.requestedAtMs ?: System.currentTimeMillis())
                .put(
                    "eligible_through_point_id",
                    maxOf(existing?.eligibleThroughPointId ?: 0L, eligibleThroughPointId.coerceAtLeast(0L)),
                )
                .toString()
            val encrypted = CallSecretCrypto.encrypt(payload, aad(cleanScope))
            preferences.edit()
                .putString(scopeKey(cleanScope), Base64.encodeToString(encrypted, Base64.NO_WRAP))
                .commit()
        } catch (_: Exception) {
            false
        }
    }

    @Synchronized
    fun lookup(context: Context, expectedScope: String): LookupResult {
        val scope = expectedScope.trim()
        if (scope.isEmpty()) return LookupResult(LookupStatus.CORRUPT)
        return try {
            val preferences = context.applicationContext
                .getSharedPreferences(FILE, Context.MODE_PRIVATE)
            val key = scopeKey(scope)
            if (!preferences.contains(key)) return LookupResult(LookupStatus.ABSENT)
            val encoded = preferences.getString(key, null)
                ?.takeIf(String::isNotBlank)
                ?: return LookupResult(LookupStatus.CORRUPT)
            val json = JSONObject(
                CallSecretCrypto.decrypt(Base64.decode(encoded, Base64.NO_WRAP), aad(scope)),
            )
            if (json.optString("scope").trim() != scope) {
                return LookupResult(LookupStatus.CORRUPT)
            }
            val sessionId = json.optString("session_id").trim()
            if (sessionId.isEmpty()) return LookupResult(LookupStatus.CORRUPT)
            val pending = PendingStop(
                scope = scope,
                sessionId = sessionId,
                requestId = json.optString("request_id").trim().takeIf(String::isNotEmpty),
                requestedAtMs = json.optLong("requested_at_ms").coerceAtLeast(0L),
                eligibleThroughPointId = json.optLong("eligible_through_point_id")
                    .coerceAtLeast(0L),
            )
            LookupResult(classifyLookup(storedValuePresent = true, pending), pending)
        } catch (_: Exception) {
            LookupResult(LookupStatus.CORRUPT)
        }
    }

    /** Compatibility accessor for non-authoritative display/test callers. */
    @Synchronized
    fun read(context: Context, expectedScope: String): PendingStop? =
        lookup(context, expectedScope).pending

    @Synchronized
    fun clear(context: Context, scope: String, expectedSessionId: String): Boolean {
        val cleanScope = scope.trim()
        val cleanSession = expectedSessionId.trim()
        val lookup = lookup(context, cleanScope)
        if (lookup.status == LookupStatus.CORRUPT) return false
        val current = lookup.pending ?: return true
        if (current.sessionId != cleanSession) return false
        return try {
            context.applicationContext.getSharedPreferences(FILE, Context.MODE_PRIVATE)
                .edit()
                .remove(scopeKey(cleanScope))
                .commit()
        } catch (_: Exception) {
            false
        }
    }

    internal fun scopeKey(scope: String): String = "stop:" + MessageDigest.getInstance("SHA-256")
        .digest(scope.toByteArray(Charsets.UTF_8))
        .joinToString("") { byte -> "%02x".format(byte.toInt() and 0xff) }

    internal fun canRemember(existingSessionId: String?, requestedSessionId: String): Boolean =
        existingSessionId == null || existingSessionId == requestedSessionId

    internal fun classifyLookup(
        storedValuePresent: Boolean,
        pending: PendingStop?,
    ): LookupStatus = when {
        !storedValuePresent -> LookupStatus.ABSENT
        pending == null -> LookupStatus.CORRUPT
        else -> LookupStatus.PRESENT
    }

    private fun aad(scope: String) = AAD_PREFIX + scopeKey(scope)
}
