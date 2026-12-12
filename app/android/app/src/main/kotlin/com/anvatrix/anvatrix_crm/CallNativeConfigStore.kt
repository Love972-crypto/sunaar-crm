package com.anvatrix.anvatrix_crm

import android.content.Context
import android.util.Base64
import org.json.JSONObject
import java.util.Locale

/**
 * One Keystore-encrypted native call-policy snapshot.
 *
 * FlutterSharedPreferences is only a staging/migration source. Headless receivers and workers read
 * this single envelope, so they can never combine a new account with an old SIM, origin, or policy
 * flag while Flutter is publishing several compatibility keys.
 */
internal object CallNativeConfigStore {
    data class Snapshot(
        val allowed: Boolean,
        val baseUrl: String,
        val deviceInstallId: String,
        val scope: String,
        val generation: Long,
        val officeSubscriptionId: Int?,
        val officeSimFingerprint: String?,
        val installCutoffMs: Long,
        val disclosureRequired: Boolean,
        val disclosureVersion: String,
        val disclosureLanguage: String,
        val v2Enabled: Boolean,
        val policyLeaseExpiresAtMs: Long?,
        val credentialExpiresAtMs: Long?,
        val purposeTokenExpiresAtMs: Long?,
    )

    private const val FILE = "anvatrix_call_native_config_v1"
    private const val KEY = "config_envelope"
    private const val AAD = "anvatrix:call:native-config:v1"
    private const val VERSION = 1
    private const val KEY_POLICY_LEASE = "flutter.anvatrix.bg_policy_lease_expires_at_ms"

    @Synchronized
    fun read(context: Context): Snapshot? = readUnlocked(context.applicationContext)

    /** Publish all compatibility keys only after observing one stable generation. */
    @Synchronized
    fun publishFromLegacy(context: Context): Snapshot? {
        val app = context.applicationContext
        val prefs = app.getSharedPreferences(CallSyncConfig.PREFS, Context.MODE_PRIVATE)
        val generationBefore = prefs.getLong(CallSyncPolicy.NATIVE_BG_CONFIG_GENERATION_KEY, 0L)
        val allowed = prefs.getBoolean(CallSyncConfig.KEY_ALLOWED, false)
        val baseUrl = prefs.getString(CallSyncConfig.KEY_BASE_URL, null)?.trim().orEmpty()
        val deviceId = prefs.getString(CallSyncConfig.KEY_DEVICE_ID, null)?.trim().orEmpty()
        val scope = prefs.getString(CallSyncConfig.KEY_TOKEN_SCOPE, null)?.trim().orEmpty()
        val officeSubRaw = prefs.getLong(CallSyncConfig.KEY_OFFICE_SUB, -1L)
        val credential = SecureTokenStore.readCredential(app, scope.takeIf(String::isNotEmpty))
        val candidate = Snapshot(
            allowed = allowed,
            baseUrl = CallSyncPolicy.clampUtf16(baseUrl, 2_048),
            deviceInstallId = CallSyncPolicy.clampUtf16(deviceId, 160),
            scope = CallSyncPolicy.clampUtf16(scope, 320),
            generation = generationBefore,
            officeSubscriptionId = officeSubRaw.takeIf { it in 0L..Int.MAX_VALUE.toLong() }?.toInt(),
            officeSimFingerprint = prefs.getString(
                CallSyncConfig.KEY_OFFICE_SIM_FINGERPRINT,
                null,
            )?.let(::normalizedLegacySimFingerprint),
            installCutoffMs = prefs.getLong(CallSyncConfig.KEY_INSTALL_CUTOFF, 0L).coerceAtLeast(0L),
            disclosureRequired = prefs.getBoolean(CallSyncConfig.KEY_DISCLOSURE_REQUIRED, false),
            disclosureVersion = CallSyncPolicy.clampUtf16(
                prefs.getString(CallSyncConfig.KEY_DISCLOSURE_VERSION, "") ?: "",
                80,
            ),
            disclosureLanguage = if (
                prefs.getString(CallSyncConfig.KEY_DISCLOSURE_LANGUAGE, "en") == "hi"
            ) "hi" else "en",
            v2Enabled = prefs.getBoolean(CallSyncConfig.KEY_V2_ENABLED, false),
            policyLeaseExpiresAtMs = CallSyncPolicy.policyLeaseExpiry(
                prefs.getLong(KEY_POLICY_LEASE, 0L).takeIf { it > 0L },
                credential?.tokenExpiresAtMs,
                credential?.credentialExpiresAtMs,
            ),
            credentialExpiresAtMs = credential?.credentialExpiresAtMs,
            purposeTokenExpiresAtMs = credential?.tokenExpiresAtMs,
        )
        val generationAfter = prefs.getLong(CallSyncPolicy.NATIVE_BG_CONFIG_GENERATION_KEY, 0L)
        if (generationBefore != generationAfter) return null
        if (!CallSyncPolicy.nativeConfigPublishable(
                candidate.allowed,
                candidate.baseUrl,
                candidate.deviceInstallId,
                candidate.scope,
            )
        ) return null
        return if (writeUnlocked(app, candidate)) candidate else null
    }

