package com.anvatrix.anvatrix_crm

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.work.NetworkType
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.util.UUID

@RunWith(AndroidJUnit4::class)
class MobileReliabilityInstrumentationTest {
    private val context: Context
        get() = ApplicationProvider.getApplicationContext()

    @Test
    fun encryptedCallConfigIsAtomicAcrossLegacyMutationAndInvalidation() {
        val prefs = context.getSharedPreferences(CallSyncConfig.PREFS, Context.MODE_PRIVATE)
        prefs.edit()
            .putBoolean(CallSyncConfig.KEY_ALLOWED, true)
            .putString(CallSyncConfig.KEY_BASE_URL, "https://crm.example")
            .putString(CallSyncConfig.KEY_DEVICE_ID, "install-instrumentation-1")
            .putString(CallSyncConfig.KEY_TOKEN_SCOPE, "tenant-a:user-1")
            .putString(
                CallSyncConfig.KEY_OFFICE_SIM_FINGERPRINT,
                "icc:" + "a".repeat(64),
            )
            .putLong(CallSyncPolicy.NATIVE_BG_CONFIG_GENERATION_KEY, 91L)
            .commit()

        val published = CallNativeConfigStore.publishFromLegacy(context)
        assertNotNull(published)
        assertTrue(requireNotNull(published).allowed)

        // A partially staged compatibility edit is invisible until reconcile publishes a new
        // encrypted envelope; this simulates a process reading while Flutter is between keys.
        prefs.edit().putString(CallSyncConfig.KEY_BASE_URL, "https://partial.invalid").commit()
        val reread = requireNotNull(CallNativeConfigStore.read(context))
        assertEquals("https://crm.example", reread.baseUrl)
        assertEquals("tenant-a:user-1", reread.scope)
        assertEquals("icc:" + "a".repeat(64), reread.officeSimFingerprint)

        CallNativeConfigStore.invalidate(context)
        val invalidated = requireNotNull(CallNativeConfigStore.read(context))
        assertFalse(invalidated.allowed)
        assertEquals(92L, invalidated.generation)
        assertFalse(CallNativeConfigStore.generationCurrent(context, 91L))
    }

