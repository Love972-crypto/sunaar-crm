package com.anvatrix.anvatrix_crm

import android.content.Context
import android.os.Build
import android.provider.Settings
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.time.Instant

/** Purpose-token, exact-session control heartbeat. Its request intentionally contains no location. */
internal object MovementControlClient {
    sealed interface Result {
        data class Directive(val decision: MovementControlDecision) : Result
        data class Unauthorized(val detail: String) : Result
        data class Transient(val detail: String) : Result
        data class Permanent(val detail: String) : Result
    }

    fun post(
        context: Context,
        config: MovementPointStore.SessionConfig,
        queue: MovementPointStore.QueueStats,
        readiness: MovementReadiness.Snapshot,
        subscribed: Boolean,
        locationAvailable: Boolean,
        statusOverride: String? = null,
    ): Result {
        val body = JSONObject(
            requestFields(
                queue = queue,
                readiness = readiness,
                subscribed = subscribed,
                locationAvailable = locationAvailable,
                statusOverride = statusOverride,
                appVersion = appVersion(context),
                apiVersion = CONTROL_API_VERSION,
                bootGeneration = bootGeneration(context),
            ),
        ).toString()

        val first = postOnce(config, body)
        if (first !is Result.Unauthorized) return first
        val renewed = renew(context, config) ?: return first
        if (!MovementPointStore.updateToken(context, config.sessionId, renewed)) {
            return Result.Transient("movement_token_store_race")
        }
        return postOnce(config.copy(token = renewed), body)
    }

    private fun postOnce(config: MovementPointStore.SessionConfig, body: String): Result {
        var connection: HttpURLConnection? = null
        return try {
            val encodedSession = URLEncoder.encode(config.sessionId, Charsets.UTF_8.name())
            connection = (URL("${config.baseUrl.trimEnd('/')}/v1/movement/sessions/" +
                "$encodedSession/control").openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 5_000
                readTimeout = 10_000
                doOutput = true
                setRequestProperty("Content-Type", "application/json")
                setRequestProperty("Authorization", "Bearer ${config.token}")
            }
            connection.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            when (val code = connection.responseCode) {
                in 200..299 -> parseDirective(connection, config.sessionId)
                401, 403 -> Result.Unauthorized(readError(connection) ?: "control_unauthorized")
                408, 425, 429 -> Result.Transient(readError(connection) ?: "control_http_$code")
                in 500..599 -> Result.Transient(readError(connection) ?: "control_http_$code")
                else -> Result.Permanent(readError(connection) ?: "control_http_$code")
            }
        } catch (error: Exception) {
            Log.w(TAG, "movement control heartbeat failed", error)
            Result.Transient("control_network_failure")
        } finally {
            connection?.disconnect()
        }
    }

    /**
     * Rotate the shared install credential, but keep any call purpose token in its own slot.
     * Single-flighted with the call-sync coordinator (same credential, same store) and reentrant
     * for its own store-race retry. Internal: MovementUploadWorker uses it as a one-shot rescue.
     */
    internal fun renew(
        context: Context,
        config: MovementPointStore.SessionConfig,
        retryStoreRace: Boolean = true,
    ): String? = synchronized(DeviceCredentialRenewGate.lock) {
        renewLocked(context, config, retryStoreRace)
    }

