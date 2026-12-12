package com.anvatrix.anvatrix_crm

import java.security.MessageDigest
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.util.Base64
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap

/**
 * Pure call-sync invariants shared by the Activity reader and the headless worker.
 *
 * Keeping these decisions free of Android framework types makes the privacy and payload boundaries
 * directly unit-testable instead of relying on a successful Android compile as their only check.
 */
object CallSyncPolicy {
    const val NATIVE_BG_CONFIG_GENERATION_KEY = "flutter.anvatrix.bg_config_generation"
    const val MAX_NUMBER_LENGTH = 80
    const val MAX_CACHED_NAME_LENGTH = 160
    const val MAX_FILE_NAME_LENGTH = 220
    const val MAX_MIME_TYPE_LENGTH = 120
    const val MAX_CALL_DURATION_SECONDS = 24L * 60 * 60
    const val MAX_RECORDING_DURATION_MS = 24L * 60 * 60 * 1000
    const val MAX_RECORDING_MATCHED_DELTA_MS = 60L * 60 * 1000
    const val MAX_RECORDING_BYTES = 200L * 1024 * 1024
    const val LARGE_RECORDING_LOW_BATTERY_BYTES = 10L * 1024 * 1024
    const val LOW_BATTERY_RECORDING_PERCENT = 15
    const val MAX_DEVICE_CLOCK_SKEW_MS = 5L * 60 * 1000
    /** Keep native drains bounded so one WorkManager run remains well below its execution budget. */
    const val SYNC_CHUNK_SIZE = 100

    // Two-speed recording backlog drain (owner GO 22-Jul-2026). One WorkManager run stays small
    // (execution budget), but a run that ends with backlog remaining CHAINS a follow-up drain
    // instead of parking until the 15-minute periodic — that parking made a multi-thousand-file
    // backlog take days (2/run × 15 min ≈ 8/hour). Normal chains gently (battery-friendly);
    // TURBO (charging + unmetered Wi-Fi: zero battery/data cost) chains near-continuously.
    // Server rate limits stay respected: a turbo run's ~3 API calls/job spread over the uploads
    // keeps the client far below the per-minute caps, and any 429 still routes through the
    // existing Retry-After ladder.
    // Turbo batch is 20, not 25, so even two full turbo runs landing in one fixed rate-limit
    // window stay within the server's 120/min upload budget (3 API calls per job) — zero 429s
    // by construction instead of leaning on the Retry-After ladder.
    const val RECORDING_JOBS_PER_RUN = 10
    const val RECORDING_JOBS_PER_RUN_TURBO = 20
    const val BACKLOG_CHAIN_DELAY_MS = 60_000L
    const val BACKLOG_CHAIN_TURBO_DELAY_MS = 5_000L
    // Multipart parts per worker run. Turbo (charger + unmetered — zero cost to the agent)
    // moves 10 parts (~100MiB) per run so a long-call recording completes in one or two
    // continuous sessions instead of dripping 3 parts per cycle (owner GO 23-Jul-2026).
    const val MULTIPART_PARTS_PER_RUN = 3
    const val MULTIPART_PARTS_PER_RUN_TURBO = 10

    /** Per-run recording batch size: turbo only when the drain costs the agent nothing. */
    fun recordingJobsPerRun(charging: Boolean, unmetered: Boolean): Int =
        if (charging && unmetered) RECORDING_JOBS_PER_RUN_TURBO else RECORDING_JOBS_PER_RUN

    /** Multipart parts per run: same turbo gate as [recordingJobsPerRun]. */
    fun multipartPartsPerRun(charging: Boolean, unmetered: Boolean): Int =
        if (charging && unmetered) MULTIPART_PARTS_PER_RUN_TURBO else MULTIPART_PARTS_PER_RUN

