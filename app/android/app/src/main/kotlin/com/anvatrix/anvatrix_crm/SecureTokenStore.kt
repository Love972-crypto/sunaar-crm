package com.anvatrix.anvatrix_crm

import android.content.Context
import android.util.Base64
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import org.json.JSONObject

/**
 * Scope-bound device credential stored as one atomic Android-Keystore AES-GCM envelope.
 *
 * A token can only be reused when the caller supplies the same tenant/user scope. This closes the
 * offline account-switch race where Flutter restored a token minted for the previous signed-in user.
 */
object SecureTokenStore {
    data class Credential(
        val token: String,
        val scope: String?,
        val deviceCredential: String? = null,
        val credentialExpiresAtMs: Long? = null,
        val tokenExpiresAtMs: Long? = null,
        val deviceInstallId: String? = null,
    )

    private const val FILE = "anvatrix_call_secure_v2"
    private const val KEY_ENVELOPE = "device_sync_credential"
    private const val AAD = "anvatrix:call:device-sync-credential:v2"

    private const val LEGACY_FILE = "anvatrix_secure_store"
    private const val LEGACY_KEY = "device_sync_token"

    @Synchronized
    fun readCredential(context: Context, expectedScope: String? = null): Credential? {
        val current = readCurrent(context) ?: migrateLegacy(context)
        if (current == null) return null
        val expected = expectedScope?.trim()?.takeIf { it.isNotEmpty() }
        if (expected != null && current.scope != expected) return null
        return current
    }

    fun readDeviceSyncToken(context: Context, expectedScope: String? = null): String? =
        readCredential(context, expectedScope)?.token?.takeIf(String::isNotEmpty)

    /**
     * Returns true when the scope-bound enrollment was committed atomically. Movement-only users
     * legitimately have a device credential without a call-sync purpose token.
     */
    @Synchronized
    fun writeDeviceSyncToken(
        context: Context,
        token: String,
        scope: String? = null,
        deviceCredential: String? = null,
        credentialExpiresAtMs: Long? = null,
        tokenExpiresAtMs: Long? = null,
        deviceInstallId: String? = null,
    ): Boolean {
        val cleanToken = token.trim()
        val cleanScope = scope?.trim()?.takeIf { it.isNotEmpty() }
        val cleanDeviceCredential = deviceCredential?.trim()?.takeIf { it.isNotEmpty() }
        val cleanInstallId = deviceInstallId?.trim()?.takeIf { it.isNotEmpty() }
        if (cleanToken.isEmpty() && cleanDeviceCredential == null) return false
        return try {
            val payload = JSONObject()
                .put("token", cleanToken)
                .put("scope", cleanScope ?: JSONObject.NULL)
                .put("device_credential", cleanDeviceCredential ?: JSONObject.NULL)
                .put("credential_expires_at_ms", credentialExpiresAtMs ?: JSONObject.NULL)
                .put("token_expires_at_ms", tokenExpiresAtMs ?: JSONObject.NULL)
                .put("device_install_id", cleanInstallId ?: JSONObject.NULL)
                .toString()
            val envelope = CallSecretCrypto.encrypt(payload, AAD)
            context.applicationContext
                .getSharedPreferences(FILE, Context.MODE_PRIVATE)
                .edit()
                .putString(KEY_ENVELOPE, Base64.encodeToString(envelope, Base64.NO_WRAP))
                .commit()
        } catch (_: Exception) {
            false
        }
    }

    fun hasDeviceSyncToken(context: Context, scope: String): Boolean {
        val current = readCredential(context, scope) ?: return false
        return CallSyncPolicy.callEnrollmentUsable(
            purposeToken = current.token,
            deviceCredential = current.deviceCredential,
            credentialExpiresAtMs = current.credentialExpiresAtMs,
            purposeTokenExpiresAtMs = current.tokenExpiresAtMs,
        )
    }

    /** Rotate the installation credential after a movement-token renewal without replacing calls. */
    @Synchronized
    fun rotateDeviceCredential(
        context: Context,
        expectedScope: String,
        expectedDeviceInstallId: String,
        expectedDeviceCredential: String,
        deviceCredential: String,
        credentialExpiresAtMs: Long,
    ): Boolean {
        val current = readCurrent(context) ?: return false
        if (
            current.scope != expectedScope ||
            current.deviceInstallId != expectedDeviceInstallId ||
            current.deviceCredential != expectedDeviceCredential
        ) return false
        return writeDeviceSyncToken(
            context = context,
            token = current.token,
            scope = expectedScope,
            deviceCredential = deviceCredential,
            credentialExpiresAtMs = credentialExpiresAtMs,
            tokenExpiresAtMs = current.tokenExpiresAtMs,
            deviceInstallId = expectedDeviceInstallId,
        )
    }

