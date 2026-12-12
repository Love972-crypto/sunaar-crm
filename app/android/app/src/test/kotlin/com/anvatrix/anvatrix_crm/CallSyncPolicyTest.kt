package com.anvatrix.anvatrix_crm

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Base64

class CallSyncPolicyTest {
    // ── P0-21: office-SIM identity is a PRIVACY boundary ─────────────────────────────────────
    // The composite fingerprint is carrier|slotIndex|last4|displayName, and last4 is empty
    // whenever the number is withheld (privileged on Android 11+). For two SIMs sharing a
    // carrier and display name it therefore reduces to carrier + slot, so a slot swap — or a
    // same-carrier SIM inserted into the office slot after the real one was removed — used to
    // reproduce the stored hash and bind capture to the PERSONAL SIM. These tests pin the
    // subscription-id-first order that closes that hole. Failing them means calls can leak.

    private val strongA = "icc:aaaa"
    private val strongB = "icc:bbbb"

    @Test
    fun `active subscription id wins regardless of slot movement`() {
        // The SIM moved from slot 0 to slot 1; its composite hash therefore changed, but the
        // subscription id did not. It must still resolve.
        assertEquals(
            11,
            CallSyncPolicy.resolveOfficeSubscription(
                activeSubIds = listOf(11, 22),
                strongFingerprintBySubId = mapOf(11 to null, 22 to null),
                requestedSubId = 11,
                requestedFingerprint = "composite:stale-slot-0-hash",
            ),
        )
    }

    @Test
    fun `a composite fingerprint may never rebind to a different subscription`() {
        // Scenario 1 + 7: same carrier/display, no numbers, and either a slot swap or the office
        // SIM replaced by another one in the same slot. The stored composite matches the OTHER
        // SIM by construction — it must still fail closed.
        assertNull(
            CallSyncPolicy.resolveOfficeSubscription(
                activeSubIds = listOf(22),
                strongFingerprintBySubId = mapOf(22 to null),
                requestedSubId = 11,
                requestedFingerprint = "composite:carrier-slot-0",
            ),
        )
        // Even when the composite is the only thing on offer and exactly one SIM is active.
        assertNull(
            CallSyncPolicy.resolveOfficeSubscription(
                activeSubIds = listOf(22),
                strongFingerprintBySubId = mapOf(22 to "composite:carrier-slot-0"),
                requestedSubId = null,
                requestedFingerprint = "composite:carrier-slot-0",
            ),
        )
    }

    @Test
    fun `a strong ICC identity rebinds a re-minted subscription id`() {
        // Scenario 5: the subscription id was re-minted, but the SIM card is provably the same.
        assertEquals(
            22,
            CallSyncPolicy.resolveOfficeSubscription(
                activeSubIds = listOf(22),
                strongFingerprintBySubId = mapOf(22 to strongA),
                requestedSubId = 11,
                requestedFingerprint = strongA,
            ),
        )
    }

    @Test
    fun `a re-minted subscription id without an ICC identity fails closed`() {
        // Scenario 4: no strong identity available, so an explicit re-pick is the only safe path.
        assertNull(
            CallSyncPolicy.resolveOfficeSubscription(
                activeSubIds = listOf(22),
                strongFingerprintBySubId = mapOf(22 to null),
                requestedSubId = 11,
                requestedFingerprint = null,
            ),
        )
    }

    @Test
    fun `two SIMs claiming the same strong identity fail closed`() {
        assertNull(
            CallSyncPolicy.resolveOfficeSubscription(
                activeSubIds = listOf(11, 22),
                strongFingerprintBySubId = mapOf(11 to strongA, 22 to strongA),
                requestedSubId = 99,
                requestedFingerprint = strongA,
            ),
        )
    }

    @Test
    fun `an unknown strong identity never falls back to another SIM`() {
        assertNull(
            CallSyncPolicy.resolveOfficeSubscription(
                activeSubIds = listOf(11, 22),
                strongFingerprintBySubId = mapOf(11 to strongA, 22 to strongB),
                requestedSubId = null,
                requestedFingerprint = "icc:cccc",
            ),
        )
    }