    /** Atomic epoch barrier used before worker cancellation and credential clearing. */
    @Synchronized
    fun invalidate(context: Context): Long {
        val app = context.applicationContext
        val prefs = app.getSharedPreferences(CallSyncConfig.PREFS, Context.MODE_PRIVATE)
        val current = readUnlocked(app)
        val previousGeneration = maxOf(
            current?.generation ?: 0L,
            prefs.getLong(CallSyncPolicy.NATIVE_BG_CONFIG_GENERATION_KEY, 0L),
        )
        val next = CallSyncPolicy.nextConfigGeneration(previousGeneration)
        val invalid = (current ?: Snapshot(
            allowed = false,
            baseUrl = "",
            deviceInstallId = "",
            scope = "",
            generation = previousGeneration,
            officeSubscriptionId = null,
            officeSimFingerprint = null,
            installCutoffMs = 0L,
            disclosureRequired = false,
            disclosureVersion = "",
            disclosureLanguage = "en",
            v2Enabled = false,
            policyLeaseExpiresAtMs = null,
            credentialExpiresAtMs = null,
            purposeTokenExpiresAtMs = null,
        )).copy(allowed = false, generation = next)
        if (!writeUnlocked(app, invalid)) {
            // A stale allowed envelope is worse than losing cached configuration: delete it so
            // every already-running generation check fails closed until the next foreground publish.
            app.getSharedPreferences(FILE, Context.MODE_PRIVATE).edit().remove(KEY).commit()
        }
        prefs.edit()
            .putBoolean(CallSyncConfig.KEY_ALLOWED, false)
            .putLong(CallSyncPolicy.NATIVE_BG_CONFIG_GENERATION_KEY, next)
            .commit()
        return next
    }

    @Synchronized
    fun updateCredentialMetadata(
        context: Context,
        credentialExpiresAtMs: Long?,
        purposeTokenExpiresAtMs: Long?,
    ) {
        val app = context.applicationContext
        val current = readUnlocked(app) ?: return
        writeUnlocked(
            app,
            current.copy(
                credentialExpiresAtMs = credentialExpiresAtMs,
                purposeTokenExpiresAtMs = purposeTokenExpiresAtMs,
                policyLeaseExpiresAtMs = CallSyncPolicy.policyLeaseExpiry(
                    null,
                    purposeTokenExpiresAtMs,
                    credentialExpiresAtMs,
                ),
            ),
        )
    }

    fun generationCurrent(context: Context, captured: Long): Boolean =
        read(context)?.let { it.allowed && it.generation == captured } == true