    /** Atomic compare-and-rotate used after a headless `/renew` response. */
    @Synchronized
    fun rotateDeviceEnrollment(
        context: Context,
        expectedScope: String,
        expectedDeviceInstallId: String,
        expectedDeviceCredential: String,
        token: String,
        deviceCredential: String,
        credentialExpiresAtMs: Long,
        tokenExpiresAtMs: Long,
    ): Boolean {
        val current = readCurrent(context) ?: return false
        if (
            current.scope != expectedScope ||
            current.deviceInstallId != expectedDeviceInstallId ||
            current.deviceCredential != expectedDeviceCredential
        ) return false
        return writeDeviceSyncToken(
            context = context,
            token = token,
            scope = expectedScope,
            deviceCredential = deviceCredential,
            credentialExpiresAtMs = credentialExpiresAtMs,
            tokenExpiresAtMs = tokenExpiresAtMs,
            deviceInstallId = expectedDeviceInstallId,
        )
    }

    fun enrollmentStatus(
        context: Context,
        expectedScope: String?,
        expectedDeviceInstallId: String?,
    ): Map<String, Any?> {
        val current = readCredential(context)
        return mapOf(
            "purposeTokenPresent" to (current?.token?.isNotEmpty() == true),
            "deviceCredentialPresent" to !current?.deviceCredential.isNullOrEmpty(),
            "credentialExpiresAtMs" to current?.credentialExpiresAtMs,
            "purposeTokenExpiresAtMs" to current?.tokenExpiresAtMs,
            "scopeMatches" to (current != null && expectedScope != null && current.scope == expectedScope),
            "deviceInstallMatches" to (
                current != null && expectedDeviceInstallId != null &&
                    current.deviceInstallId == expectedDeviceInstallId
                ),
        )
    }

    @Synchronized
    fun clearDeviceSyncToken(context: Context) {
        val ctx = context.applicationContext
        try {
            ctx.getSharedPreferences(FILE, Context.MODE_PRIVATE).edit().clear().commit()
        } catch (_: Exception) {}
        try {
            legacyPreferences(ctx).edit().remove(LEGACY_KEY).commit()
        } catch (_: Exception) {}
    }

    private fun readCurrent(context: Context): Credential? = try {
        val encoded = context.applicationContext
            .getSharedPreferences(FILE, Context.MODE_PRIVATE)
            .getString(KEY_ENVELOPE, null)
            ?: return null
        val json = JSONObject(
            CallSecretCrypto.decrypt(Base64.decode(encoded, Base64.NO_WRAP), AAD),
        )
        val token = json.optString("token", "").trim()
        val deviceCredential = json.optString("device_credential", "").trim()
            .takeIf { it.isNotEmpty() }
        if (token.isEmpty() && deviceCredential == null) return null
        Credential(
            token = token,
            scope = json.optString("scope", "").trim().takeIf { it.isNotEmpty() },
            deviceCredential = deviceCredential,
            credentialExpiresAtMs = json.optLongOrNull("credential_expires_at_ms"),
            tokenExpiresAtMs = json.optLongOrNull("token_expires_at_ms"),
            deviceInstallId = json.optString("device_install_id", "").trim().takeIf { it.isNotEmpty() },
        )
    } catch (_: Exception) {
        null
    }

    /** One-time compatibility import from the former EncryptedSharedPreferences store. */
    private fun migrateLegacy(context: Context): Credential? {
        val token = try {
            legacyPreferences(context.applicationContext).getString(LEGACY_KEY, null)?.trim()
        } catch (_: Exception) {
            null
        }
        if (token.isNullOrEmpty()) return null
        if (!writeDeviceSyncToken(context, token, null)) return null
        try {
            legacyPreferences(context.applicationContext).edit().remove(LEGACY_KEY).commit()
        } catch (_: Exception) {}
        return Credential(token, null)
    }

    private fun legacyPreferences(context: Context) = EncryptedSharedPreferences.create(
        context,
        LEGACY_FILE,
        MasterKey.Builder(context).setKeyScheme(MasterKey.KeyScheme.AES256_GCM).build(),
        EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
        EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM,
    )

    private fun JSONObject.optLongOrNull(key: String): Long? =
        if (isNull(key) || !has(key)) null else optLong(key).takeIf { it > 0L }
}