    /**
     * Delay before the follow-up drain when a clean run still left recording backlog, or null to
     * NOT chain. The chain never runs on METERED data: the historical backlog must not spend an
     * agent's mobile-data plan (a 60s chain would burn 0.3-0.6GB/hour — review 22-Jul-2026).
     * Fresh recordings are unaffected: every call-end capture fires its own zero-delay drain on
     * any network, and metered phones still drain 10/run on the 15-minute periodic (~5x the old
     * rate). Also null on low battery while unplugged — the periodic remains the safety net so a
     * draining battery is never spent on old recordings.
     *
     * [attemptedThisRun] guards the busy-loop: pendingRecordingCount counts jobs whose
     * next_attempt is still in the FUTURE (backoff), so a run that peeked ZERO eligible jobs
     * while backlog > 0 must NOT chain — it would spin empty follow-ups every few seconds for
     * the whole backoff window. Those jobs already own a retry drain from the run that set
     * their backoff, with the 15-minute periodic as the fallback.
     */
    fun backlogChainDelayMs(
        pendingRecordings: Int,
        attemptedThisRun: Int,
        charging: Boolean,
        unmetered: Boolean,
        batteryPercent: Int?,
    ): Long? = when {
        pendingRecordings <= 0 -> null
        attemptedThisRun <= 0 -> null
        !unmetered -> null
        !charging && batteryPercent != null && batteryPercent < LOW_BATTERY_RECORDING_PERCENT -> null
        charging -> BACKLOG_CHAIN_TURBO_DELAY_MS
        else -> BACKLOG_CHAIN_DELAY_MS
    }

    // Stable values from android.provider.CallLog.Calls. Keeping the translation here (instead of
    // in two separate cursor readers) makes every native sync path preserve the provider's exact
    // non-connected disposition. ANSWERED_EXTERNALLY is a connected inbound call.
    private const val ANDROID_INCOMING_TYPE = 1
    private const val ANDROID_OUTGOING_TYPE = 2
    private const val ANDROID_MISSED_TYPE = 3
    private const val ANDROID_VOICEMAIL_TYPE = 4
    private const val ANDROID_REJECTED_TYPE = 5
    private const val ANDROID_BLOCKED_TYPE = 6
    private const val ANDROID_ANSWERED_EXTERNALLY_TYPE = 7

    // OEM (ColorOS/Realme family; also reported on vivo/Asus) NON-STANDARD CallLog types, observed
    // in production via the raw-TYPE diagnostic chip (2026-07-22: agents' outbound dials showed
    // raw TYPE=100) and corroborated by public developer reports: 100 = outgoing, 101 = incoming.
    // These providers sometimes write the OEM value first and NORMALIZE it to 2/1 on a later read;
    // mapping both spellings to the same direction keeps the dedupe hash stable through that flip,
    // so the same physical call can never re-key itself into a duplicate row.
    private const val OEM_COLOROS_OUTGOING_TYPE = 100
    private const val OEM_COLOROS_INCOMING_TYPE = 101

    // Unmapped-call-type diagnostics. Kept PERMANENTLY (decision 26-Aug-2026): this log is how
    // the next unknown OEM CallLog.Calls.TYPE gets discovered, so it outlives the ColorOS 100/101
    // investigation that introduced it. Rate-limited per distinct raw value because the previous
    // version logged once per unmapped ROW per scan, and a 30-day window on an affected phone
    // meant thousands of identical lines per run.
    private val unmappedCallTypeLastLoggedMs = ConcurrentHashMap<Int, Long>()
    const val UNMAPPED_CALL_TYPE_LOG_INTERVAL_MS = 60L * 60 * 1000

    /** True at most once per [UNMAPPED_CALL_TYPE_LOG_INTERVAL_MS] per distinct raw type value. */
    fun shouldLogUnmappedCallType(rawType: Int, nowMs: Long = System.currentTimeMillis()): Boolean {
        val previous = unmappedCallTypeLastLoggedMs[rawType]
        if (previous != null && nowMs - previous < UNMAPPED_CALL_TYPE_LOG_INTERVAL_MS) return false
        unmappedCallTypeLastLoggedMs[rawType] = nowMs
        return true
    }