    private fun readUnlocked(context: Context): Snapshot? = try {
        val encoded = context.getSharedPreferences(FILE, Context.MODE_PRIVATE)
            .getString(KEY, null) ?: return null
        val json = JSONObject(
            CallSecretCrypto.decrypt(Base64.decode(encoded, Base64.NO_WRAP), AAD),
        )
        if (json.optInt("version", 0) != VERSION) return null
        Snapshot(
            allowed = json.optBoolean("allowed", false),
            baseUrl = json.optString("base_url", "").trim(),
            deviceInstallId = json.optString("device_install_id", "").trim(),
            scope = json.optString("scope", "").trim(),
            generation = json.optLong("generation", 0L),
            officeSubscriptionId = json.optIntOrNull("office_subscription_id"),
            officeSimFingerprint = json.optString("office_sim_fingerprint", "")
                .trim().takeIf(String::isNotEmpty),
            installCutoffMs = json.optLong("install_cutoff_ms", 0L).coerceAtLeast(0L),
            disclosureRequired = json.optBoolean("disclosure_required", false),
            disclosureVersion = json.optString("disclosure_version", ""),
            disclosureLanguage = if (json.optString("disclosure_language") == "hi") "hi" else "en",
            v2Enabled = json.optBoolean("v2_enabled", false),
            policyLeaseExpiresAtMs = json.optLongOrNull("policy_lease_expires_at_ms"),
            credentialExpiresAtMs = json.optLongOrNull("credential_expires_at_ms"),
            purposeTokenExpiresAtMs = json.optLongOrNull("purpose_token_expires_at_ms"),
        )
    } catch (_: Exception) {
        null
    }

    private fun writeUnlocked(context: Context, snapshot: Snapshot): Boolean = try {
        val json = JSONObject()
            .put("version", VERSION)
            .put("allowed", snapshot.allowed)
            .put("base_url", snapshot.baseUrl)
            .put("device_install_id", snapshot.deviceInstallId)
            .put("scope", snapshot.scope)
            .put("generation", snapshot.generation)
            .put("office_subscription_id", snapshot.officeSubscriptionId ?: JSONObject.NULL)
            .put("office_sim_fingerprint", snapshot.officeSimFingerprint ?: JSONObject.NULL)
            .put("install_cutoff_ms", snapshot.installCutoffMs)
            .put("disclosure_required", snapshot.disclosureRequired)
            .put("disclosure_version", snapshot.disclosureVersion)
            .put("disclosure_language", snapshot.disclosureLanguage)
            .put("v2_enabled", snapshot.v2Enabled)
            .put("policy_lease_expires_at_ms", snapshot.policyLeaseExpiresAtMs ?: JSONObject.NULL)
            .put("credential_expires_at_ms", snapshot.credentialExpiresAtMs ?: JSONObject.NULL)
            .put("purpose_token_expires_at_ms", snapshot.purposeTokenExpiresAtMs ?: JSONObject.NULL)
        val encrypted = CallSecretCrypto.encrypt(json.toString(), AAD)
        context.getSharedPreferences(FILE, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY, Base64.encodeToString(encrypted, Base64.NO_WRAP))
            .commit()
    } catch (_: Exception) {
        false
    }

    private fun JSONObject.optLongOrNull(key: String): Long? =
        if (!has(key) || isNull(key)) null else optLong(key).takeIf { it > 0L }

    private fun JSONObject.optIntOrNull(key: String): Int? =
        if (!has(key) || isNull(key)) null else optInt(key).takeIf { it >= 0 }

    /** Current values pass unchanged; a legacy raw ICCID is hashed before entering the envelope. */
    private fun normalizedLegacySimFingerprint(value: String): String? {
        val clean = value.trim().lowercase(Locale.US)
        if (Regex("^(icc|composite):[0-9a-f]{64}$").matches(clean)) return clean
        return CallLogScanner.simFingerprint(clean)
    }
}
