package com.anvatrix.anvatrix_crm

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.provider.CallLog
import android.telephony.SubscriptionInfo
import android.telephony.SubscriptionManager
import androidx.core.content.ContextCompat
import java.security.MessageDigest
import java.util.Locale

/** Typed, privacy-gated metadata reader used by the durable native capture worker. */
object CallLogScanner {
    data class CallRow(
        val providerId: Long,
        val number: String,
        val type: String,
        val durationSeconds: Long,
        val dateMs: Long,
        val cachedName: String?,
        val lastModifiedMs: Long? = null,
    )

    enum class Status {
        OK,
        CALL_LOG_PERMISSION_DENIED,
        PHONE_STATE_PERMISSION_DENIED,
        OFFICE_SIM_MISSING,
        OFFICE_SIM_AMBIGUOUS,
        QUERY_FAILED,
    }

    data class ScanResult(
        val status: Status,
        val rows: List<CallRow> = emptyList(),
        // Rows the office-SIM proof could not attribute to ANY active subscription (missing or
        // unresolvable PHONE_ACCOUNT_ID). rows empty + unresolvedRows > 0 = the "healthy but
        // capturing nothing" OEM state that must surface as sim_attribution_failed.
        val unresolvedRows: Int = 0,
        // Rows the office-SIM gate DROPPED (personal SIM / unattributable). IN-MEMORY ONLY: never
        // persisted, never synced. They exist solely so recording matching and PHONE_STATE timing
        // can see that another call happened at that moment and refuse to hand its audio/timing
        // to a nearby office call (dual-SIM cross-linking).
        val otherRows: List<CallRow> = emptyList(),
    )

