package com.anvatrix.anvatrix_crm

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Base64

class MovementReliabilityPolicyTest {
    @Test
    fun `queue enters high water before either hard ceiling`() {
        assertEquals(
            MovementQueueCapacityPolicy.Level.NORMAL,
            MovementQueueCapacityPolicy.classify(79_998L, 1_024L, 128L),
        )
        assertEquals(
            MovementQueueCapacityPolicy.Level.HIGH_WATER,
            MovementQueueCapacityPolicy.classify(79_999L, 1_024L, 128L),
        )
        assertEquals(
            MovementQueueCapacityPolicy.Level.HIGH_WATER,
            MovementQueueCapacityPolicy.classify(
                10L,
                MovementQueueCapacityPolicy.HIGH_WATER_BYTES - 1L,
                1L,
            ),
        )
    }

    @Test
    fun `queue accepts exact ceilings but never exceeds them`() {
        assertEquals(
            MovementQueueCapacityPolicy.Level.HARD_LIMIT,
            MovementQueueCapacityPolicy.classify(99_999L, 1L, 1L),
        )
        assertFalse(MovementQueueCapacityPolicy.wouldExceed(99_999L, 1L, 1L))
        assertEquals(
            MovementQueueCapacityPolicy.Level.HARD_LIMIT,
            MovementQueueCapacityPolicy.classify(100_000L, 1L, 1L),
        )
        assertTrue(MovementQueueCapacityPolicy.wouldExceed(100_000L, 1L, 1L))
        assertEquals(
            MovementQueueCapacityPolicy.Level.HARD_LIMIT,
            MovementQueueCapacityPolicy.classify(
                1L,
                MovementQueueCapacityPolicy.MAX_QUEUE_BYTES - 10L,
                10L,
            ),
        )
        assertFalse(
            MovementQueueCapacityPolicy.wouldExceed(
                1L,
                MovementQueueCapacityPolicy.MAX_QUEUE_BYTES - 10L,
                10L,
            ),
        )
        assertEquals(
            MovementQueueCapacityPolicy.Level.HARD_LIMIT,
            MovementQueueCapacityPolicy.classify(
                1L,
                MovementQueueCapacityPolicy.MAX_QUEUE_BYTES - 10L,
                11L,
            ),
        )
        assertEquals(
            MovementQueueCapacityPolicy.Level.HARD_LIMIT,
            MovementQueueCapacityPolicy.classify(Long.MAX_VALUE, Long.MAX_VALUE, Long.MAX_VALUE),
        )
    }

    @Test
    fun `control heartbeat is one minute and accepts only the exact session`() {
        assertEquals(60_000L, MovementControlPolicy.HEARTBEAT_INTERVAL_MS)
        assertEquals(
            MovementControlDecision.Continue("rotated-token"),
            MovementControlPolicy.decide("s1", "s1", "continue", "rotated-token"),
        )
        assertEquals(
            MovementControlDecision.StopAfterDrain,
            MovementControlPolicy.decide("s1", "s1", "stop_after_drain", null),
        )
        assertEquals(
            MovementControlDecision.StopNow,
            MovementControlPolicy.decide("s1", "s1", "stop_now", null),
        )
        assertEquals(
            MovementControlDecision.ProtocolError("control_session_mismatch"),
            MovementControlPolicy.decide("s1", "s2", "stop_now", null),
        )
        assertEquals(
            MovementControlDecision.ProtocolError("control_token_missing"),
            MovementControlPolicy.decide("s1", "s1", "continue", null),
        )
    }

    @Test
    fun `stop request cannot target a different known collector`() {
        assertEquals(
            MovementStopDecision.REQUEST,
            MovementControlPolicy.stopDecision("s1", "s1", "s1"),
        )
        assertEquals(
            MovementStopDecision.SESSION_MISMATCH,
            MovementControlPolicy.stopDecision("s1", "s2", "s2"),
        )
        assertEquals(
            MovementStopDecision.SESSION_MISMATCH,
            MovementControlPolicy.stopDecision("s1", "s1", "s2"),
        )
        assertEquals(
            MovementStopDecision.INVALID_SESSION,
            MovementControlPolicy.stopDecision("  ", null, null),
        )
    }

    @Test
    fun `control health prioritizes actionable storage permission and provider failures`() {
        assertEquals(
            "local_storage_full",
            MovementControlPolicy.statusCode(
                MovementQueueCapacityPolicy.Level.HARD_LIMIT,
                foregroundPermissionGranted = false,
                providerEnabled = false,
                batteryRestricted = true,
                subscribed = false,
                locationAvailable = false,
            ),
        )
        assertEquals(
            "permission_denied",
            MovementControlPolicy.statusCode(
                MovementQueueCapacityPolicy.Level.NORMAL,
                foregroundPermissionGranted = false,
                providerEnabled = true,
                batteryRestricted = false,
                subscribed = false,
                locationAvailable = false,
            ),
        )
        assertEquals(
            "gps_unavailable",
            MovementControlPolicy.statusCode(
                MovementQueueCapacityPolicy.Level.NORMAL,
                foregroundPermissionGranted = true,
                providerEnabled = false,
                batteryRestricted = false,
                subscribed = true,
                locationAvailable = false,
            ),
        )
        assertEquals(
            "running",
            MovementControlPolicy.statusCode(
                MovementQueueCapacityPolicy.Level.NORMAL,
                foregroundPermissionGranted = true,
                providerEnabled = true,
                batteryRestricted = false,
                subscribed = true,
                locationAvailable = true,
            ),
        )
    }