    private fun renewLocked(
        context: Context,
        config: MovementPointStore.SessionConfig,
        retryStoreRace: Boolean,
    ): String? {
        val current = SecureTokenStore.readCredential(context) ?: return null
        val scope = current.scope ?: return null
        val installId = current.deviceInstallId ?: return null
        val deviceCredential = current.deviceCredential ?: return null
        var connection: HttpURLConnection? = null
        return try {
            connection = (URL("${config.baseUrl.trimEnd('/')}/v1/mobile/devices/renew")
                .openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 15_000
                readTimeout = 30_000
                doOutput = true
                setRequestProperty("Content-Type", "application/json")
            }
            val body = JSONObject()
                .put("device_credential", deviceCredential)
                .put("requested_purposes", JSONArray().put("movement_tracking"))
                .put("movement_session_id", config.sessionId)
                .put("app_version", appVersion(context))
            connection.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
            if (connection.responseCode !in 200..299) return null
            val response = JSONObject(
                connection.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() },
            )
            val rotatedCredential = response.optString("device_credential").trim()
            val movementToken = response.optJSONObject("purpose_tokens")
                ?.optString("movement_tracking")?.trim().orEmpty()
            val credentialExpiresAtMs = response.optString("credential_expires_at").trim()
                .takeIf(String::isNotEmpty)
                ?.let { runCatching { Instant.parse(it).toEpochMilli() }.getOrNull() }
            val nowMs = System.currentTimeMillis()
            val movementTokenExpiresAtMs = CallSyncPolicy.jwtExpiryMillis(movementToken)
            if (
                rotatedCredential.length < 50 || movementToken.isEmpty() ||
                credentialExpiresAtMs == null || credentialExpiresAtMs <= nowMs ||
                movementTokenExpiresAtMs == null || movementTokenExpiresAtMs <= nowMs + 60_000L ||
                CallSyncPolicy.credentialScopeFromJwt(movementToken) != scope ||
                CallSyncPolicy.deviceInstallIdFromJwt(movementToken) != installId ||
                CallSyncPolicy.movementSessionIdFromJwt(movementToken) != config.sessionId
            ) return null
            val stored = SecureTokenStore.rotateDeviceCredential(
                context = context,
                expectedScope = scope,
                expectedDeviceInstallId = installId,
                expectedDeviceCredential = deviceCredential,
                deviceCredential = rotatedCredential,
                credentialExpiresAtMs = credentialExpiresAtMs,
            )
            if (stored) {
                CallNativeConfigStore.updateCredentialMetadata(
                    context,
                    credentialExpiresAtMs,
                    SecureTokenStore.readCredential(context, scope)?.tokenExpiresAtMs,
                )
                return movementToken
            }

            // A call worker may have won the shared credential rotation while this request was in
            // flight. Retry once from that newly committed credential instead of pausing a healthy
            // movement with a false authorization failure.
            val latest = SecureTokenStore.readCredential(context, scope)
            if (
                retryStoreRace && latest?.deviceInstallId == installId &&
                !latest.deviceCredential.isNullOrEmpty() &&
                latest.deviceCredential != deviceCredential
            ) {
                renew(context, config, retryStoreRace = false)
            } else {
                null
            }
        } catch (error: Exception) {
            Log.w(TAG, "movement credential renewal failed", error)
            null
        } finally {
            connection?.disconnect()
        }
    }

    private fun appVersion(context: Context): String = try {
        context.packageManager.getPackageInfo(context.packageName, 0).versionName ?: ""
    } catch (_: Exception) {
        ""
    }

    /** Exact request allowlist: credentials stay in the header and coordinates never enter JSON. */
    internal fun requestFields(
        queue: MovementPointStore.QueueStats,
        readiness: MovementReadiness.Snapshot,
        subscribed: Boolean,
        locationAvailable: Boolean,
        statusOverride: String? = null,
        appVersion: String = "unknown",
        apiVersion: String = CONTROL_API_VERSION,
        bootGeneration: Int = 0,
    ): Map<String, Any> {
        val queueLevel = MovementQueueCapacityPolicy.levelForStored(
            queue.totalCount,
            queue.totalBytes,
        )
        val statusCode = statusOverride ?: MovementControlPolicy.statusCode(
            queueLevel = queueLevel,
            foregroundPermissionGranted = readiness.foregroundLocationGranted &&
                readiness.notificationGranted,
            providerEnabled = readiness.providerEnabled,
            batteryRestricted = readiness.batteryRestricted,
            subscribed = subscribed,
            locationAvailable = locationAvailable,
        )
        return linkedMapOf<String, Any>(
            "status_code" to statusCode,
            "backlog_count" to queue.sessionCount.coerceIn(0L, 100_000L),
        ).apply {
            queue.oldestPendingAtMs?.takeIf { it > 0L }?.let {
                put("oldest_pending_at", isoUtc(it))
            }
            put("permission_state", readiness.permissionState)
            put("battery_restricted", readiness.batteryRestricted)
            put("provider_state", readiness.providerState)
            put("app_version", appVersion.trim().take(40).ifEmpty { "unknown" })
            put("api_version", apiVersion.trim().take(40).ifEmpty { CONTROL_API_VERSION })
            put("boot_generation", bootGeneration.coerceAtLeast(0))
        }
    }

    /** Android's monotonic, PII-free boot counter; zero is the fail-safe legacy fallback. */
    private fun bootGeneration(context: Context): Int = try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT, 0)
                .coerceAtLeast(0)
        } else {
            0
        }
    } catch (_: Exception) {
        0
    }

    private fun parseDirective(connection: HttpURLConnection, expectedSessionId: String): Result {
        val json = try {
            val raw = connection.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
            JSONObject(raw)
        } catch (_: Exception) {
            return Result.Permanent("control_response_invalid")
        }
        val responseSessionId = json.optString("session_id").trim().takeIf(String::isNotEmpty)
        val directive = json.optString("control").trim().takeIf(String::isNotEmpty)
        val token = json.optString("movement_token").trim().takeIf(String::isNotEmpty)
        return Result.Directive(
            MovementControlPolicy.decide(
                expectedSessionId = expectedSessionId,
                responseSessionId = responseSessionId,
                control = directive,
                replacementToken = token,
            ),
        )
    }

    private fun readError(connection: HttpURLConnection): String? {
        val raw = try {
            connection.errorStream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }
        } catch (_: Exception) {
            null
        } ?: return null
        return try {
            JSONObject(raw).optString("error").trim().takeIf(String::isNotEmpty)
        } catch (_: Exception) {
            null
        }
    }

    private fun isoUtc(timestampMs: Long): String =
        SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US).apply {
            timeZone = TimeZone.getTimeZone("UTC")
        }.format(Date(timestampMs))

    private const val TAG = "MovementControl"
    private const val CONTROL_API_VERSION = "movement-control-v1"
}