    @Test
    fun pendingLogoutBoundaryAndExpiryRemainExactSessionAndInactive() {
        val first = UUID.randomUUID().toString()
        val second = UUID.randomUUID().toString()
        val scope = "tenant-a:user-${UUID.randomUUID()}"
        val config = { sessionId: String ->
            MovementPointStore.SessionConfig(
                sessionId = sessionId,
                baseUrl = "https://crm.example",
                token = "test-token-$sessionId",
                intervalMs = 5_000L,
                batchMax = 100,
                purpose = "Instrumentation movement",
                active = true,
            )
        }

        assertTrue(MovementPointStore.activate(context, config(first)))
        repeat(2) { index ->
            assertTrue(
                MovementPointStore.appendPoint(
                    context,
                    first,
                    JSONObject().put("recorded_at", "2026-07-16T00:00:0${index}Z"),
                ).appended,
            )
        }
        val freeze = requireNotNull(MovementPointStore.freezeForLogout(context, first))
        assertTrue(freeze.wasActive)
        assertFalse(MovementPointStore.isSessionActive(context, first))
        assertTrue(MovementPointStore.isUploadPaused(context, first))
        assertFalse(MovementPointStore.pendingSessionIds(context).contains(first))
        assertFalse(
            MovementPointStore.appendPoint(
                context,
                first,
                JSONObject().put("recorded_at", "2026-07-16T00:01:00Z"),
            ).appended,
        )
        assertTrue(
            MovementPendingStopStore.remember(
                context,
                scope,
                first,
                requestId = null,
                eligibleThroughPointId = freeze.eligibleThroughPointId,
            ),
        )
        assertEquals(first, MovementPendingStopStore.read(context, scope)?.sessionId)
        assertFalse(
            MovementPendingStopStore.remember(
                context,
                scope,
                second,
                requestId = null,
                eligibleThroughPointId = freeze.eligibleThroughPointId,
            ),
        )
        assertEquals(first, MovementPendingStopStore.lookup(context, scope).pending?.sessionId)

        assertTrue(MovementPointStore.activate(context, config(second)))
        assertTrue(
            MovementPointStore.appendPoint(
                context,
                second,
                JSONObject().put("recorded_at", "2026-07-16T00:02:00Z"),
                ).appended,
        )
        val rejectedFreeze = requireNotNull(
            MovementPointStore.freezeForLogout(context, second),
        )
        assertTrue(MovementPointStore.isUploadPaused(context, second))
        assertFalse(
            MovementPendingStopStore.remember(
                context,
                scope,
                second,
                requestId = null,
                eligibleThroughPointId = rejectedFreeze.eligibleThroughPointId,
            ),
        )
        assertTrue(
            MovementPointStore.restoreAfterLogoutMarkerFailure(
                context,
                second,
                rejectedFreeze,
            ),
        )
        assertTrue(MovementPointStore.isSessionActive(context, second))
        assertFalse(MovementPointStore.isUploadPaused(context, second))
        assertTrue(
            MovementPointStore.preparePendingDrain(
                context,
                first,
                "fresh-terminal-drain-token",
                freeze.eligibleThroughPointId,
            ),
        )
        assertFalse(MovementPointStore.isUploadPaused(context, first))
        assertEquals(
            2L,
            MovementPointStore.pendingDrainStats(
                context,
                first,
                freeze.eligibleThroughPointId,
            )?.eligiblePointCount,
        )
        assertTrue(MovementPointStore.isSessionActive(context, second))

        assertTrue(MovementPointStore.expirePendingDrain(context, first))
        assertEquals(
            0L,
            MovementPointStore.pendingDrainStats(
                context,
                first,
                freeze.eligibleThroughPointId,
            )?.eligiblePointCount,
        )
        assertEquals(1L, MovementPointStore.queueStats(context, second).sessionCount)
        assertTrue(MovementPointStore.isSessionActive(context, second))

        MovementPendingStopStore.clear(context, scope, first)
        MovementPointStore.freezeForLogout(context, second)
        MovementPointStore.expirePendingDrain(context, second)
    }

    @Test
    fun corruptPendingStopCiphertextIsTypedAndFailsClosed() {
        val scope = "tenant-a:user-${UUID.randomUUID()}"
        val key = MovementPendingStopStore.scopeKey(scope)
        val preferences = context.getSharedPreferences(
            MovementPendingStopStore.FILE,
            Context.MODE_PRIVATE,
        )
        assertTrue(preferences.edit().putString(key, "not-valid-base64***").commit())

        val lookup = MovementPendingStopStore.lookup(context, scope)
        assertEquals(MovementPendingStopStore.LookupStatus.CORRUPT, lookup.status)
        assertEquals(null, lookup.pending)
        assertFalse(
            MovementPendingStopStore.remember(
                context,
                scope,
                "replacement-session",
                requestId = null,
                eligibleThroughPointId = 0L,
            ),
        )
        assertFalse(MovementPendingStopStore.clear(context, scope, "replacement-session"))

        assertTrue(preferences.edit().remove(key).commit())
        assertEquals(
            MovementPendingStopStore.LookupStatus.ABSENT,
            MovementPendingStopStore.lookup(context, scope).status,
        )
    }