    fun androidCallType(rawType: Int): String = when (rawType) {
        ANDROID_INCOMING_TYPE -> "incoming"
        ANDROID_OUTGOING_TYPE -> "outgoing"
        ANDROID_MISSED_TYPE -> "missed"
        ANDROID_VOICEMAIL_TYPE -> "voicemail"
        ANDROID_REJECTED_TYPE -> "rejected"
        ANDROID_BLOCKED_TYPE -> "blocked"
        ANDROID_ANSWERED_EXTERNALLY_TYPE -> "incoming"
        OEM_COLOROS_OUTGOING_TYPE -> "outgoing"
        OEM_COLOROS_INCOMING_TYPE -> "incoming"
        else -> "unknown"
    }

    /** Preserve only the wire protocol's explicit values; never turn an unknown type into missed. */
    fun normalizedCallType(value: String?): String = when (value) {
        "incoming", "outgoing", "missed", "rejected", "blocked", "voicemail" -> value
        else -> "unknown"
    }

    /**
     * Older Android builds collapsed every non-incoming/non-outgoing provider type to `missed`
     * before computing device_call_id. Keep that identity for dedupe compatibility while the wire
     * payload carries the exact normalized type.
     */
    fun legacyHashCallType(wireType: String): String = when (wireType) {
        "incoming" -> "incoming"
        "outgoing" -> "outgoing"
        else -> "missed"
    }

    fun configGenerationCurrent(captured: Long, current: Long): Boolean = captured == current

    fun nativeConfigPublishable(
        allowed: Boolean,
        baseUrl: String,
        deviceInstallId: String,
        scope: String,
    ): Boolean = !allowed || (
        baseUrl.isNotBlank() && deviceInstallId.trim().length >= 8 && scope.isNotBlank()
        )

    /** Explicit tenant lease wins; purpose renewal is the normal policy revalidation boundary. */
    fun policyLeaseExpiry(
        explicitLeaseExpiresAtMs: Long?,
        purposeTokenExpiresAtMs: Long?,
        credentialExpiresAtMs: Long?,
    ): Long? = explicitLeaseExpiresAtMs?.takeIf { it > 0L }
        ?: purposeTokenExpiresAtMs?.takeIf { it > 0L }
        ?: credentialExpiresAtMs?.takeIf { it > 0L }

    /** A requested office SIM must still be physically active, even on a one-SIM phone. */
    fun officeSubscriptionPresent(activeSubscriptionIds: Collection<Int>, requestedId: Int?): Boolean =
        requestedId == null || activeSubscriptionIds.contains(requestedId)

    /** Every historical row must prove office-SIM ownership, even when only one SIM is active now. */
    fun officeCallRowAllowed(requestedId: Int?, resolvedRowSubscriptionId: Int?): Boolean =
        requestedId == null || resolvedRowSubscriptionId == requestedId

    /** Android-free view of an active subscription for PHONE_ACCOUNT_ID resolution. */
    data class PhoneAccountSub(
        val subId: Int,
        val slotIndex: Int,
        val iccNormalized: String?,
        val numberLast10: String?,
    )

    fun normalizePhoneAccountText(value: String?): String = value.orEmpty()
        .trim()
        .lowercase(Locale.US)
        .replace(Regex("[^a-z0-9]"), "")

