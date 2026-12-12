package com.anvatrix.anvatrix_crm

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.location.LocationManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : FlutterActivity() {
    private lateinit var callLogReader: CallLogReader
    private val movementStatusExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "movement-status").apply { isDaemon = true }
    }
    private var pendingMovementPermissionResult: MethodChannel.Result? = null

    // Day 59: create the FCM notification channel the backend targets.
    // backend/src/firebase.js sends every push with channelId = "anvatrix_default".
    // On Android 8+ (API 26+) a push to a channel that does NOT exist is SILENTLY
    // DROPPED — which is why no notification (punch reminders, SLA, corrections) has
    // ever shown on a modern device. Creating the channel here (idempotent) fixes it.
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        callLogReader = CallLogReader(this)
        callLogReader.register(flutterEngine)

        // Day 107 — bridge for the Keystore-encrypted device-sync token store (SecureTokenStore). The
        // Flutter app writes/clears the long-lived token here (CallSyncApi.ensureDeviceSyncToken /
        // AppState.clear) instead of plaintext SharedPreferences; the headless CallSyncWorker reads
        // the SAME store directly. Channel name MUST match the Dart side (CallSyncApi._secureStore).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SECURE_STORE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "writeDeviceSyncToken", "writeDeviceEnrollment" -> {
                        val token = call.argument<String>("token")?.trim()
                        val scope = call.argument<String>("scope")?.trim()?.takeIf { it.isNotEmpty() }
                        val deviceCredential = call.argument<String>("deviceCredential")
                            ?.trim()?.takeIf { it.isNotEmpty() }
                        val credentialExpiresAtMs = call.argument<Number>("credentialExpiresAtMs")?.toLong()
                        val purposeTokenExpiresAtMs = call.argument<Number>("purposeTokenExpiresAtMs")?.toLong()
                        val deviceInstallId = call.argument<String>("deviceInstallId")
                            ?.trim()?.takeIf { it.isNotEmpty() }
                        val preserveCallTokenWhenAbsent =
                            call.argument<Boolean>("preserveCallTokenWhenAbsent") == true
                        if (call.method == "writeDeviceSyncToken" && token.isNullOrEmpty()) {
                            CallSyncConfig.invalidate(applicationContext)
                            CallSyncWorker.cancelAll(applicationContext)
                            SecureTokenStore.clearDeviceSyncToken(applicationContext)
                            CallNativeConfigStore.updateCredentialMetadata(
                                applicationContext,
                                null,
                                null,
                            )
                            CallSyncDiagnostics.clear(applicationContext)
                            result.success(true)
                        } else {
                            if (call.method == "writeDeviceEnrollment" && (
                                    scope == null || deviceCredential == null ||
                                        credentialExpiresAtMs == null || deviceInstallId == null ||
                                        (!token.isNullOrEmpty() && purposeTokenExpiresAtMs == null)
                                    )
                            ) {
                                result.error(
                                    "invalid_device_enrollment",
                                    "Scope, install id, credential, and applicable expiries are required.",
                                    null,
                                )
                                return@setMethodCallHandler
                            }
                            val previous = SecureTokenStore.readCredential(applicationContext)
                            val sameOwner = scope != null && previous != null &&
                                previous.scope == scope &&
                                (deviceInstallId == null || previous.deviceInstallId == null ||
                                    previous.deviceInstallId == deviceInstallId)
                            if (scope != null && previous != null && !sameOwner && (
                                    previous.scope != scope ||
                                        (deviceInstallId != null && previous.deviceInstallId != null &&
                                            previous.deviceInstallId != deviceInstallId)
                                    )
                            ) {
                                // Fail closed before an account switch can drain the previous user's
                                // queue under the new user's credential. The encrypted old-account
                                // queue remains available if that same account+install signs in again.
                                CallSyncConfig.invalidate(applicationContext)
                                CallSyncWorker.cancelAll(applicationContext)
                                CallSyncDiagnostics.clear(applicationContext)
                            }
                            val effectiveToken = token?.takeIf { it.isNotEmpty() }
                                ?: previous?.token?.takeIf {
                                    preserveCallTokenWhenAbsent && sameOwner && it.isNotEmpty()
                                }.orEmpty()
                            val effectiveTokenExpiry = purposeTokenExpiresAtMs
                                ?: previous?.tokenExpiresAtMs?.takeIf {
                                    preserveCallTokenWhenAbsent && sameOwner && effectiveToken.isNotEmpty()
                                }
                            val stored = SecureTokenStore.writeDeviceSyncToken(
                                context = applicationContext,
                                token = effectiveToken,
                                scope = scope,
                                deviceCredential = deviceCredential,
                                credentialExpiresAtMs = credentialExpiresAtMs,
                                tokenExpiresAtMs = effectiveTokenExpiry,
                                deviceInstallId = deviceInstallId,
                            )
                            if (stored) {
                                CallNativeConfigStore.updateCredentialMetadata(
                                    applicationContext,
                                    credentialExpiresAtMs,
                                    effectiveTokenExpiry,
                                )
                            }
                            if (stored && effectiveToken.isNotEmpty()) {
                                CallSyncWorker.enqueuePeriodic(applicationContext)
                                CallCaptureWorker.enqueueNow(applicationContext)
                            } else if (stored) {
                                CallSyncConfig.invalidate(applicationContext)
                                CallSyncWorker.cancelAll(applicationContext)
                            }
                            result.success(stored)
                        }
                    }
                    "hasDeviceSyncToken" -> {
                        val scope = call.argument<String>("scope")?.trim().orEmpty()
                        val installId = call.argument<String>("deviceInstallId")?.trim().orEmpty()
                        val credential = SecureTokenStore.readCredential(applicationContext, scope)
                        val nowMs = System.currentTimeMillis()
                        result.success(
                            scope.isNotEmpty() && credential != null &&
                                CallSyncPolicy.callEnrollmentUsable(
                                    purposeToken = credential.token,
                                    deviceCredential = credential.deviceCredential,
                                    credentialExpiresAtMs = credential.credentialExpiresAtMs,
                                    purposeTokenExpiresAtMs = credential.tokenExpiresAtMs,
                                    nowMs = nowMs,
                                ) &&
                                (installId.isEmpty() || credential.deviceInstallId == null ||
                                    credential.deviceInstallId == installId),
                        )
                    }
                    "getDeviceEnrollmentStatus" -> result.success(
                        SecureTokenStore.enrollmentStatus(
                            applicationContext,
                            call.argument<String>("scope")?.trim(),
                            call.argument<String>("deviceInstallId")?.trim(),
                        ),
                    )
                    "clearDeviceSyncToken" -> {
                        CallSyncConfig.invalidate(applicationContext)
                        CallSyncWorker.cancelAll(applicationContext)
                        SecureTokenStore.clearDeviceSyncToken(applicationContext)
                        CallNativeConfigStore.updateCredentialMetadata(
                            applicationContext,
                            null,
                            null,
                        )
                        CallSyncDiagnostics.clear(applicationContext)
                        result.success(true)
                    }
                    "getCallSyncDiagnostics" ->
                        result.success(CallSyncDiagnostics.snapshot(applicationContext))
                    "reconcileCallSync" -> {
                        val published = CallNativeConfigStore.publishFromLegacy(applicationContext)
                        if (published?.allowed == true) {
                            CallSyncWorker.enqueuePeriodic(applicationContext)
                            CallCaptureWorker.enqueueNow(applicationContext)
                        }
                        result.success(published != null)
                    }
                    else -> result.notImplemented()
                }
            }

        // GPStacking Phase 6 — start/stop the out-of-branch movement GPS foreground collector. Dart
        // calls "start" (with the session's movement_token + endpoint + interval) after POST /start,
        // and "stop" on complete / force-stop. Channel name MUST match the Dart side (MovementTracker).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, MOVEMENT_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "rememberPendingStop" -> {
                        val scope = call.argument<String>("scope")?.trim().orEmpty()
                        val sessionId = call.argument<String>("sessionId")?.trim().orEmpty()
                        val requestId = call.argument<String>("requestId")?.trim()
                            ?.takeIf { it.isNotEmpty() }
                        if (scope.isEmpty() || sessionId.isEmpty()) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        val mainHandler = Handler(Looper.getMainLooper())
                        try {
                            movementStatusExecutor.execute {
                                val remembered = try {
                                    MovementSessionUploadGate.withSession(sessionId) {
                                        val freeze = MovementPointStore.freezeForLogout(
                                            applicationContext,
                                            sessionId,
                                        )
                                        val stored = freeze != null &&
                                            MovementPendingStopStore.remember(
                                                applicationContext,
                                                scope,
                                                sessionId,
                                                requestId,
                                                freeze.eligibleThroughPointId,
                                            )
                                        if (!stored && freeze != null) {
                                            MovementPointStore.restoreAfterLogoutMarkerFailure(
                                                applicationContext,
                                                sessionId,
                                                freeze,
                                            )
                                        }
                                        stored
                                    }
                                } catch (_: Exception) {
                                    false
                                }
                                mainHandler.post { result.success(remembered) }
                            }
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "preparePendingDrain" -> {
                        val scope = call.argument<String>("scope")?.trim().orEmpty()
                        val sessionId = call.argument<String>("sessionId")?.trim().orEmpty()
                        val movementToken = call.argument<String>("movementToken")?.trim().orEmpty()
                        val eligibleThroughPointId =
                            call.argument<Number>("eligibleThroughPointId")?.toLong() ?: -1L
                        if (
                            scope.isEmpty() || sessionId.isEmpty() || movementToken.isEmpty() ||
                            eligibleThroughPointId < 0L
                        ) {
                            result.success(mapOf(
                                "ok" to false,
                                "code" to "invalid_arguments",
                                "sessionId" to sessionId,
                            ))
                            return@setMethodCallHandler
                        }
                        val mainHandler = Handler(Looper.getMainLooper())
                        try {
                            movementStatusExecutor.execute {
                                val lookup = MovementPendingStopStore.lookup(
                                    applicationContext,
                                    scope,
                                )
                                val pending = lookup.pending
                                var wasUploadPaused: Boolean? = null
                                var rowPresent: Boolean? = null
                                var remaining: Long? = null
                                val code = when {
                                    lookup.status == MovementPendingStopStore.LookupStatus.CORRUPT ->
                                        "pending_stop_corrupt"
                                    pending == null || pending.sessionId != sessionId ||
                                        pending.eligibleThroughPointId != eligibleThroughPointId ->
                                        "pending_stop_mismatch"
                                    !MovementControlPolicy.pendingDrainTokenMatches(
                                        scope,
                                        sessionId,
                                        movementToken,
                                    ) -> "invalid_movement_token"
                                    else -> {
                                        val prepared = try {
                                            MovementSessionUploadGate.withSession(sessionId) {
                                                val before = MovementPointStore.pendingDrainState(
                                                    applicationContext,
                                                    sessionId,
                                                    eligibleThroughPointId,
                                                )
                                                wasUploadPaused = before?.uploadPaused
                                                rowPresent = before?.rowPresent
                                                when {
                                                    before == null -> false
                                                    !before.rowPresent ->
                                                        before.stats.eligiblePointCount == 0L &&
                                                            before.stats.ineligiblePointCount == 0L
                                                    else -> MovementPointStore.preparePendingDrain(
                                                        applicationContext,
                                                        sessionId,
                                                        movementToken,
                                                        eligibleThroughPointId,
                                                    )
                                                }
                                            }
                                        } catch (_: Exception) {
                                            false
                                        }
                                        if (prepared) {
                                            val after = MovementPointStore.pendingDrainState(
                                                applicationContext,
                                                sessionId,
                                                eligibleThroughPointId,
                                            )
                                            remaining = after?.stats?.eligiblePointCount
                                            // A rowless exact marker means a concurrent final upload
                                            // already drained and cleaned this session. Never recreate
                                            // credentials or schedule a guessed session in that case.
                                            if (rowPresent == true) {
                                                MovementUploadWorker.enqueue(
                                                    applicationContext,
                                                    sessionId,
                                                    immediate = true,
                                                )
                                            }
                                            "drain_prepared"
                                        } else {
                                            "storage_error"
                                        }
                                    }
                                }
                                if (code == "drain_prepared" && remaining == null) {
                                    remaining = MovementPointStore.pendingDrainStats(
                                        applicationContext,
                                        sessionId,
                                        eligibleThroughPointId,
                                    )?.eligiblePointCount
                                }
                                mainHandler.post {
                                    result.success(mapOf(
                                        "ok" to (code == "drain_prepared"),
                                        "code" to code,
                                        "sessionId" to sessionId,
                                        "remainingPointCount" to remaining,
                                        "rowPresent" to rowPresent,
                                        "wasUploadPaused" to wasUploadPaused,
                                    ))
                                }
                            }
                        } catch (_: Exception) {
                            result.success(mapOf(
                                "ok" to false,
                                "code" to "bridge_unavailable",
                                "sessionId" to sessionId,
                            ))
                        }
                    }
                    "pendingDrainStatus" -> {
                        val scope = call.argument<String>("scope")?.trim().orEmpty()
                        val sessionId = call.argument<String>("sessionId")?.trim().orEmpty()
                        if (scope.isEmpty() || sessionId.isEmpty()) {
                            result.success(mapOf(
                                "ok" to false,
                                "code" to "invalid_arguments",
                                "sessionId" to sessionId,
                                "drained" to false,
                            ))
                            return@setMethodCallHandler
                        }
                        val mainHandler = Handler(Looper.getMainLooper())
                        try {
                            movementStatusExecutor.execute {
                                val lookup = MovementPendingStopStore.lookup(
                                    applicationContext,
                                    scope,
                                )
                                val pending = lookup.pending
                                val markerMatches = pending?.sessionId == sessionId
                                val state = if (markerMatches) {
                                    MovementPointStore.pendingDrainState(
                                        applicationContext,
                                        sessionId,
                                        requireNotNull(pending).eligibleThroughPointId,
                                    )
                                } else {
                                    null
                                }
                                val active = state?.collectorActive == true
                                val code = if (
                                    lookup.status == MovementPendingStopStore.LookupStatus.CORRUPT
                                ) {
                                    "pending_stop_corrupt"
                                } else MovementControlPolicy.pendingDrainStatusCode(
                                    markerMatches = markerMatches,
                                    stateAvailable = state != null,
                                    rowPresent = state?.rowPresent == true,
                                    collectorActive = active,
                                    eligiblePointCount = state?.stats?.eligiblePointCount ?: 0L,
                                    ineligiblePointCount = state?.stats?.ineligiblePointCount ?: 0L,
                                )
                                mainHandler.post {
                                    result.success(mapOf(
                                        "ok" to (code == "drained" || code == "drain_pending"),
                                        "code" to code,
                                        "sessionId" to sessionId,
                                        "eligibleThroughPointId" to pending?.eligibleThroughPointId,
                                        "remainingPointCount" to state?.stats?.eligiblePointCount,
                                        "ineligiblePointCount" to state?.stats?.ineligiblePointCount,
                                        "drained" to (code == "drained"),
                                        "active" to active,
                                        "rowPresent" to state?.rowPresent,
                                        "uploadPaused" to state?.uploadPaused,
                                        "pauseReason" to state?.pauseReason,
                                    ))
                                }
                            }
                        } catch (_: Exception) {
                            result.success(mapOf(
                                "ok" to false,
                                "code" to "bridge_unavailable",
                                "sessionId" to sessionId,
                                "drained" to false,
                            ))
                        }
                    }
                    "expirePendingDrain" -> {
                        val scope = call.argument<String>("scope")?.trim().orEmpty()
                        val sessionId = call.argument<String>("sessionId")?.trim().orEmpty()
                        val eligibleThroughPointId =
                            call.argument<Number>("eligibleThroughPointId")?.toLong() ?: -1L
                        if (scope.isEmpty() || sessionId.isEmpty() || eligibleThroughPointId < 0L) {
                            result.success(mapOf(
                                "ok" to false,
                                "code" to "invalid_arguments",
                                "sessionId" to sessionId,
                                "drained" to false,
                            ))
                            return@setMethodCallHandler
                        }
                        val mainHandler = Handler(Looper.getMainLooper())
                        try {
                            movementStatusExecutor.execute {
                                val lookup = MovementPendingStopStore.lookup(
                                    applicationContext,
                                    scope,
                                )
                                val pending = lookup.pending
                                val markerMatches = pending?.sessionId == sessionId &&
                                    pending.eligibleThroughPointId == eligibleThroughPointId
                                val expired = if (markerMatches) {
                                    try {
                                        MovementSessionUploadGate.withSession(sessionId) {
                                            MovementPointStore.expirePendingDrain(
                                                applicationContext,
                                                sessionId,
                                            )
                                        }
                                    } catch (_: Exception) {
                                        false
                                    }
                                } else {
                                    false
                                }
                                val code = when {
                                    lookup.status == MovementPendingStopStore.LookupStatus.CORRUPT ->
                                        "pending_stop_corrupt"
                                    !markerMatches -> "pending_stop_mismatch"
                                    expired -> "drain_expired"
                                    else -> "storage_error"
                                }
                                mainHandler.post {
                                    result.success(mapOf(
                                        "ok" to expired,
                                        "code" to code,
                                        "sessionId" to sessionId,
                                        "eligibleThroughPointId" to eligibleThroughPointId,
                                        "remainingPointCount" to if (expired) 0L else null,
                                        "drained" to expired,
                                        "active" to false,
                                    ))
                                }
                            }
                        } catch (_: Exception) {
                            result.success(mapOf(
                                "ok" to false,
                                "code" to "bridge_unavailable",
                                "sessionId" to sessionId,
                                "drained" to false,
                            ))
                        }
                    }
                    "pendingStop" -> {
                        val scope = call.argument<String>("scope")?.trim().orEmpty()
                        val lookup = MovementPendingStopStore.lookup(applicationContext, scope)
                        result.success(when (lookup.status) {
                            MovementPendingStopStore.LookupStatus.ABSENT -> null
                            MovementPendingStopStore.LookupStatus.CORRUPT -> mapOf(
                                "lookupStatus" to "corrupt",
                                "code" to "pending_stop_corrupt",
                            )
                            MovementPendingStopStore.LookupStatus.PRESENT ->
                                requireNotNull(lookup.pending).let {
                                mapOf(
                                    "lookupStatus" to "present",
                                    "scope" to it.scope,
                                    "sessionId" to it.sessionId,
                                    "requestId" to it.requestId,
                                    "requestedAtMs" to it.requestedAtMs,
                                    "eligibleThroughPointId" to it.eligibleThroughPointId,
                                )
                            }
                        })
                    }
                    "clearPendingStop" -> {
                        val scope = call.argument<String>("scope")?.trim().orEmpty()
                        val sessionId = call.argument<String>("sessionId")?.trim().orEmpty()
                        result.success(
                            MovementPendingStopStore.clear(
                                applicationContext,
                                scope,
                                sessionId,
                            ),
                        )
                    }
                    "preflight" -> result.success(movementTrackingPreflight())
                    "requestPermissions" -> requestMovementPermissions(
                        result,
                        prominentDisclosureAccepted =
                            call.argument<Boolean>("prominentDisclosureAccepted") == true,
                    )
                    "status" -> {
                        val sessionId = call.argument<String>("sessionId")?.trim().orEmpty()
                        if (sessionId.isEmpty()) {
                            result.success(mapOf(
                                "supported" to true,
                                "ok" to false,
                                "code" to "invalid_arguments",
                                "session_id" to null,
                                "action_required" to true,
                            ))
                            return@setMethodCallHandler
                        }
                        val mainHandler = Handler(Looper.getMainLooper())
                        try {
                            movementStatusExecutor.execute {
                                val snapshot = MovementTrackingService.status(
                                    applicationContext,
                                    sessionId,
                                )
                                mainHandler.post { result.success(snapshot) }
                            }
                        } catch (_: Exception) {
                            result.success(mapOf(
                                "supported" to true,
                                "ok" to false,
                                "code" to "status_unavailable",
                                "session_id" to sessionId,
                                "action_required" to false,
                            ))
                        }
                    }
                    "activeStatus" -> {
                        val mainHandler = Handler(Looper.getMainLooper())
                        try {
                            movementStatusExecutor.execute {
                                val snapshot = MovementTrackingService.activeStatus(applicationContext)
                                mainHandler.post { result.success(snapshot) }
                            }
                        } catch (_: Exception) {
                            result.success(mapOf(
                                "supported" to true,
                                "ok" to false,
                                "code" to "status_unavailable",
                                "session_id" to null,
                                "action_required" to false,
                            ))
                        }
                    }
                    "stopActive" -> {
                        val mainHandler = Handler(Looper.getMainLooper())
                        try {
                            movementStatusExecutor.execute {
                                val snapshot = MovementTrackingService.stopActive(applicationContext)
                                mainHandler.post { result.success(snapshot) }
                            }
                        } catch (_: Exception) {
                            result.success(mapOf(
                                "ok" to false,
                                "code" to "stop_failed",
                                "sessionId" to null,
                                "message" to "Android could not stop movement tracking.",
                            ))
                        }
                    }
                    "start" -> {
                        val sessionId = call.argument<String>("sessionId")?.trim().orEmpty()
                        val baseUrl = call.argument<String>("baseUrl")?.trim().orEmpty()
                        val token = call.argument<String>("token")?.trim().orEmpty()
                        if (sessionId.isEmpty() || baseUrl.isEmpty() || token.isEmpty()) {
                            result.success(mapOf(
                                "ok" to false,
                                "code" to "invalid_arguments",
                                "message" to "A movement session, token, and API address are required.",
                            ))
                            return@setMethodCallHandler
                        }

                        // Re-check immediately before requesting the service. Dart calls `preflight`
                        // before creating the server session; this second check closes the small race
                        // where permission/location is switched off between the two operations.
                        val readiness = movementTrackingPreflight()
                        if (readiness["ok"] != true) {
                            result.success(readiness)
                            return@setMethodCallHandler
                        }
                        val mainHandler = Handler(Looper.getMainLooper())
                        val responded = AtomicBoolean(false)
                        lateinit var timeout: Runnable
                        timeout = Runnable {
                            if (responded.compareAndSet(false, true)) {
                                MovementStartHandshake.cancel(sessionId)
                                try {
                                    MovementTrackingService.stop(applicationContext, sessionId)
                                } catch (_: Exception) {}
                                result.success(mapOf(
                                    "ok" to false,
                                    "code" to "start_timeout",
                                    "sessionId" to sessionId,
                                    "message" to "Android did not confirm live tracking startup. Try Reconnect phone tracking.",
                                ))
                            }
                        }
                        MovementStartHandshake.register(sessionId) { outcome ->
                            mainHandler.post {
                                if (responded.compareAndSet(false, true)) {
                                    mainHandler.removeCallbacks(timeout)
                                    result.success(mapOf(
                                        "ok" to (outcome.code == "start_confirmed"),
                                        "code" to outcome.code,
                                        "sessionId" to sessionId,
                                        "message" to outcome.message,
                                    ))
                                }
                            }
                        }
                        // Includes the first exact-session control round-trip; provider startup
                        // alone is not enough to label the movement Live.
                        mainHandler.postDelayed(timeout, 20_000L)
                        try {
                            MovementTrackingService.start(
                                applicationContext,
                                sessionId,
                                baseUrl,
                                token,
                                call.argument<Number>("intervalMs")?.toLong()
                                    ?: MovementUploadPolicy.DEFAULT_INTERVAL_MS,
                                call.argument<Number>("batchMax")?.toInt() ?: 100,
                                call.argument<String>("purpose") ?: "Field movement",
                            )
                        } catch (e: Exception) {
                            MovementStartHandshake.resolve(
                                sessionId,
                                "start_failed",
                                e.message ?: "Android could not start movement tracking.",
                            )
                        }
                    }
                    "stop" -> {
                        val sessionId = call.argument<String>("sessionId")?.trim().orEmpty()
                        if (sessionId.isEmpty()) {
                            result.success(mapOf(
                                "ok" to false,
                                "code" to "invalid_arguments",
                                "message" to "A movement session is required to stop tracking.",
                            ))
                            return@setMethodCallHandler
                        }
                        try {
                            val code = MovementTrackingService.stop(applicationContext, sessionId)
                            result.success(mapOf(
                                "ok" to (code == "stop_requested" || code == "already_stopped"),
                                "code" to code,
                                "sessionId" to sessionId,
                                if (code == "session_mismatch")
                                    "message" to "Another movement session owns the active collector."
                                else
                                    "message" to null,
                            ))
                        } catch (e: Exception) {
                            result.success(mapOf(
                                "ok" to false,
                                "code" to "stop_failed",
                                "sessionId" to sessionId,
                                "message" to (e.message ?: "Android could not stop movement tracking."),
                            ))
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        // Day 107 — schedule the 15-min periodic call-sync backstop (idempotent, KEEP policy). The
        // per-call-end one-off remains the primary trigger; this catches dropped broadcasts and
        // retries failed recording uploads even while the app stays closed.
        CallSyncWorker.enqueuePeriodic(applicationContext)
        // Explicit launch is the only recovery Android permits after Settings > Force stop.
        CallCaptureWorker.enqueueNow(applicationContext)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                "anvatrix_default",
                "Anvatrix Notifications",
                NotificationManager.IMPORTANCE_HIGH,
            )
            channel.description = "Punch reminders, approvals and correction updates"
            getSystemService(NotificationManager::class.java)
                ?.createNotificationChannel(channel)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        if (::callLogReader.isInitialized &&
            callLogReader.onRequestPermissionsResult(requestCode, permissions, grantResults)
        ) {
            return
        }
        if (requestCode == MOVEMENT_FOREGROUND_PERMISSION_REQUEST) {
            if (movementForegroundPermissionsGranted()) {
                requestMovementBackgroundPermissionOrComplete()
            } else {
                completeMovementPermissionRequest(movementTrackingPreflight())
            }
            return
        }
        if (requestCode == MOVEMENT_BACKGROUND_PERMISSION_REQUEST) {
            if (backgroundLocationGranted()) {
                completeMovementPermissionRequest(movementTrackingPreflight())
            } else {
                completeMovementPermissionRequest(
                    degradedBackgroundPermissionResult("background_location_denied"),
                )
            }
            return
        }
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    @Deprecated("Deprecated in Android; retained for FlutterActivity/SAF result dispatch.")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (::callLogReader.isInitialized && callLogReader.onActivityResult(requestCode, resultCode, data)) {
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    /**
     * The only native entry point that mutates movement permissions. Flutter must first show the
     * prominent background-location disclosure and explicitly attest that step in this call.
     */
    private fun requestMovementPermissions(
        result: MethodChannel.Result,
        prominentDisclosureAccepted: Boolean,
    ) {
        if (!prominentDisclosureAccepted) {
            result.success(
                movementTrackingPreflight().toMutableMap().apply {
                    put("ok", false)
                    put("ready", false)
                    put("code", "prominent_disclosure_required")
                    put(
                        "message",
                        "Show and accept the movement background-location disclosure before requesting permissions.",
                    )
                },
            )
            return
        }
        if (pendingMovementPermissionResult != null) {
            result.success(
                movementTrackingPreflight().toMutableMap().apply {
                    put("ok", false)
                    put("ready", false)
                    put("code", "permission_request_in_progress")
                    put("message", "A movement permission request is already open.")
                },
            )
            return
        }
        pendingMovementPermissionResult = result
        val missing = ArrayList<String>()
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            // Requesting coarse + fine together lets Android expose its precise-location choice.
            missing.add(Manifest.permission.ACCESS_COARSE_LOCATION)
            missing.add(Manifest.permission.ACCESS_FINE_LOCATION)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            missing.add(Manifest.permission.POST_NOTIFICATIONS)
        }
        if (missing.isNotEmpty() && Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            requestPermissions(missing.distinct().toTypedArray(), MOVEMENT_FOREGROUND_PERMISSION_REQUEST)
            return
        }
        requestMovementBackgroundPermissionOrComplete()
    }

    private fun requestMovementBackgroundPermissionOrComplete() {
        if (!movementForegroundPermissionsGranted()) {
            completeMovementPermissionRequest(movementTrackingPreflight())
            return
        }
        when (MovementPermissionPolicy.nextStep(
            sdkInt = Build.VERSION.SDK_INT,
            fineLocationGranted = true,
            notificationGranted = true,
            backgroundLocationGranted = backgroundLocationGranted(),
        )) {
            MovementPermissionStep.REQUEST_FOREGROUND ->
                completeMovementPermissionRequest(movementTrackingPreflight())
            MovementPermissionStep.READY ->
                completeMovementPermissionRequest(movementTrackingPreflight())
            MovementPermissionStep.REQUEST_BACKGROUND -> {
                requestPermissions(
                    arrayOf(Manifest.permission.ACCESS_BACKGROUND_LOCATION),
                    MOVEMENT_BACKGROUND_PERMISSION_REQUEST,
                )
            }
            MovementPermissionStep.BACKGROUND_SETTINGS_REQUIRED ->
                completeMovementPermissionRequest(
                    degradedBackgroundPermissionResult(
                        "background_location_settings_required",
                    ),
                )
        }
    }

    private fun degradedBackgroundPermissionResult(code: String): Map<String, Any?> {
        val preflight = movementTrackingPreflight().toMutableMap()
        // Background permission improves reboot/update recovery, but foreground tracking remains a
        // valid degraded mode. Preserve any stronger foreground/provider blocker if one appeared.
        if (preflight["ok"] != true) return preflight
        preflight["ok"] = true
        preflight["ready"] = true
        preflight["degraded"] = true
        preflight["code"] = code
        preflight["backgroundLocationGranted"] = false
        preflight["message"] = if (code == "background_location_settings_required") {
            "For automatic recovery after reboot, choose Allow all the time in Android location settings. You can continue with tap-to-resume recovery."
        } else {
            "Background location was not allowed. Tracking can continue, but after reboot you must tap the recovery notification."
        }
        return preflight
    }

    private fun completeMovementPermissionRequest(snapshot: Map<String, Any?>) {
        val pending = pendingMovementPermissionResult ?: return
        pendingMovementPermissionResult = null
        pending.success(snapshot)
    }

    private fun movementForegroundPermissionsGranted(): Boolean {
        val fine = ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED
        val notifications = Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        return fine && notifications
    }

    private fun backgroundLocationGranted(): Boolean =
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION) ==
                PackageManager.PERMISSION_GRANTED
        } else {
            ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_BACKGROUND_LOCATION) ==
                PackageManager.PERMISSION_GRANTED
        }

    /**
     * Read-only movement readiness probe. It deliberately does not request permission or start a
     * provider: Flutter can explain the exact blocker before POST /movement/:id/start mutates server
     * state. Precise location is required because a coarse trail cannot support route/freshness review.
     */
    private fun movementTrackingPreflight(): Map<String, Any?> {
        val readiness = MovementReadiness.snapshot(this)
        val coarse = ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_COARSE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED

        fun response(
            ok: Boolean,
            ready: Boolean,
            code: String,
            provider: String?,
            message: String?,
        ): Map<String, Any?> = linkedMapOf(
            "ok" to ok,
            "ready" to ready,
            "code" to code,
            "precise" to readiness.foregroundLocationGranted,
            "provider" to provider,
            "backgroundLocationGranted" to readiness.backgroundLocationGranted,
            "notificationGranted" to readiness.notificationGranted,
            "providerEnabled" to readiness.providerEnabled,
            "batteryOptimizationIgnored" to readiness.batteryOptimizationIgnored,
            "backgroundRestricted" to readiness.backgroundRestricted,
            "message" to message,
        )

        if (!readiness.foregroundLocationGranted) {
            return response(
                ok = false,
                ready = false,
                code = "location_permission_denied",
                provider = null,
                message = if (coarse) {
                    "Enable precise location for Anvatrix before starting movement tracking."
                } else {
                    "Allow precise location access before starting movement tracking."
                },
            )
        }

        if (!readiness.notificationGranted) {
            return response(
                ok = false,
                ready = false,
                code = "notification_permission_denied",
                provider = null,
                message = "Allow Anvatrix notifications so Android can show the live-tracking indicator.",
            )
        }

        val manager = getSystemService(Context.LOCATION_SERVICE) as? LocationManager
        val gpsEnabled = try {
            manager?.isProviderEnabled(LocationManager.GPS_PROVIDER) == true
        } catch (_: Exception) {
            false
        }
        val networkEnabled = try {
            manager?.isProviderEnabled(LocationManager.NETWORK_PROVIDER) == true
        } catch (_: Exception) {
            false
        }
        val provider = when {
            gpsEnabled -> "gps"
            networkEnabled -> "network"
            else -> null
        }
        if (!readiness.providerEnabled || provider == null) {
            return response(
                ok = false,
                ready = false,
                code = "location_disabled",
                provider = null,
                message = "Turn on device location before starting movement tracking.",
            )
        }
        return response(
            ok = true,
            ready = true,
            code = "ready",
            provider = provider,
            message = null,
        )
    }

    override fun onDestroy() {
        pendingMovementPermissionResult = null
        movementStatusExecutor.shutdownNow()
        super.onDestroy()
    }

    companion object {
        private const val SECURE_STORE_CHANNEL = "anvatrix/secure_store"
        private const val MOVEMENT_CHANNEL = "anvatrix/movement_tracking"
        private const val MOVEMENT_FOREGROUND_PERMISSION_REQUEST = 8201
        private const val MOVEMENT_BACKGROUND_PERMISSION_REQUEST = 8202
    }
}
