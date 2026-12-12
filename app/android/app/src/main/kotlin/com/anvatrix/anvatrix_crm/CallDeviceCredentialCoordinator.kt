package com.anvatrix.anvatrix_crm

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.time.Instant

/** Rotates the opaque device credential and short-lived call purpose token as one Keystore value. */
internal object CallDeviceCredentialCoordinator {
    sealed class Outcome {
        data class Ready(val token: String) : Outcome()
        data class Retry(val status: String, val retryAfterMs: Long? = null) : Outcome()
        data class Halt(val status: String) : Outcome()
        data object AuthDead : Outcome()
    }

    private const val RENEW_EARLY_MS = 2L * 60 * 60 * 1000
    private const val MIN_USABLE_TOKEN_MS = 2L * 60 * 1000

    fun resolve(context: Context, config: CallSyncConfig, force: Boolean = false): Outcome {
        if (config.credentialBindingMismatch) return Outcome.Halt("credential_install_mismatch")
        val token = config.token
        val deviceCredential = config.deviceCredential
        if (deviceCredential.isNullOrEmpty()) {
            return if (token.isNullOrEmpty()) Outcome.AuthDead else Outcome.Ready(token)
        }

        val now = System.currentTimeMillis()
        val tokenExpiry = config.tokenExpiresAtMs
            ?: token?.let(CallSyncPolicy::jwtExpiryMillis)
        val shouldRenew = force || token.isNullOrEmpty() || tokenExpiry == null ||
            tokenExpiry <= now + RENEW_EARLY_MS ||
            (config.credentialExpiresAtMs != null && config.credentialExpiresAtMs <= now)
        if (!shouldRenew) return Outcome.Ready(token)

        val renewed = renew(context, config, deviceCredential, now)
        // A proactive renewal transport failure must not disable an otherwise-valid purpose token.
        if (!force && renewed is Outcome.Retry && token != null && tokenExpiry != null &&
            tokenExpiry > now + MIN_USABLE_TOKEN_MS
        ) {
            return Outcome.Ready(token)
        }
        return renewed
    }

    private fun renew(
        context: Context,
        config: CallSyncConfig,
        deviceCredential: String,
        nowMs: Long,
    ): Outcome = synchronized(DeviceCredentialRenewGate.lock) {
        // Movement rotates the SAME install credential. Re-read inside the single-flight gate so
        // a rotation that just committed is what gets presented (and CAS-expected), not a stale
        // config snapshot — a stale presentation would burn the server-side anchor for nothing.
        val activeCredential = SecureTokenStore.readCredential(context, config.scope)
            ?.takeIf { it.deviceInstallId == config.deviceInstallId }
            ?.deviceCredential
            ?.takeIf { it.isNotEmpty() }
            ?: deviceCredential
        var connection: HttpURLConnection? = null
        return@synchronized try {
            connection = (URL("${config.baseUrl.trimEnd('/')}/v1/mobile/devices/renew")
                .openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 15_000
                readTimeout = 30_000
                doOutput = true
                setRequestProperty("Content-Type", "application/json")
            }
            val body = JSONObject()
                .put("device_credential", activeCredential)
                .put("requested_purposes", JSONArray().put("call_sync"))
                .put("app_version", appVersion(context))
            connection.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
            val code = connection.responseCode
            when {
                code in 200..299 -> {
                    val text = connection.inputStream.bufferedReader().use { it.readText() }
                    val response = if (text.isEmpty()) JSONObject() else JSONObject(text)
                    val rotatedCredential = response.optString("device_credential", "").trim()
                    val purposeToken = response.optJSONObject("purpose_tokens")
                        ?.optString("call_sync", "")?.trim().orEmpty()
                    val credentialExpiresAtMs = response.optString("credential_expires_at", "")
                        .trim().takeIf { it.isNotEmpty() }
                        ?.let { runCatching { Instant.parse(it).toEpochMilli() }.getOrNull() }
                    val expirySeconds = response.optJSONObject("purpose_token_expiry_seconds")
                        ?.optLong("call_sync", 0L)
                        ?.takeIf { it > 0L }
                        ?: response.optLong("purpose_token_expires_in_seconds", 0L).takeIf { it > 0L }
                    val jwtExpiresAtMs = CallSyncPolicy.jwtExpiryMillis(purposeToken)
                    if (
                        rotatedCredential.length < 50 ||
                        purposeToken.isEmpty() ||
                        credentialExpiresAtMs == null || credentialExpiresAtMs <= nowMs ||
                        expirySeconds == null ||
                        jwtExpiresAtMs == null || jwtExpiresAtMs <= nowMs + MIN_USABLE_TOKEN_MS ||
                        CallSyncPolicy.credentialScopeFromJwt(purposeToken) != config.scope ||
                        CallSyncPolicy.deviceInstallIdFromJwt(purposeToken) != config.deviceInstallId
                    ) {
                        Outcome.Halt("credential_renew_response_invalid")
                    } else if (!config.stillCurrent(context)) {
                        Outcome.Retry("config_changed")
                    } else {
                        val advertisedExpiresAtMs = nowMs +
                            expirySeconds.coerceAtMost(7L * 24 * 60 * 60) * 1000L
                        val tokenExpiresAtMs = minOf(advertisedExpiresAtMs, jwtExpiresAtMs)
                        val stored = SecureTokenStore.rotateDeviceEnrollment(
                            context = context,
                            expectedScope = config.scope,
                            expectedDeviceInstallId = config.deviceInstallId,
                            expectedDeviceCredential = activeCredential,
                            token = purposeToken,
                            deviceCredential = rotatedCredential,
                            credentialExpiresAtMs = credentialExpiresAtMs,
                            tokenExpiresAtMs = tokenExpiresAtMs,
                        )
                        if (stored) {
                            CallNativeConfigStore.updateCredentialMetadata(
                                context,
                                credentialExpiresAtMs,
                                tokenExpiresAtMs,
                            )
                            CallSyncDiagnostics.resetAuthDeadStreak(context)
                            Outcome.Ready(purposeToken)
                        } else {
                            Outcome.Retry("credential_store_race")
                        }
                    }
                }
                code == 401 || code == 403 -> Outcome.AuthDead
                code == 408 || code == 425 || code == 429 || code in 500..599 -> Outcome.Retry(
                    if (code == 429) "credential_rate_limited" else "credential_server_retry",
                    CallSyncPolicy.retryAfterMillis(connection.getHeaderField("Retry-After")),
                )
                else -> Outcome.Halt("credential_server_rejected_$code")
            }
        } catch (_: Exception) {
            Outcome.Retry("credential_network")
        } finally {
            connection?.disconnect()
        }
    }

    private fun appVersion(context: Context): String = try {
        context.packageManager.getPackageInfo(context.packageName, 0).versionName ?: ""
    } catch (_: Exception) {
        ""
    }
}