    @Test
    fun `unmapped call-type logging is rate limited per raw value`() {
        // Diagnostic is permanent, but it used to fire once per unmapped ROW per scan — thousands
        // of identical lines on an affected phone with a 30-day window.
        val rawType = 4242
        val start = 1_000_000L
        assertTrue(CallSyncPolicy.shouldLogUnmappedCallType(rawType, start))
        assertFalse(CallSyncPolicy.shouldLogUnmappedCallType(rawType, start + 1))
        assertFalse(
            CallSyncPolicy.shouldLogUnmappedCallType(
                rawType,
                start + CallSyncPolicy.UNMAPPED_CALL_TYPE_LOG_INTERVAL_MS - 1,
            ),
        )
        assertTrue(
            CallSyncPolicy.shouldLogUnmappedCallType(
                rawType,
                start + CallSyncPolicy.UNMAPPED_CALL_TYPE_LOG_INTERVAL_MS,
            ),
        )
        // A DIFFERENT unknown value is never suppressed by another value's window.
        assertTrue(CallSyncPolicy.shouldLogUnmappedCallType(4243, start + 1))
    }

    @Test
    fun `stale office subscription fails closed even with one active replacement`() {
        assertFalse(CallSyncPolicy.officeSubscriptionPresent(listOf(22), 11))
        assertTrue(CallSyncPolicy.officeSubscriptionPresent(listOf(11), 11))
        assertTrue(CallSyncPolicy.officeSubscriptionPresent(listOf(22), null))
    }

    @Test
    fun `hashed office SIM must resolve to exactly one active subscription`() {
        assertEquals(
            0,
            CallSyncPolicy.officeSimFingerprintMatchCount("sim-a", listOf("sim-b", null)),
        )
        assertEquals(
            1,
            CallSyncPolicy.officeSimFingerprintMatchCount("sim-a", listOf("sim-a", "sim-b")),
        )
        assertEquals(
            2,
            CallSyncPolicy.officeSimFingerprintMatchCount("sim-a", listOf("sim-a", "sim-a")),
        )
    }

    @Test
    fun `turbo batch only when the drain costs the agent nothing`() {
        assertEquals(10, CallSyncPolicy.recordingJobsPerRun(charging = false, unmetered = false))
        assertEquals(10, CallSyncPolicy.recordingJobsPerRun(charging = true, unmetered = false))
        assertEquals(10, CallSyncPolicy.recordingJobsPerRun(charging = false, unmetered = true))
        assertEquals(20, CallSyncPolicy.recordingJobsPerRun(charging = true, unmetered = true))
    }

    @Test
    fun `multipart parts per run follows the same turbo gate`() {
        assertEquals(3, CallSyncPolicy.multipartPartsPerRun(charging = false, unmetered = false))
        assertEquals(3, CallSyncPolicy.multipartPartsPerRun(charging = true, unmetered = false))
        assertEquals(3, CallSyncPolicy.multipartPartsPerRun(charging = false, unmetered = true))
        assertEquals(10, CallSyncPolicy.multipartPartsPerRun(charging = true, unmetered = true))
    }