    fun scan(
        context: Context,
        sinceMs: Long,
        officeSubscriptionId: Int?,
        officeSimFingerprint: String? = null,
    ): ScanResult {
        if (!hasPermission(context, Manifest.permission.READ_CALL_LOG)) {
            return ScanResult(Status.CALL_LOG_PERMISSION_DENIED)
        }

        val needsOfficeGate = officeSubscriptionId != null || !officeSimFingerprint.isNullOrBlank()
        val hasPhoneState = hasPermission(context, Manifest.permission.READ_PHONE_STATE)
        if (needsOfficeGate && !hasPhoneState) return ScanResult(Status.PHONE_STATE_PERMISSION_DENIED)
        val activeSubs = activeSubscriptions(context)
        if (needsOfficeGate && activeSubs.isEmpty()) return ScanResult(Status.OFFICE_SIM_MISSING)

        val manager = subscriptionManager(context)
        val requestedFingerprint = officeSimFingerprint?.trim()?.takeIf { it.isNotEmpty() }
        // Audit 26-Aug-2026 (P0-21). The subscription id is authoritative; a fingerprint may only
        // rebind when it is a strong ICC identity. This deliberately INVERTS the previous order,
        // where the fingerprint won and a number-less `composite:` hash could therefore override a
        // perfectly good active subscription id and bind capture to the wrong physical SIM.
        val resolvedOfficeId = if (needsOfficeGate) {
            CallSyncPolicy.resolveOfficeSubscription(
                activeSubIds = activeSubs.map { it.subscriptionId },
                strongFingerprintBySubId = activeSubs.associate {
                    it.subscriptionId to strongSimIdentity(it)
                },
                requestedSubId = officeSubscriptionId,
                requestedFingerprint = requestedFingerprint,
            ) ?: return ScanResult(Status.OFFICE_SIM_MISSING)
        } else {
            null
        }

        val accountSubs = phoneAccountSubs(activeSubs, manager)
        val resolveCache = HashMap<String, Int?>()
        var unresolvedRows = 0
        val baseProjection = arrayOf(
            CallLog.Calls._ID,
            CallLog.Calls.NUMBER,
            CallLog.Calls.TYPE,
            CallLog.Calls.DURATION,
            CallLog.Calls.DATE,
            CallLog.Calls.CACHED_NAME,
            CallLog.Calls.PHONE_ACCOUNT_ID,
        )
        val projectionWithModified = baseProjection + LAST_MODIFIED
        val rows = ArrayList<CallRow>()
        val otherRows = ArrayList<CallRow>()
        return try {
            val queried = try {
                context.contentResolver.query(
                    CallLog.Calls.CONTENT_URI,
                    projectionWithModified,
                    "${CallLog.Calls.DATE} >= ?",
                    arrayOf(sinceMs.toString()),
                    "${CallLog.Calls.DATE} ASC, ${CallLog.Calls._ID} ASC",
                )
            } catch (_: Exception) {
                context.contentResolver.query(
                    CallLog.Calls.CONTENT_URI,
                    baseProjection,
                    "${CallLog.Calls.DATE} >= ?",
                    arrayOf(sinceMs.toString()),
                    "${CallLog.Calls.DATE} ASC, ${CallLog.Calls._ID} ASC",
                )
            }
            queried?.use { cursor ->
                val idCol = cursor.getColumnIndexOrThrow(CallLog.Calls._ID)
                val numberCol = cursor.getColumnIndexOrThrow(CallLog.Calls.NUMBER)
                val typeCol = cursor.getColumnIndexOrThrow(CallLog.Calls.TYPE)
                val durationCol = cursor.getColumnIndexOrThrow(CallLog.Calls.DURATION)
                val dateCol = cursor.getColumnIndexOrThrow(CallLog.Calls.DATE)
                val nameCol = cursor.getColumnIndexOrThrow(CallLog.Calls.CACHED_NAME)
                val accountCol = cursor.getColumnIndex(CallLog.Calls.PHONE_ACCOUNT_ID)
                val lastModifiedCol = cursor.getColumnIndex(LAST_MODIFIED)
                while (cursor.moveToNext()) {
                    val rawType = cursor.getInt(typeCol)
                    val mappedType = CallSyncPolicy.androidCallType(rawType)
                    val durationSeconds = cursor.getLong(durationCol)
                    val dateMs = cursor.getLong(dateCol)
                    if (resolvedOfficeId != null) {
                        val account = if (accountCol >= 0) cursor.getString(accountCol) else null
                        val resolved = account?.let { acct ->
                            resolveCache.getOrPut(acct) {
                                CallSyncPolicy.resolvePhoneAccount(acct, accountSubs)
                            }
                        }
                        if (resolved == null) unresolvedRows += 1
                        if (!CallSyncPolicy.officeCallRowAllowed(resolvedOfficeId, resolved)) {
                            // Kept in memory only as a matching competitor; no name is retained.
                            otherRows += CallRow(
                                providerId = cursor.getLong(idCol),
                                number = cursor.getString(numberCol) ?: "",
                                type = mappedType,
                                durationSeconds = durationSeconds,
                                dateMs = dateMs,
                                cachedName = null,
                            )
                            continue
                        }
                    }
                    if (mappedType == "unknown" &&
                        CallSyncPolicy.shouldLogUnmappedCallType(rawType)
                    ) {
                        // Permanent diagnostic (decision 26-Aug-2026): the raw OEM
                        // CallLog.Calls.TYPE integer, so a phone reporting a value outside the
                        // AOSP 1..7 range can be identified and mapped in androidCallType().
                        // PII-free — no number/name. Rate-limited per distinct raw value.
                        android.util.Log.w(
                            "AnvatrixCallType",
                            "unmapped raw TYPE=$rawType duration=${durationSeconds}s dateMs=$dateMs (bg scanner)",
                        )
                    }
                    val lastModifiedMs = if (lastModifiedCol >= 0 && !cursor.isNull(lastModifiedCol)) {
                        cursor.getLong(lastModifiedCol).takeIf { it > 0L }
                    } else {
                        null
                    }
                    rows += CallRow(
                        providerId = cursor.getLong(idCol),
                        number = cursor.getString(numberCol) ?: "",
                        type = mappedType,
                        durationSeconds = durationSeconds,
                        dateMs = dateMs,
                        cachedName = cursor.getString(nameCol),
                        lastModifiedMs = lastModifiedMs,
                    )
                }
            }
            ScanResult(Status.OK, rows, unresolvedRows, otherRows)
        } catch (_: Exception) {
            ScanResult(Status.QUERY_FAILED)
        }
    }