    @Test
    fun `control heartbeat body is an explicit PII-free allowlist`() {
        val fields = MovementControlClient.requestFields(
            queue = MovementPointStore.QueueStats(
                sessionCount = 42L,
                sessionBytes = 9_000L,
                oldestPendingAtMs = 1_700_000_000_000L,
                totalCount = 42L,
                totalBytes = 9_000L,
            ),
            readiness = MovementReadiness.Snapshot(
                foregroundLocationGranted = true,
                backgroundLocationGranted = false,
                notificationGranted = true,
                providerEnabled = true,
                batteryOptimizationIgnored = false,
                backgroundRestricted = false,
            ),
            subscribed = true,
            locationAvailable = true,
            appVersion = "2.4.1",
            apiVersion = "movement-control-v1",
            bootGeneration = 17,
        )

        assertEquals(
            setOf(
                "status_code",
                "backlog_count",
                "oldest_pending_at",
                "permission_state",
                "battery_restricted",
                "provider_state",
                "app_version",
                "api_version",
                "boot_generation",
            ),
            fields.keys,
        )
        assertEquals(42L, fields["backlog_count"])
        assertEquals("2.4.1", fields["app_version"])
        assertEquals("movement-control-v1", fields["api_version"])
        assertEquals(17, fields["boot_generation"])
        assertFalse(fields.keys.any { it.contains("lat") || it.contains("lng") })
        assertFalse(fields.keys.any { it.contains("token") || it.contains("purpose") })
        assertFalse(fields.keys.any { it.contains("error") || it.contains("session") })
    }

    @Test
    fun `server acknowledgement confirms start only after provider-ready heartbeat`() {
        val continuation = MovementControlDecision.Continue("replacement-token")
        assertFalse(MovementControlPolicy.confirmsCollectorStart(false, continuation))
        assertTrue(MovementControlPolicy.confirmsCollectorStart(true, continuation))
        assertFalse(
            MovementControlPolicy.confirmsCollectorStart(
                true,
                MovementControlDecision.StopNow,
            ),
        )
    }

    @Test
    fun `pending logout marker scope key is fixed width unsigned sha256`() {
        assertEquals(
            "stop:ca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bb",
            MovementPendingStopStore.scopeKey("a"),
        )
        assertEquals(5 + 64, MovementPendingStopStore.scopeKey("tenant:user").length)
        assertTrue(MovementPendingStopStore.canRemember(null, "session-1"))
        assertTrue(MovementPendingStopStore.canRemember("session-1", "session-1"))
        assertFalse(MovementPendingStopStore.canRemember("session-1", "session-2"))
    }

    @Test
    fun `pending marker lookup distinguishes absent present and corrupt`() {
        val pending = MovementPendingStopStore.PendingStop(
            scope = "tenant-a:user-1",
            sessionId = "session-1",
            requestId = null,
            requestedAtMs = 1L,
            eligibleThroughPointId = 2L,
        )
        assertEquals(
            MovementPendingStopStore.LookupStatus.ABSENT,
            MovementPendingStopStore.classifyLookup(false, null),
        )
        assertEquals(
            MovementPendingStopStore.LookupStatus.PRESENT,
            MovementPendingStopStore.classifyLookup(true, pending),
        )
        assertEquals(
            MovementPendingStopStore.LookupStatus.CORRUPT,
            MovementPendingStopStore.classifyLookup(true, null),
        )
    }

    @Test
    fun `exact paused completion queue remains pending across recreation`() {
        assertEquals(
            "drain_pending",
            MovementControlPolicy.pendingDrainStatusCode(
                markerMatches = true,
                stateAvailable = true,
                rowPresent = true,
                collectorActive = false,
                eligiblePointCount = 2L,
                ineligiblePointCount = 0L,
            ),
        )
        assertEquals(
            "drained",
            MovementControlPolicy.pendingDrainStatusCode(
                markerMatches = true,
                stateAvailable = true,
                rowPresent = false,
                collectorActive = false,
                eligiblePointCount = 0L,
                ineligiblePointCount = 0L,
            ),
        )
        assertEquals(
            "storage_error",
            MovementControlPolicy.pendingDrainStatusCode(
                markerMatches = true,
                stateAvailable = true,
                rowPresent = false,
                collectorActive = false,
                eligiblePointCount = 1L,
                ineligiblePointCount = 0L,
            ),
        )
        assertEquals(
            "collector_still_active",
            MovementControlPolicy.pendingDrainStatusCode(
                markerMatches = true,
                stateAvailable = true,
                rowPresent = true,
                collectorActive = true,
                eligiblePointCount = 1L,
                ineligiblePointCount = 0L,
            ),
        )
    }