    @Test
    fun `backlog chain pacing - turbo, normal, metered stop, and the low-battery stop`() {
        // No backlog → never chain.
        assertEquals(
            null,
            CallSyncPolicy.backlogChainDelayMs(0, 20, charging = true, unmetered = true, batteryPercent = 90),
        )
        // Backlog exists but ZERO jobs were eligible this run (all in retry backoff) → never
        // chain, else empty follow-ups would spin every few seconds for the backoff window.
        assertEquals(
            null,
            CallSyncPolicy.backlogChainDelayMs(50, 0, charging = true, unmetered = true, batteryPercent = 90),
        )
        // METERED network → never chain, even on charge: the historical backlog must not spend
        // the agent's mobile data (fresh calls still drain instantly via call-end captures).
        assertEquals(
            null,
            CallSyncPolicy.backlogChainDelayMs(50, 10, charging = true, unmetered = false, batteryPercent = 90),
        )
        assertEquals(
            null,
            CallSyncPolicy.backlogChainDelayMs(50, 10, charging = false, unmetered = false, batteryPercent = null),
        )
        // Low battery while UNPLUGGED → stop chaining (the 15-min periodic stays the safety net).
        assertEquals(
            null,
            CallSyncPolicy.backlogChainDelayMs(50, 10, charging = false, unmetered = true, batteryPercent = 10),
        )
        // Same low battery ON CHARGE → keep draining (charging overrides the battery stop).
        assertEquals(
            CallSyncPolicy.BACKLOG_CHAIN_TURBO_DELAY_MS,
            CallSyncPolicy.backlogChainDelayMs(50, 20, charging = true, unmetered = true, batteryPercent = 10),
        )
        // Charging + WiFi = turbo; WiFi unplugged (healthy battery) = gentle normal pace.
        assertEquals(
            CallSyncPolicy.BACKLOG_CHAIN_TURBO_DELAY_MS,
            CallSyncPolicy.backlogChainDelayMs(50, 20, charging = true, unmetered = true, batteryPercent = 90),
        )
        assertEquals(
            CallSyncPolicy.BACKLOG_CHAIN_DELAY_MS,
            CallSyncPolicy.backlogChainDelayMs(50, 10, charging = false, unmetered = true, batteryPercent = 90),
        )
        // Unknown battery level on WiFi → proceed at the gentle pace, never park.
        assertEquals(
            CallSyncPolicy.BACKLOG_CHAIN_DELAY_MS,
            CallSyncPolicy.backlogChainDelayMs(50, 10, charging = false, unmetered = true, batteryPercent = null),
        )
    }

    @Test
    fun `every historical row must prove office subscription ownership`() {
        assertTrue(CallSyncPolicy.officeCallRowAllowed(null, null))
        assertTrue(CallSyncPolicy.officeCallRowAllowed(11, 11))
        assertFalse(CallSyncPolicy.officeCallRowAllowed(11, 22))
        assertFalse(CallSyncPolicy.officeCallRowAllowed(11, null))
    }

    @Test
    fun `future provider rows cannot poison high water`() {
        val now = 1_750_000_000_000L
        assertTrue(CallSyncPolicy.acceptableCallDate(now + 5 * 60 * 1000, now))
        assertFalse(CallSyncPolicy.acceptableCallDate(now + 5 * 60 * 1000 + 1, now))
        assertFalse(CallSyncPolicy.acceptableCallDate(-1, now))
    }

    @Test
    fun `wire clamps preserve valid UTF16 and schema bounds`() {
        val value = "a".repeat(79) + "😀" + "tail"
        val clamped = CallSyncPolicy.clampUtf16(value, 80)
        assertEquals(79, clamped.length)
        assertFalse(clamped.last().isHighSurrogate())
        assertEquals(80, CallSyncPolicy.clampUtf16("x".repeat(100), 80).length)
        assertEquals(0L, CallSyncPolicy.normalizedDurationSeconds(-4))
        assertEquals(
            CallSyncPolicy.MAX_CALL_DURATION_SECONDS,
            CallSyncPolicy.normalizedDurationSeconds(Long.MAX_VALUE),
        )
    }

    @Test
    fun `only connected incoming and outgoing calls can own recordings`() {
        assertTrue(CallSyncPolicy.recordingEligible("incoming", 12))
        assertTrue(CallSyncPolicy.recordingEligible("outgoing", 1))
        assertFalse(CallSyncPolicy.recordingEligible("missed", 12))
        assertFalse(CallSyncPolicy.recordingEligible("rejected", 12))
        assertFalse(CallSyncPolicy.recordingEligible("blocked", 12))
        assertFalse(CallSyncPolicy.recordingEligible("voicemail", 12))
        assertFalse(CallSyncPolicy.recordingEligible("unknown", 12))
        assertFalse(CallSyncPolicy.recordingEligible("outgoing", 0))
    }