    @Test
    fun pausedCompletionBoundaryRecoversOnlyExactQueueAfterProcessRecreation() {
        for (pauseReason in listOf("upload_unauthorized", "invalid_acknowledgement")) {
            val sessionId = UUID.randomUUID().toString()
            val scope = "tenant-a:user-${UUID.randomUUID()}"
            assertTrue(
                MovementPointStore.activate(
                    context,
                    MovementPointStore.SessionConfig(
                        sessionId = sessionId,
                        baseUrl = "https://crm.example",
                        token = "expired-session-token",
                        intervalMs = 5_000L,
                        batchMax = 100,
                        purpose = "Completion recovery",
                        active = true,
                    ),
                ),
            )
            repeat(2) { index ->
                assertTrue(
                    MovementPointStore.appendPoint(
                        context,
                        sessionId,
                        JSONObject().put("recorded_at", "2026-07-16T01:00:0${index}Z"),
                    ).appended,
                )
            }
            assertTrue(MovementPointStore.pauseSession(context, sessionId, pauseReason))
            val freeze = requireNotNull(MovementPointStore.freezeForLogout(context, sessionId))
            assertFalse(freeze.wasActive)
            assertTrue(freeze.rowPresent)
            assertTrue(
                MovementPendingStopStore.remember(
                    context,
                    scope,
                    sessionId,
                    requestId = "request-$sessionId",
                    eligibleThroughPointId = freeze.eligibleThroughPointId,
                ),
            )

            // This is the persisted state a new process sees: paused queues are deliberately not
            // globally re-seeded and only the exact encrypted account marker reveals their owner.
            assertFalse(MovementPointStore.pendingSessionIds(context).contains(sessionId))
            assertEquals(
                MovementPendingStopStore.LookupStatus.ABSENT,
                MovementPendingStopStore.lookup(context, "other-tenant:other-user").status,
            )
            val recreatedMarker = requireNotNull(
                MovementPendingStopStore.lookup(context, scope).pending,
            )
            assertEquals(sessionId, recreatedMarker.sessionId)
            val paused = requireNotNull(
                MovementPointStore.pendingDrainState(
                    context,
                    sessionId,
                    recreatedMarker.eligibleThroughPointId,
                ),
            )
            assertTrue(paused.rowPresent)
            assertFalse(paused.collectorActive)
            assertTrue(paused.uploadPaused)
            assertEquals(pauseReason, paused.pauseReason)
            assertEquals(2L, paused.stats.eligiblePointCount)

            assertTrue(
                MovementPointStore.preparePendingDrain(
                    context,
                    sessionId,
                    "fresh-exact-terminal-token",
                    recreatedMarker.eligibleThroughPointId,
                ),
            )
            val prepared = requireNotNull(
                MovementPointStore.pendingDrainState(
                    context,
                    sessionId,
                    recreatedMarker.eligibleThroughPointId,
                ),
            )
            assertFalse(prepared.collectorActive)
            assertFalse(prepared.uploadPaused)
            assertTrue(MovementPointStore.pendingSessionIds(context).contains(sessionId))
            val config = requireNotNull(MovementPointStore.readConfig(context, sessionId))
            assertEquals("fresh-exact-terminal-token", config.token)
            assertFalse(config.active)

            val batch = requireNotNull(MovementPointStore.peekBatch(context, sessionId, 100))
            assertTrue(MovementPointStore.removeThrough(context, sessionId, batch.lastSequence))
            assertEquals(
                0L,
                MovementPointStore.pendingDrainState(
                    context,
                    sessionId,
                    recreatedMarker.eligibleThroughPointId,
                )?.stats?.eligiblePointCount,
            )
            assertTrue(MovementPendingStopStore.clear(context, scope, sessionId))
            MovementPointStore.clearIfDrainedAndInactive(context, sessionId)
        }
    }

    @Test
    fun captureIsLocalAndDrainRequiresNetwork() {
        val capture = CallCaptureWorker.nowRequest()
        val drain = CallSyncWorker.drainRequest()

        assertEquals(NetworkType.NOT_REQUIRED, capture.workSpec.constraints.requiredNetworkType)
        assertEquals(NetworkType.CONNECTED, drain.workSpec.constraints.requiredNetworkType)
        assertTrue(capture.tags.contains(CallSyncWorker.WORK_TAG))
        assertTrue(drain.tags.contains(CallSyncWorker.WORK_TAG))
    }
}
