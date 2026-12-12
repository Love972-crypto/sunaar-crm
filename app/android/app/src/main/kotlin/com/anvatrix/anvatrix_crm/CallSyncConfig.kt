package com.anvatrix.anvatrix_crm

import android.content.Context

/** One immutable snapshot per worker run; generation checks close account/config races. */
internal data class CallSyncConfig(
    val allowed: Boolean,
    val baseUrl: String,
    val deviceInstallId: String,
    val scope: String,
    val scopeKey: String,
    val token: String?,
    val tokenScopeMismatch: Boolean,
    val credentialBindingMismatch: Boolean,
    val deviceCredential: String?,
    val credentialExpiresAtMs: Long?,
    val tokenExpiresAtMs: Long?,
    val policyLeaseExpiresAtMs: Long?,
    val generation: Long,
    val officeSubscriptionId: Int?,
    val officeSimFingerprint: String?,
    val installCutoffMs: Long,
    val disclosureRequired: Boolean,
    val disclosureVersion: String,
    val disclosureLanguage: String,
    val v2Enabled: Boolean,
) {
    fun stillCurrent(context: Context): Boolean {
        return CallNativeConfigStore.generationCurrent(context.applicationContext, generation)
    }

    companion object {
        const val PREFS = "FlutterSharedPreferences"
        const val KEY_ALLOWED = "flutter.anvatrix.bg_sync_allowed"
        const val KEY_BASE_URL = "flutter.anvatrix.api_base_url"
        const val KEY_DEVICE_ID = "flutter.anvatrix.device_id"
        const val KEY_OFFICE_SUB = "flutter.anvatrix.bg_office_sub_id"
        const val KEY_OFFICE_SIM_FINGERPRINT = "flutter.anvatrix.bg_office_sim_fingerprint"
        const val KEY_TOKEN_SCOPE = "flutter.anvatrix.bg_token_scope"
        const val KEY_INSTALL_CUTOFF = "flutter.anvatrix.call_sync.install_cutoff_ms"
        const val KEY_DISCLOSURE_REQUIRED = "flutter.anvatrix.bg_disclosure_required"
        const val KEY_DISCLOSURE_VERSION = "flutter.anvatrix.bg_disclosure_preamble_version"
        const val KEY_DISCLOSURE_LANGUAGE = "flutter.anvatrix.bg_disclosure_language"
        const val KEY_V2_ENABLED = "flutter.anvatrix.call_sync_v2_enabled"
        private const val LEGACY_TOKEN = "flutter.anvatrix.device_sync_token"

        fun load(context: Context): CallSyncConfig? {
            val ctx = context.applicationContext
            val prefs = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val native = CallNativeConfigStore.read(ctx)
                ?: CallNativeConfigStore.publishFromLegacy(ctx)
                ?: return null
            val baseUrl = native.baseUrl
            val deviceId = native.deviceInstallId
            if (!native.allowed || baseUrl.isEmpty() || deviceId.length < 8) return null

            val expectedScope = native.scope.takeIf { it.isNotEmpty() }
            var unscopedCredential = SecureTokenStore.readCredential(ctx)
            if (unscopedCredential == null) {
                val legacy = prefs.getString(LEGACY_TOKEN, null)?.trim()
                if (!legacy.isNullOrEmpty() && SecureTokenStore.writeDeviceSyncToken(ctx, legacy, expectedScope)) {
                    prefs.edit().remove(LEGACY_TOKEN).commit()
                    unscopedCredential = SecureTokenStore.readCredential(ctx)
                }
            } else if (
                expectedScope != null && unscopedCredential.scope == null &&
                CallSyncPolicy.credentialScopeFromJwt(unscopedCredential.token) == expectedScope &&
                SecureTokenStore.writeDeviceSyncToken(ctx, unscopedCredential.token, expectedScope)
            ) {
                // Safe one-time migration: the signed legacy token itself proves tenant+user scope.
                unscopedCredential = SecureTokenStore.readCredential(ctx)
            }
            val credential = if (expectedScope == null) {
                unscopedCredential
            } else {
                SecureTokenStore.readCredential(ctx, expectedScope)
            }
            val scope = expectedScope
                ?: credential?.scope
                ?: credential?.token?.let(CallSyncPolicy::credentialScopeFromJwt)
                ?: return null
            return CallSyncConfig(
                allowed = true,
                baseUrl = baseUrl,
                deviceInstallId = CallSyncPolicy.clampUtf16(deviceId, 160),
                scope = scope,
                scopeKey = CallSyncPolicy.storageScopeKey(scope, deviceId),
                token = credential?.token,
                tokenScopeMismatch = expectedScope != null && unscopedCredential != null && credential == null,
                credentialBindingMismatch = credential?.deviceCredential != null &&
                    credential.deviceInstallId != deviceId,
                deviceCredential = credential?.deviceCredential,
                credentialExpiresAtMs = credential?.credentialExpiresAtMs,
                tokenExpiresAtMs = credential?.tokenExpiresAtMs,
                policyLeaseExpiresAtMs = native.policyLeaseExpiresAtMs,
                generation = native.generation,
                officeSubscriptionId = native.officeSubscriptionId,
                officeSimFingerprint = native.officeSimFingerprint,
                installCutoffMs = native.installCutoffMs,
                disclosureRequired = native.disclosureRequired,
                disclosureVersion = native.disclosureVersion,
                disclosureLanguage = native.disclosureLanguage,
                v2Enabled = native.v2Enabled,
            )
        }

        /** Synchronous logout/account-switch epoch barrier for already-running native workers. */
        @Synchronized
        fun invalidate(context: Context) {
            CallNativeConfigStore.invalidate(context.applicationContext)
        }
    }
}