    @Test
    fun `android call types preserve exact non connected disposition`() {
        assertEquals("incoming", CallSyncPolicy.androidCallType(1))
        assertEquals("outgoing", CallSyncPolicy.androidCallType(2))
        assertEquals("missed", CallSyncPolicy.androidCallType(3))
        assertEquals("voicemail", CallSyncPolicy.androidCallType(4))
        assertEquals("rejected", CallSyncPolicy.androidCallType(5))
        assertEquals("blocked", CallSyncPolicy.androidCallType(6))
        assertEquals("incoming", CallSyncPolicy.androidCallType(7))
        // OEM (ColorOS/Realme-family) non-standard spellings observed in production (raw-TYPE
        // diagnostic, 2026-07-22): these providers sometimes log 100/101 first and normalize to 2/1
        // later — both spellings MUST map to the same direction so the dedupe hash stays stable.
        assertEquals("outgoing", CallSyncPolicy.androidCallType(100))
        assertEquals("incoming", CallSyncPolicy.androidCallType(101))
        assertEquals("unknown", CallSyncPolicy.androidCallType(999))
    }

    @Test
    fun `worker type normalization never inflates missed calls`() {
        val explicit = listOf(
            "incoming",
            "outgoing",
            "missed",
            "rejected",
            "blocked",
            "voicemail",
        )
        explicit.forEach { assertEquals(it, CallSyncPolicy.normalizedCallType(it)) }
        assertEquals("unknown", CallSyncPolicy.normalizedCallType(null))
        assertEquals("unknown", CallSyncPolicy.normalizedCallType("future_android_type"))
    }

    @Test
    fun `extended wire types retain exact JSON value but hash as legacy missed`() {
        val number = "+919358402382"
        val dateMs = 1_700_000_000_000L
        val missedId = CallSyncWorker.deviceCallId(number, dateMs, "missed")
        for (rawType in listOf("rejected", "blocked", "voicemail", "unknown")) {
            val wireType = CallSyncPolicy.normalizedCallType(rawType)
            val nativeId = CallSyncWorker.deviceCallId(
                number,
                dateMs,
                CallSyncPolicy.legacyHashCallType(wireType),
            )

            // CallSyncWorker writes this exact value with item.put("type", row.type).
            assertEquals(rawType, wireType)
            assertEquals(missedId, nativeId)
        }
        assertEquals("incoming", CallSyncPolicy.legacyHashCallType("incoming"))
        assertEquals("outgoing", CallSyncPolicy.legacyHashCallType("outgoing"))
    }

    @Test
    fun `background config generation key and comparison match Flutter contract`() {
        assertEquals(
            "flutter.anvatrix.bg_config_generation",
            CallSyncPolicy.NATIVE_BG_CONFIG_GENERATION_KEY,
        )
        assertTrue(CallSyncPolicy.configGenerationCurrent(42L, 42L))
        assertFalse(CallSyncPolicy.configGenerationCurrent(42L, 43L))
    }

    @Test
    fun `atomic native config fails closed when an allowed snapshot is incomplete`() {
        assertTrue(CallSyncPolicy.nativeConfigPublishable(false, "", "", ""))
        assertTrue(
            CallSyncPolicy.nativeConfigPublishable(
                true,
                "https://crm.example",
                "install-123",
                "tenant:user",
            ),
        )
        assertFalse(CallSyncPolicy.nativeConfigPublishable(true, "", "install-123", "tenant:user"))
        assertFalse(CallSyncPolicy.nativeConfigPublishable(true, "https://crm.example", "short", "tenant:user"))
        assertFalse(CallSyncPolicy.nativeConfigPublishable(true, "https://crm.example", "install-123", ""))
    }

    @Test
    fun `policy lease follows explicit then purpose then credential renewal boundary`() {
        assertEquals(100L, CallSyncPolicy.policyLeaseExpiry(100L, 200L, 300L))
        assertEquals(200L, CallSyncPolicy.policyLeaseExpiry(null, 200L, 300L))
        assertEquals(300L, CallSyncPolicy.policyLeaseExpiry(null, null, 300L))
        assertEquals(null, CallSyncPolicy.policyLeaseExpiry(null, null, null))
    }