    @Test
    fun `collection heartbeat never exposes raw upload failure codes`() {
        assertEquals(
            "paused",
            MovementControlPolicy.collectionStatusForPauseReason("upload_unauthorized"),
        )
        assertEquals(
            "paused",
            MovementControlPolicy.collectionStatusForPauseReason("invalid_acknowledgement"),
        )
        assertEquals(
            "local_storage_full",
            MovementControlPolicy.collectionStatusForPauseReason("local_storage_full"),
        )
        assertEquals(
            "stopped_by_user",
            MovementControlPolicy.collectionStatusForPauseReason(
                MovementPointStore.COMPLETION_PENDING_REASON,
            ),
        )
    }

    @Test
    fun `pending drain accepts only fresh token for exact account and session`() {
        val now = 1_800_000_000_000L
        val token = movementJwt(
            tenant = "tenant-a",
            subject = "user-1",
            sessionId = "session-1",
            expirySeconds = now / 1_000L + 300L,
        )
        assertTrue(
            MovementControlPolicy.pendingDrainTokenMatches(
                "tenant-a:user-1",
                "session-1",
                token,
                now,
            ),
        )
        assertFalse(
            MovementControlPolicy.pendingDrainTokenMatches(
                "tenant-a:user-2",
                "session-1",
                token,
                now,
            ),
        )
        assertFalse(
            MovementControlPolicy.pendingDrainTokenMatches(
                "tenant-a:user-1",
                "session-2",
                token,
                now,
            ),
        )
        assertFalse(
            MovementControlPolicy.pendingDrainTokenMatches(
                "tenant-a:user-1",
                "session-1",
                movementJwt("tenant-a", "user-1", "session-1", now / 1_000L),
                now,
            ),
        )
    }

    @Test
    fun `reboot recovery never claims a persisted collector silently resumed`() {
        assertEquals(
            MovementRecoveryAction.NONE,
            MovementControlPolicy.recoveryAction(false, backgroundRestartSupported = false),
        )
        assertEquals(
            MovementRecoveryAction.NOTIFY_TAP_TO_RESUME,
            MovementControlPolicy.recoveryAction(true, backgroundRestartSupported = false),
        )
        assertEquals(
            MovementRecoveryAction.AUTO_RESTART,
            MovementControlPolicy.recoveryAction(true, backgroundRestartSupported = true),
        )
    }

    @Test
    fun `readiness separates current foreground collection from restart capability`() {
        val foregroundOnly = MovementReadiness.Snapshot(
            foregroundLocationGranted = true,
            backgroundLocationGranted = false,
            notificationGranted = true,
            providerEnabled = true,
            batteryOptimizationIgnored = true,
            backgroundRestricted = false,
        )
        assertFalse(foregroundOnly.backgroundRestartSupported)
        assertEquals("ready_foreground_only", foregroundOnly.providerState)
        assertEquals(
            "foreground_granted_background_restart_denied",
            foregroundOnly.permissionState,
        )

        val full = foregroundOnly.copy(backgroundLocationGranted = true)
        assertTrue(full.backgroundRestartSupported)
        assertEquals("ready_background", full.providerState)

        val notificationsDenied = full.copy(notificationGranted = false)
        assertFalse(notificationsDenied.backgroundRestartSupported)
        assertEquals("notification_denied", notificationsDenied.permissionState)
        assertEquals("notification_denied", notificationsDenied.providerState)
    }

    @Test
    fun `permission flow is incremental and Android 11 uses settings for background`() {
        assertEquals(
            MovementPermissionStep.REQUEST_FOREGROUND,
            MovementPermissionPolicy.nextStep(
                sdkInt = 35,
                fineLocationGranted = false,
                notificationGranted = false,
                backgroundLocationGranted = false,
            ),
        )
        assertEquals(
            MovementPermissionStep.REQUEST_BACKGROUND,
            MovementPermissionPolicy.nextStep(
                sdkInt = 29,
                fineLocationGranted = true,
                notificationGranted = true,
                backgroundLocationGranted = false,
            ),
        )
        assertEquals(
            MovementPermissionStep.BACKGROUND_SETTINGS_REQUIRED,
            MovementPermissionPolicy.nextStep(
                sdkInt = 30,
                fineLocationGranted = true,
                notificationGranted = true,
                backgroundLocationGranted = false,
            ),
        )
        assertEquals(
            MovementPermissionStep.READY,
            MovementPermissionPolicy.nextStep(
                sdkInt = 35,
                fineLocationGranted = true,
                notificationGranted = true,
                backgroundLocationGranted = true,
            ),
        )
    }

    private fun movementJwt(
        tenant: String,
        subject: String,
        sessionId: String,
        expirySeconds: Long,
    ): String {
        fun encode(value: String): String = Base64.getUrlEncoder().withoutPadding()
            .encodeToString(value.toByteArray(Charsets.UTF_8))
        return "${encode("{\"alg\":\"none\"}")}." +
            encode(
                "{\"tid\":\"$tenant\",\"sub\":\"$subject\"," +
                    "\"mid\":\"$sessionId\",\"exp\":$expirySeconds}",
            ) + ".signature"
    }
}