    /** Legacy map shape retained for callers compiled against the former scanner. */
    fun scanRecent(context: Context, sinceMs: Long, officeSubscriptionId: Int?): List<Map<String, Any?>> =
        scan(context, sinceMs, officeSubscriptionId).rows.map { row ->
            mapOf(
                "providerId" to row.providerId,
                "number" to row.number,
                "type" to row.type,
                "durationSeconds" to row.durationSeconds,
                "dateMs" to row.dateMs,
                "cachedName" to row.cachedName,
            )
        }

    /** Stable across Android subscription-id churn when the OS exposes the ICC identity. */
    internal fun simFingerprint(iccId: String?): String? {
        val normalized = iccId?.trim()?.lowercase(Locale.US)?.replace(Regex("[^a-z0-9]"), "")
            ?.takeIf { it.length >= 8 }
            ?: return null
        val digest = MessageDigest.getInstance("SHA-256")
            .digest(normalized.toByteArray(Charsets.UTF_8))
            .joinToString("") { byte -> "%02x".format(byte.toInt() and 0xff) }
        return "icc:$digest"
    }

    /** Privacy-safe fallback when Android withholds ICCID. Must match Dart exactly. */
    internal fun compositeSimFingerprint(
        carrierName: String?,
        slotIndex: Int,
        phoneNumber: String?,
        displayName: String?,
    ): String? {
        val carrier = normalizeCompositeText(carrierName)
        val display = normalizeCompositeText(displayName)
        val lastFour = phoneNumber.orEmpty().filter(Char::isDigit).takeLast(4)
        if (carrier.isEmpty() && display.isEmpty() && lastFour.isEmpty()) return null
        val source = "composite:$carrier|$slotIndex|$lastFour|$display"
        val digest = MessageDigest.getInstance("SHA-256")
            .digest(source.toByteArray(Charsets.UTF_8))
            .joinToString("") { byte -> "%02x".format(byte.toInt() and 0xff) }
        return "composite:$digest"
    }

    /**
     * The ONLY fingerprint form allowed to rebind an office-SIM pick to a subscription: the
     * ICC-derived hash. It is derived from the SIM card itself, so it survives slot movement and
     * subscription-id re-minting. Null whenever the platform withholds the ICCID — privileged on
     * Android 11+, so null is the common case, and the caller must then fail closed (P0-21).
     */
    internal fun strongSimIdentity(info: SubscriptionInfo): String? = try {
        simFingerprint(info.iccId)
    } catch (_: SecurityException) {
        null
    }

    /**
     * Every fingerprint spelling this SIM may be STORED under, most-specific first. The FIRST
     * entry is the primary — the one published to Flutter and re-saved into the agent's pick.
     *
     * Why a LIST: `compositeSimFingerprint` hashes the SIM's phone number, which is only readable
     * with READ_PHONE_NUMBERS on Android 11+, so granting that permission silently changes the
     * composite hash of a SIM whose number was previously withheld. Publishing the alternatives
     * lets Flutter recognise a stored pick across that change.
     *
     * NOT a resolution path (audit 26-Aug-2026, P0-21). These values are for PUBLISHING and
     * CORROBORATION only. Office-SIM resolution goes through
     * [CallSyncPolicy.resolveOfficeSubscription], where the subscription id is authoritative and
     * only [strongSimIdentity] may rebind — because a `composite:` hash reduces to carrier + slot
     * whenever the number is withheld, and would otherwise bind capture to the wrong physical SIM
     * after a slot swap or a same-carrier replacement.
     */
    internal fun simFingerprintCandidates(
        info: SubscriptionInfo,
        manager: SubscriptionManager? = null,
    ): List<String> {
        val out = LinkedHashSet<String>()
        val carrier = safeText { info.carrierName?.toString() }
        val display = safeText { info.displayName?.toString() }
        val slot = info.simSlotIndex
        try {
            simFingerprint(info.iccId)?.let(out::add)
        } catch (_: SecurityException) {
            // ICCID is privileged on Android 11+; the composite forms below still identify it.
        }
        val number = subscriptionPhoneNumber(manager, info)
        if (!number.isNullOrBlank()) {
            compositeSimFingerprint(carrier, slot, number, display)?.let(out::add)
        }
        // ALWAYS emit the number-less spelling: it is what a pre-READ_PHONE_NUMBERS install saved.
        compositeSimFingerprint(carrier, slot, null, display)?.let(out::add)
        return out.toList()
    }