    @Test
    fun `worker chunks never exceed backend batch limit`() {
        assertEquals(
            listOf(100, 100, 100, 100, 100, 100, 100, 100, 100, 100, 1),
            (0 until 1_001).chunked(CallSyncPolicy.SYNC_CHUNK_SIZE).map { it.size },
        )
        assertEquals(100, CallSyncPolicy.SYNC_CHUNK_SIZE)
    }

    @Test
    fun `v2 identity includes provider row while legacy remains stable`() {
        val first = CallSyncPolicy.v2DeviceCallId("install-123", 41, 1_700_000_000_000L, "incoming")
        val second = CallSyncPolicy.v2DeviceCallId("install-123", 42, 1_700_000_000_000L, "incoming")
        assertNotEquals(first, second)
        assertTrue(first.startsWith("dcv2_"))
        assertEquals(
            CallSyncWorker.deviceCallId("+919000000000", 1_700_000_000_000L, "incoming"),
            CallSyncWorker.deviceCallId("09000000000", 1_700_000_000_000L, "incoming"),
        )
    }

    @Test
    fun `retry after accepts both forms and remains bounded`() {
        assertEquals(30_000L, CallSyncPolicy.retryAfterMillis("30"))
        assertEquals(24L * 60 * 60 * 1000, CallSyncPolicy.retryAfterMillis("999999"))
        assertEquals(
            24L * 60 * 60 * 1000,
            CallSyncPolicy.retryAfterMillis("Wed, 21 Oct 2015 07:28:00 GMT", nowMs = 0L),
        )
        assertEquals(null, CallSyncPolicy.retryAfterMillis("not-a-date"))
        assertEquals(null, CallSyncPolicy.retryAfterMillis("-1"))
    }

    @Test
    fun `v2 batch identity is deterministic for the durable ordered batch`() {
        val first = CallSyncPolicy.batchId(listOf("event-a", "event-b"))
        assertEquals(first, CallSyncPolicy.batchId(listOf("event-a", "event-b")))
        assertNotEquals(first, CallSyncPolicy.batchId(listOf("event-b", "event-a")))
        assertTrue(first.startsWith("cb_"))
    }

    @Test
    fun `SIM fingerprint is normalized and never exposes ICCID`() {
        val first = CallLogScanner.simFingerprint(" 8991-1000-1234-5678 ")
        val second = CallLogScanner.simFingerprint("8991100012345678")
        assertEquals(first, second)
        assertTrue(first!!.startsWith("icc:"))
        assertFalse(first.contains("8991"))
        assertEquals(null, CallLogScanner.simFingerprint("123"))
    }

    @Test
    fun `SIM composite fallback is deterministic and privacy safe`() {
        val first = CallLogScanner.compositeSimFingerprint("  Airtel  IN ", 1, "+91 98765 43210", " Work SIM ")
        val second = CallLogScanner.compositeSimFingerprint("airtel in", 1, "43210", "work sim")
        assertEquals(first, second)
        assertTrue(first!!.startsWith("composite:"))
        assertFalse(first.contains("3210"))
        assertEquals(null, CallLogScanner.compositeSimFingerprint(null, 0, null, null))
    }

    @Test
    fun `native high water is stable per tenant user and isolated across users`() {
        val first = jwt("tenant-a", "user-1", 100)
        val rotated = jwt("tenant-a", "user-1", 200)
        val otherUser = jwt("tenant-a", "user-2", 100)
        assertEquals(
            CallSyncPolicy.highWaterPreferenceKey(first),
            CallSyncPolicy.highWaterPreferenceKey(rotated),
        )
        assertNotEquals(
            CallSyncPolicy.highWaterPreferenceKey(first),
            CallSyncPolicy.highWaterPreferenceKey(otherUser),
        )
    }