    /**
     * Real OEM CallLog providers write many shapes into PHONE_ACCOUNT_ID: the subscription id
     * (AOSP), the full/truncated/re-formatted ICCID, the slot index, the line's phone number,
     * or a component-style handle embedding one of those. The previous exact sub:/icc: keys
     * silently dropped 100% of rows on such devices while the health plane showed a perfectly
     * healthy phone (audit 21-Aug-2026). Resolution stays FAIL-CLOSED: a row passes only when
     * it maps to exactly ONE active subscription; every ambiguous shape returns null.
     */
    fun resolvePhoneAccount(accountRaw: String?, subs: List<PhoneAccountSub>): Int? {
        val account = accountRaw?.trim().takeUnless { it.isNullOrEmpty() } ?: return null
        // 1. Exact subscription id (the AOSP default).
        account.toIntOrNull()?.let { numeric ->
            subs.filter { it.subId == numeric }
                .takeIf { it.size == 1 }?.let { return it.single().subId }
        }
        val accountNorm = normalizePhoneAccountText(account)
        // 2. ICCID equality on normalized text (case/format differences).
        subs.filter { it.iccNormalized != null && it.iccNormalized == accountNorm }
            .takeIf { it.size == 1 }?.let { return it.single().subId }
        // 3. Truncated/extended ICCID: prefix/suffix containment, both directions, min 8 chars.
        if (accountNorm.length >= 8) {
            subs.filter { sub ->
                val icc = sub.iccNormalized
                icc != null && (
                    icc.startsWith(accountNorm) || icc.endsWith(accountNorm) ||
                        accountNorm.startsWith(icc) || accountNorm.endsWith(icc)
                    )
            }.takeIf { it.size == 1 }?.let { return it.single().subId }
        }
        // 4. The line's phone number (some Samsung/OEM builds): last-10-digit equality.
        val accountDigits = account.filter(Char::isDigit)
        if (accountDigits.length >= 10) {
            val last10 = accountDigits.takeLast(10)
            subs.filter { it.numberLast10 != null && it.numberLast10 == last10 }
                .takeIf { it.size == 1 }?.let { return it.single().subId }
        }
        // 5. Slot index — only when the value cannot be a subscription id (step 1 found none)
        //    and exactly one active subscription sits in that slot.
        account.toIntOrNull()?.let { numeric ->
            if (numeric in 0..9 && subs.none { it.subId == numeric }) {
                subs.filter { it.slotIndex == numeric }
                    .takeIf { it.size == 1 }?.let { return it.single().subId }
            }
        }
        // 6. Component-style handles embedding the ICCID.
        subs.filter { sub ->
            val icc = sub.iccNormalized
            icc != null && icc.length >= 8 && accountNorm.contains(icc)
        }.takeIf { it.size == 1 }?.let { return it.single().subId }
        return null
    }

    /**
     * Audit 26-Aug-2026 (P0-21) — which active subscription owns the office-SIM pick, or null to
     * FAIL CLOSED. Pure so the privacy boundary is testable without a SubscriptionInfo.
     *
     * Order (identical to Dart `OfficeSimSelection.resolveCurrentSim`):
     *   1. The requested subscription id is authoritative within this installation. If it is
     *      still active it wins, REGARDLESS of slot movement.
     *   2. Otherwise only a strong ICC-derived identity may rebind, and only when exactly one
     *      active subscription carries it.
     *   3. A `composite:` fingerprint may NEVER select a different subscription.
     *
     * Rule 3 is the privacy boundary. The composite is `carrier|slotIndex|last4|displayName`, and
     * `last4` is empty whenever the number is withheld — so for two SIMs sharing a carrier and
     * display name the identity collapses to carrier + slot. A slot swap, or a same-carrier SIM
     * inserted into the office slot after the real one was removed, then reproduces the stored
     * hash and binds collection to the PERSONAL SIM. Missing calls are recoverable; leaked calls
     * are not.
     *
     * @param strongFingerprintBySubId active subscription id → its `icc:` hash, or null when the
     *   platform withholds the ICCID (the common case on Android 11+).
     */
    fun resolveOfficeSubscription(
        activeSubIds: Collection<Int>,
        strongFingerprintBySubId: Map<Int, String?>,
        requestedSubId: Int?,
        requestedFingerprint: String?,
    ): Int? {
        if (requestedSubId != null && activeSubIds.contains(requestedSubId)) return requestedSubId
        val requested = requestedFingerprint?.trim()?.takeIf { it.startsWith("icc:") } ?: return null
        val matches = activeSubIds.filter { strongFingerprintBySubId[it] == requested }
        return matches.singleOrNull()
    }

    /** Zero and duplicate fingerprint matches are both unsafe; only exactly one may be selected. */
    fun officeSimFingerprintMatchCount(
        requestedFingerprint: String,
        activeFingerprints: Collection<String?>,
    ): Int = activeFingerprints.count { it == requestedFingerprint }

    /** Reject corrupt/future provider rows before they can poison the persisted high-water mark. */
    fun acceptableCallDate(dateMs: Long, nowMs: Long): Boolean =
        dateMs >= 0L && dateMs <= nowMs + MAX_DEVICE_CLOCK_SKEW_MS