    /** The spelling to publish/persist for this SIM — the first of [simFingerprintCandidates]. */
    internal fun simFingerprint(
        info: SubscriptionInfo,
        manager: SubscriptionManager? = null,
    ): String? = simFingerprintCandidates(info, manager).firstOrNull()

    private fun normalizeCompositeText(value: String?): String = value.orEmpty()
        .trim()
        .lowercase(Locale.US)
        .replace(Regex("\\s+"), " ")

    private inline fun safeText(read: () -> String?): String? = try {
        read()
    } catch (_: SecurityException) {
        null
    }

    /**
     * The SIM's own MSISDN. Needs READ_PHONE_NUMBERS on Android 11+ — without it both accessors
     * return empty, which is what killed PHONE_ACCOUNT_ID strategy 4 in [CallSyncPolicy
     * .resolvePhoneAccount] on OEMs that stamp the line number into the call log. Android 13+
     * deprecates SubscriptionInfo.getNumber() in favour of SubscriptionManager.getPhoneNumber().
     */
    @Suppress("DEPRECATION")
    internal fun subscriptionPhoneNumber(
        manager: SubscriptionManager?,
        info: SubscriptionInfo,
    ): String? {
        if (manager != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val fromManager = try {
                manager.getPhoneNumber(info.subscriptionId)
            } catch (_: Exception) {
                null
            }
            if (!fromManager.isNullOrBlank()) return fromManager
        }
        return try {
            info.number?.takeIf { it.isNotBlank() }
        } catch (_: SecurityException) {
            null
        }
    }

    private fun hasPermission(context: Context, permission: String): Boolean =
        ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED

    private fun subscriptionManager(context: Context): SubscriptionManager? =
        context.getSystemService(Context.TELEPHONY_SUBSCRIPTION_SERVICE) as? SubscriptionManager

    private fun activeSubscriptions(context: Context): List<SubscriptionInfo> {
        if (!hasPermission(context, Manifest.permission.READ_PHONE_STATE)) return emptyList()
        val manager = subscriptionManager(context) ?: return emptyList()
        return try {
            manager.activeSubscriptionInfoList ?: emptyList()
        } catch (_: SecurityException) {
            emptyList()
        }
    }

    private fun phoneAccountSubs(
        subs: List<SubscriptionInfo>,
        manager: SubscriptionManager?,
    ): List<CallSyncPolicy.PhoneAccountSub> =
        subs.map { sub ->
            CallSyncPolicy.PhoneAccountSub(
                subId = sub.subscriptionId,
                slotIndex = sub.simSlotIndex,
                iccNormalized = try {
                    sub.iccId?.let(CallSyncPolicy::normalizePhoneAccountText)?.takeIf { it.length >= 8 }
                } catch (_: SecurityException) {
                    null
                },
                numberLast10 = subscriptionPhoneNumber(manager, sub)
                    ?.filter(Char::isDigit)
                    ?.takeLast(10)
                    ?.takeIf { it.length == 10 },
            )
        }

    // Public on API 29+; older / OEM providers may omit the column. Never throw on absence.
    private const val LAST_MODIFIED = "last_modified"
}