    @Test
    fun `purpose token exposes install binding and expiry for local renewal only`() {
        val token = jwt("tenant-a", "user-1", 100, "install-123", 1_900_000_000L)
        assertEquals("install-123", CallSyncPolicy.deviceInstallIdFromJwt(token))
        assertEquals(1_900_000_000_000L, CallSyncPolicy.jwtExpiryMillis(token))
        assertEquals("tenant-a:user-1", CallSyncPolicy.credentialScopeFromJwt(token))
    }

    @Test
    fun `movement only credential cannot masquerade as call enrollment`() {
        val now = 1_800_000_000_000L
        assertFalse(
            CallSyncPolicy.callEnrollmentUsable(
                purposeToken = "",
                deviceCredential = "opaque-device-credential",
                credentialExpiresAtMs = now + 60_000L,
                purposeTokenExpiresAtMs = null,
                nowMs = now,
            ),
        )
        assertTrue(
            CallSyncPolicy.callEnrollmentUsable(
                purposeToken = "call-purpose-token",
                deviceCredential = "opaque-device-credential",
                credentialExpiresAtMs = now + 60_000L,
                purposeTokenExpiresAtMs = now - 1L,
                nowMs = now,
            ),
        )
        assertFalse(
            CallSyncPolicy.callEnrollmentUsable(
                purposeToken = "call-purpose-token",
                deviceCredential = "opaque-device-credential",
                credentialExpiresAtMs = now,
                purposeTokenExpiresAtMs = now + 60_000L,
                nowMs = now,
            ),
        )
    }

    @Test
    fun `low battery policy defers only large unplugged recordings`() {
        val large = CallSyncPolicy.LARGE_RECORDING_LOW_BATTERY_BYTES + 1L
        assertTrue(CallSyncPolicy.shouldDeferLargeRecording(large, 14, charging = false))
        assertFalse(CallSyncPolicy.shouldDeferLargeRecording(large, 15, charging = false))
        assertFalse(CallSyncPolicy.shouldDeferLargeRecording(large, 5, charging = true))
        assertFalse(CallSyncPolicy.shouldDeferLargeRecording(1024L, 5, charging = false))
        assertFalse(CallSyncPolicy.shouldDeferLargeRecording(large, null, charging = false))
    }

    @Test
    fun `durable call queue scope isolates account and installation`() {
        val first = CallSyncPolicy.storageScopeKey("tenant-a:user-1", "install-a")
        assertEquals(first, CallSyncPolicy.storageScopeKey(" tenant-a:user-1 ", "install-a"))
        assertNotEquals(first, CallSyncPolicy.storageScopeKey("tenant-a:user-2", "install-a"))
        assertNotEquals(first, CallSyncPolicy.storageScopeKey("tenant-a:user-1", "install-b"))
    }

    @Test
    fun `native configuration generation advances and rolls safely`() {
        assertEquals(1L, CallSyncPolicy.nextConfigGeneration(0L))
        assertEquals(1L, CallSyncPolicy.nextConfigGeneration(-1L))
        assertEquals(1L, CallSyncPolicy.nextConfigGeneration(0x1F_FFFF_FFFF_FFFEL))
    }

    @Test
    fun `only definitive auth dead disables native call collectors`() {
        assertTrue(CallSyncPolicy.haltRequiresCollectorDisable("auth_dead"))
        assertFalse(CallSyncPolicy.haltRequiresCollectorDisable("network"))
        assertFalse(CallSyncPolicy.haltRequiresCollectorDisable("server_503"))
        assertFalse(CallSyncPolicy.haltRequiresCollectorDisable("rate_limited"))
        assertFalse(CallSyncPolicy.haltRequiresCollectorDisable("permission_denied"))
    }