    fun normalizedDurationSeconds(raw: Long): Long =
        raw.coerceIn(0L, MAX_CALL_DURATION_SECONDS)

    fun recordingEligible(callType: String, durationSeconds: Long): Boolean =
        (callType == "incoming" || callType == "outgoing") && durationSeconds > 0L

    /** Metadata always drains; only large audio waits when the device is both low and unplugged. */
    fun shouldDeferLargeRecording(
        sizeBytes: Long,
        batteryPercent: Int?,
        charging: Boolean,
    ): Boolean = sizeBytes > LARGE_RECORDING_LOW_BATTERY_BYTES &&
        batteryPercent != null &&
        batteryPercent in 0 until LOW_BATTERY_RECORDING_PERCENT &&
        !charging

    /** Backend schemas count UTF-16 code units; never leave a dangling high surrogate at the edge. */
    fun clampUtf16(value: String, maxLength: Int): String {
        if (value.length <= maxLength) return value
        var end = maxLength.coerceAtLeast(0)
        if (end > 0 && value[end - 1].isHighSurrogate()) end -= 1
        return value.substring(0, end)
    }

    /**
     * Scope native worker cursors to the JWT's tenant+user pair. The claims are used only as a
     * local preference namespace; the server still performs the cryptographic token validation.
     * A malformed token falls back to a token hash, which remains fail-closed across users.
     */
    fun highWaterPreferenceKey(token: String): String {
        val scope = credentialScopeFromJwt(token) ?: "token:$token"
        return "bg_high_water_ms_${sha256(scope).take(24)}"
    }

    /** Tenant/user identity used only for local isolation; the server still validates the JWT. */
    fun credentialScopeFromJwt(token: String): String? = jwtTenantAndSubject(token)

    fun deviceInstallIdFromJwt(token: String): String? = jwtPayload(token)?.let { jsonStringClaim(it, "did") }

    fun movementSessionIdFromJwt(token: String): String? =
        jwtPayload(token)?.let { jsonStringClaim(it, "mid") }

    fun jwtExpiryMillis(token: String): Long? = jwtPayload(token)?.let { payload ->
        Regex("\"exp\"\\s*:\\s*(\\d{1,12})")
            .find(payload)
            ?.groupValues
            ?.getOrNull(1)
            ?.toLongOrNull()
            ?.times(1000L)
    }

    /** A movement-only device credential must never be mistaken for usable call enrollment. */
    fun callEnrollmentUsable(
        purposeToken: String?,
        deviceCredential: String?,
        credentialExpiresAtMs: Long?,
        purposeTokenExpiresAtMs: Long?,
        nowMs: Long = System.currentTimeMillis(),
    ): Boolean {
        val token = purposeToken?.trim()?.takeIf(String::isNotEmpty) ?: return false
        if (!deviceCredential.isNullOrBlank()) {
            return credentialExpiresAtMs == null || credentialExpiresAtMs > nowMs
        }
        val expiry = purposeTokenExpiresAtMs ?: jwtExpiryMillis(token)
        return expiry == null || expiry > nowMs
    }

    /** Durable queues are isolated by both account and non-restored installation identity. */
    fun storageScopeKey(scope: String, deviceInstallId: String): String =
        sha256("${scope.trim()}|${deviceInstallId.trim()}").take(32)

    fun nextConfigGeneration(current: Long): Long =
        if (current >= 0x1F_FFFF_FFFF_FFFEL || current < 0L) 1L else current + 1L

    /** Only definitive credential revocation disables collectors; transport retries stay enrolled. */
    fun haltRequiresCollectorDisable(status: String): Boolean = status == "auth_dead"

    const val AUTH_DEAD_DISABLE_STREAK = 2
    const val AUTH_DEAD_MIN_SPACING_MS = 10L * 60 * 1000