    @Test
    fun `ack clears metadata only when the row content is exactly what was synced`() {
        // The stranded-recording interleaving: drain peeked (hash, no candidate); capture
        // attached a candidate before the ack landed. Clearing now would lose the recording.
        assertFalse(CallSyncPolicy.ackMayClearMetadata("h1", null, "h1", "fp-new"))
        // Fresher payload written between peek and ack — must stay pending and re-send.
        assertFalse(CallSyncPolicy.ackMayClearMetadata("h1", "fp", "h2", "fp"))
        // Candidate replaced by a different file — must stay pending.
        assertFalse(CallSyncPolicy.ackMayClearMetadata("h1", "fp-a", "h1", "fp-b"))
        // Row deleted / hash unreadable — nothing provable, never clear.
        assertFalse(CallSyncPolicy.ackMayClearMetadata("h1", "fp", null, "fp"))
        // Unchanged content (with and without a candidate) is safe to checkpoint.
        assertTrue(CallSyncPolicy.ackMayClearMetadata("h1", "fp", "h1", "fp"))
        assertTrue(CallSyncPolicy.ackMayClearMetadata("h1", null, "h1", null))
    }

    @Test
    fun `first definitive auth rejection retries and a properly spaced second disables`() {
        val spaced = CallSyncPolicy.AUTH_DEAD_MIN_SPACING_MS
        assertFalse(CallSyncPolicy.authDeadShouldDisable(0, spaced))
        assertFalse(CallSyncPolicy.authDeadShouldDisable(1, spaced))
        assertTrue(CallSyncPolicy.authDeadShouldDisable(2, spaced))
        assertTrue(CallSyncPolicy.authDeadShouldDisable(3, spaced + 1))
        // A capture-triggered drain racing seconds after strike one must NOT collapse the
        // grace period — the disable requires both the streak AND the minimum spacing.
        assertFalse(CallSyncPolicy.authDeadShouldDisable(2, 5_000L))
        assertFalse(CallSyncPolicy.authDeadShouldDisable(5, spaced - 1))
        // Unknown first-strike time fails closed (legacy immediate-disable).
        assertTrue(CallSyncPolicy.authDeadShouldDisable(2, null))
        assertTrue(CallSyncPolicy.authDeadShouldDisable(2))
    }

    @Test
    fun `only a fully undecodable queue demands a reset`() {
        assertEquals(
            CallSyncPolicy.QueueReadOutcome.PROCEED,
            CallSyncPolicy.queueReadOutcome(rowsSeen = 0, rowsDecoded = 0),
        )
        assertEquals(
            CallSyncPolicy.QueueReadOutcome.PROCEED,
            CallSyncPolicy.queueReadOutcome(rowsSeen = 5, rowsDecoded = 3),
        )
        assertEquals(
            CallSyncPolicy.QueueReadOutcome.RESET_REQUIRED,
            CallSyncPolicy.queueReadOutcome(rowsSeen = 5, rowsDecoded = 0),
        )
        assertEquals(
            CallSyncPolicy.QueueReadOutcome.RESET_REQUIRED,
            CallSyncPolicy.queueReadOutcome(rowsSeen = 1, rowsDecoded = 0),
        )
    }

    @Test
    fun `v2 and legacy identity namespaces stay disjoint`() {
        // The backend v2 INSERT reuses event_id for the legacy device_call_id column with an
        // ON CONFLICT arbiter on the v2 index only — collision-safe ONLY while these prefixes
        // never overlap. Locks the exact recipes, not just the prefixes.
        val v2 = CallSyncPolicy.v2DeviceCallId("install-01", 42L, 1_752_600_000_000L, "incoming")
        val legacy = CallSyncWorker.deviceCallId("+91 99887 76655", 1_752_600_000_000L, "incoming")
        assertTrue(v2.startsWith("dcv2_"))
        assertTrue(legacy.startsWith("dc_"))
        assertFalse(legacy.startsWith("dcv2_"))
        assertEquals(69, v2.length) // "dcv2_" + 64 hex chars
        assertEquals(67, legacy.length) // "dc_" + 64 hex chars
    }

    // ── PHONE_ACCOUNT_ID resolution (audit 21-Aug-2026) ─────────────────────────────
    // OEM providers write the sub id, ICCID (full/truncated/reformatted), slot index,
    // phone number, or a component handle. Resolution must accept each known shape yet
    // stay fail-closed: anything ambiguous maps to null.

    private val subA = CallSyncPolicy.PhoneAccountSub(
        subId = 3, slotIndex = 0, iccNormalized = "8991000012345678901", numberLast10 = "9876543210",
    )
    private val subB = CallSyncPolicy.PhoneAccountSub(
        subId = 7, slotIndex = 1, iccNormalized = "8991000098765432109", numberLast10 = "9123456780",
    )

    @Test
    fun `phone account resolves the AOSP subscription id`() {
        assertEquals(3, CallSyncPolicy.resolvePhoneAccount("3", listOf(subA, subB)))
        assertEquals(7, CallSyncPolicy.resolvePhoneAccount(" 7 ", listOf(subA, subB)))
    }

    @Test
    fun `phone account resolves full, truncated, and reformatted ICCIDs`() {
        assertEquals(3, CallSyncPolicy.resolvePhoneAccount("8991000012345678901", listOf(subA, subB)))
        // Reformatted with separators/case.
        assertEquals(3, CallSyncPolicy.resolvePhoneAccount("8991-0000-1234-5678-901", listOf(subA, subB)))
        // Truncated suffix (min 8 chars).
        assertEquals(3, CallSyncPolicy.resolvePhoneAccount("12345678901", listOf(subA, subB)))
    }

    @Test
    fun `phone account resolves the line's phone number by last ten digits`() {
        assertEquals(3, CallSyncPolicy.resolvePhoneAccount("+91 98765 43210", listOf(subA, subB)))
        assertEquals(7, CallSyncPolicy.resolvePhoneAccount("09123456780", listOf(subA, subB)))
    }

    @Test
    fun `phone account resolves a slot index only when it cannot be a subscription id`() {
        // "1" matches no subId here → slot fallback picks subB (slot 1).
        assertEquals(7, CallSyncPolicy.resolvePhoneAccount("1", listOf(subA, subB)))
        // "3" IS a live subscription id → never reinterpreted as a slot.
        assertEquals(3, CallSyncPolicy.resolvePhoneAccount("3", listOf(subA, subB)))
    }

    @Test
    fun `phone account resolves component handles embedding the ICCID`() {
        assertEquals(
            7,
            CallSyncPolicy.resolvePhoneAccount(
                "com.android.phone/ims-8991000098765432109",
                listOf(subA, subB),
            ),
        )
    }

    @Test
    fun `phone account resolution fails closed on unknown or ambiguous shapes`() {
        assertEquals(null, CallSyncPolicy.resolvePhoneAccount(null, listOf(subA, subB)))
        assertEquals(null, CallSyncPolicy.resolvePhoneAccount("", listOf(subA, subB)))
        assertEquals(null, CallSyncPolicy.resolvePhoneAccount("garbage-handle", listOf(subA, subB)))
        // Two subscriptions sharing an ICCID prefix → ambiguous → null.
        val twin = subB.copy(iccNormalized = subA.iccNormalized)
        assertEquals(null, CallSyncPolicy.resolvePhoneAccount("8991000012345678901", listOf(subA, twin)))
    }

    private fun jwt(
        tenant: String,
        subject: String,
        issuedAt: Int,
        deviceInstallId: String? = null,
        expirySeconds: Long? = null,
    ): String {
        fun encode(text: String): String = Base64.getUrlEncoder().withoutPadding()
            .encodeToString(text.toByteArray(Charsets.UTF_8))
        val header = encode("{\"alg\":\"none\"}")
        val payload = encode(
            buildString {
                append("{\"tid\":\"").append(tenant)
                append("\",\"sub\":\"").append(subject)
                append("\",\"iat\":").append(issuedAt)
                if (deviceInstallId != null) append(",\"did\":\"").append(deviceInstallId).append('"')
                if (expirySeconds != null) append(",\"exp\":").append(expirySeconds)
                append('}')
            },
        )
        return "$header.$payload.signature"
    }
}