    /**
     * One definitive 401/403 can be a transient server-side auth misfire; disabling the whole
     * native pipeline on it leaves the phone dark until the app is manually reopened. The first
     * rejection schedules a deferred confirmation drain; a later consecutive one disables — but
     * only after a minimum spacing, so a capture-triggered drain landing seconds after strike
     * one (racing ahead of the deferred confirmation) cannot collapse the grace period. An
     * unknown first-strike time fails closed (legacy immediate-disable behavior).
     */
    fun authDeadShouldDisable(streak: Int, elapsedSinceFirstMs: Long? = null): Boolean =
        streak >= AUTH_DEAD_DISABLE_STREAK &&
            (elapsedSinceFirstMs == null || elapsedSinceFirstMs >= AUTH_DEAD_MIN_SPACING_MS)

    /**
     * An acknowledgement may clear the pending flag only when the row still holds exactly the
     * content that was synced. Capture can attach a recording candidate (or a fresher payload)
     * between peek and ack; clearing then would strand that recording forever, because the next
     * scan sees an unchanged fingerprint on a non-pending row and never re-offers it.
     */
    fun ackMayClearMetadata(
        peekedPayloadHash: String,
        peekedCandidateFingerprint: String?,
        rowPayloadHash: String?,
        rowCandidateFingerprint: String?,
    ): Boolean = peekedPayloadHash == rowPayloadHash &&
        peekedCandidateFingerprint == rowCandidateFingerprint

    enum class QueueReadOutcome { PROCEED, RESET_REQUIRED }

    /**
     * Partially unreadable queues quarantine just the bad rows and proceed; a queue where EVERY
     * pending row failed to decode (Keystore key loss) needs a rebuild from the durable CallLog.
     */
    fun queueReadOutcome(rowsSeen: Int, rowsDecoded: Int): QueueReadOutcome =
        if (rowsSeen > 0 && rowsDecoded == 0) QueueReadOutcome.RESET_REQUIRED
        else QueueReadOutcome.PROCEED

    /** V2 identity is provider-row based and does not collide for same-number same-second calls. */
    fun v2DeviceCallId(
        deviceInstallId: String,
        providerRowId: Long,
        dateMs: Long,
        exactType: String,
    ): String {
        val input = "$deviceInstallId|$providerRowId|$dateMs|${normalizedCallType(exactType)}"
        return "dcv2_${sha256(input)}"
    }

    /** Parses both HTTP delta-seconds and RFC-1123 date forms, bounded to one day. */
    fun retryAfterMillis(value: String?, nowMs: Long = System.currentTimeMillis()): Long? {
        val clean = value?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        clean.toLongOrNull()?.let { seconds ->
            if (seconds < 0L) return null
            return seconds.coerceAtMost(24L * 60 * 60) * 1000L
        }
        val targetMs = runCatching {
            ZonedDateTime.parse(clean, DateTimeFormatter.RFC_1123_DATE_TIME).toInstant().toEpochMilli()
        }.getOrNull() ?: return null
        return (targetMs - nowMs).coerceIn(0L, 24L * 60 * 60 * 1000)
    }

    fun batchId(eventIds: Collection<String>): String =
        "cb_${sha256(eventIds.joinToString("|")).take(64)}"

    private fun jwtTenantAndSubject(token: String): String? {
        val payload = jwtPayload(token) ?: return null
        val tenant = jsonStringClaim(payload, "tid") ?: return null
        val subject = jsonStringClaim(payload, "sub") ?: return null
        return "$tenant:$subject"
    }

    private fun jwtPayload(token: String): String? {
        val parts = token.split('.')
        if (parts.size < 2) return null
        return try {
            String(Base64.getUrlDecoder().decode(padBase64(parts[1])), Charsets.UTF_8)
        } catch (_: Exception) {
            null
        }
    }

    private fun jsonStringClaim(json: String, key: String): String? {
        val escaped = Regex.escape(key)
        return Regex("\"$escaped\"\\s*:\\s*\"([^\"]+)\"")
            .find(json)
            ?.groupValues
            ?.getOrNull(1)
            ?.takeIf { it.isNotEmpty() }
    }

    private fun padBase64(value: String): String = when (value.length % 4) {
        2 -> "$value=="
        3 -> "$value="
        else -> value
    }

    private fun sha256(value: String): String =
        MessageDigest.getInstance("SHA-256")
            .digest(value.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }
}
