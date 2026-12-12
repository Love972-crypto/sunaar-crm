package com.anvatrix.anvatrix_crm

import android.Manifest
import android.app.Activity
import android.app.ActivityManager
import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.CallLog
import android.provider.Settings
import android.telephony.SubscriptionInfo
import android.telephony.SubscriptionManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.Calendar
import java.util.Locale
import java.util.concurrent.Callable
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

class CallLogReader(private val activity: FlutterActivity) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val executor = Executors.newSingleThreadExecutor()
    private val recordingExecutor = Executors.newSingleThreadExecutor()
    // Dedicated DAEMON worker for the possibly-wedging recording scan (see attachRecordingMatches).
    // Daemon so a thread stuck forever in a native MediaMetadataRetriever call can't keep the process
    // alive; reused (not per-call) + single-flighted so a stuck scan never piles up threads.
    private val recordingScanExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "anvatrix-recording-scan").apply { isDaemon = true }
    }
    private val recordingScanRunning = AtomicBoolean(false)
    private val recordingScanGeneration = AtomicInteger(0)
    private val recordingScanStartedAtMs = AtomicLong(0L)
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingRecordingFolderResult: MethodChannel.Result? = null

    fun register(flutterEngine: FlutterEngine) {
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getPermissionStatus" -> result.success(permissionStatus())
                "requestPermissions" -> requestPermissions(result)
                // Each opener returns whether the INTENDED settings screen actually launched,
                // so Flutter never shows a false "settings opened" success on a silent no-op
                // (Day 92). false → the UI shows manual steps + an App Info fallback.
                "openManageStorageSettings" -> result.success(openManageStorageSettings())
                "openBatteryOptimizationSettings" -> result.success(openBatteryOptimizationSettings())
                "openDataSaverSettings" -> result.success(openDataSaverSettings())
                "openAutoRevokeSettings" -> result.success(openAutoRevokeSettings())
                "openOemAutostartSettings" -> result.success(openOemAutostartSettings())
                "openAppSettings" -> result.success(openAppSettings())
                "getRecordingSearchRoots" -> result.success(recordingSearchRoots())
                "chooseRecordingFolder" -> chooseRecordingFolder(result)
                "getRecordingFolderSelection" ->
                    result.success(SafRecordingFolder.selection(activity)?.toMap())
                "listRecordingFolders" -> result.success(listRecordingFolders(call.argument<String>("path")))
                "getRecordingFolder" -> result.success(userRecordingFolder())
                "setRecordingFolder" -> result.success(setRecordingFolder(call.argument<String>("path")))
                "clearRecordingFolder" -> result.success(clearRecordingFolder())
                "listSims" -> result.success(listSims())
                "getRecentCalls" -> readRecentCalls(call, result)
                "materializeRecording" -> materializeRecording(call, result)
                "releaseMaterializedRecording" -> result.success(
                    RecordingUploader.releaseMaterializedRecording(
                        activity,
                        call.argument<String>("path"),
                    ),
                )
                else -> result.notImplemented()
            }
        }
    }

    fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQUEST_CODE) return false
        pendingPermissionResult?.success(permissionStatus())
        pendingPermissionResult = null
        return true
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != RECORDING_FOLDER_REQUEST_CODE) return false
        val pending = pendingRecordingFolderResult
        pendingRecordingFolderResult = null
        if (pending == null) return true
        val treeUri = data?.data
        if (resultCode != Activity.RESULT_OK || treeUri == null) {
            pending.success(null)
            return true
        }
        val selection = SafRecordingFolder.persist(activity, treeUri, data.flags)
        if (selection == null) {
            pending.error(
                "recording_folder_grant_failed",
                "Android did not grant persistent read access to this folder.",
                null,
            )
        } else {
            pending.success(selection.toMap())
            CallCaptureWorker.enqueueNow(activity.applicationContext)
        }
        return true
    }

    private fun chooseRecordingFolder(result: MethodChannel.Result) {
        if (pendingRecordingFolderResult != null) {
            result.error("recording_folder_picker_active", "A folder picker is already open.", null)
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
            addFlags(Intent.FLAG_GRANT_PREFIX_URI_PERMISSION)
        }
        pendingRecordingFolderResult = result
        try {
            activity.startActivityForResult(intent, RECORDING_FOLDER_REQUEST_CODE)
        } catch (error: Exception) {
            pendingRecordingFolderResult = null
            result.error(
                "recording_folder_picker_unavailable",
                error.message ?: "Android could not open the folder picker.",
                null,
            )
        }
    }

    private fun requestPermissions(result: MethodChannel.Result) {
        if (pendingPermissionResult != null) {
            result.error("permission_request_active", "A permission request is already open.", null)
            return
        }
        val missing = runtimePermissions().filter { !hasPermission(it) }
        if (missing.isEmpty()) {
            result.success(permissionStatus())
            return
        }
        pendingPermissionResult = result
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            activity.requestPermissions(missing.toTypedArray(), REQUEST_CODE)
        } else {
            pendingPermissionResult?.success(permissionStatus())
            pendingPermissionResult = null
        }
    }

    private fun readRecentCalls(call: MethodCall, result: MethodChannel.Result) {
        if (!hasPermission(Manifest.permission.READ_CALL_LOG)) {
            result.error("permission_denied", "READ_CALL_LOG is required to read device calls.", null)
            return
        }
        // Office-SIM-only call tracking: when an office subscription id is supplied, ONLY that
        // SIM's calls survive — every other SIM's row is dropped HERE, in the cursor loop, BEFORE
        // attachRecordingMatches() scans any audio. So a personal-SIM call's metadata AND its
        // recording never leave the device. Null = no filter (tenant filtering off, or a legacy
        // agent being grandfathered) → all SIMs are read, exactly as before.
        val officeSubscriptionId = call.argument<Number>("officeSubscriptionId")?.toInt()
        executor.execute {
            try {
                val since = sixMonthsAgoMillis()
                val activeSubs = activeSubscriptions()
                // Office filter requested but SIMs can't be enumerated (e.g. READ_PHONE_STATE
                // was revoked AFTER the Dart-side check) → refuse to read rather than returning
                // every SIM's calls unfiltered. Empty is privacy-safe; the next read recovers.
                if (officeSubscriptionId != null && activeSubs.isEmpty()) {
                    mainHandler.post { result.success(emptyList<Map<String, Any?>>()) }
                    return@execute
                }
                // A selected SIM can be removed/replaced while this Activity is alive. Never let a
                // stale id degrade a now-single-SIM phone into sync-all; wait for the office gate to
                // resolve the replacement explicitly.
                if (!CallSyncPolicy.officeSubscriptionPresent(
                        activeSubs.map { it.subscriptionId },
                        officeSubscriptionId,
                    )
                ) {
                    mainHandler.post { result.success(emptyList<Map<String, Any?>>()) }
                    return@execute
                }
                val accountIndex = accountIdToSub(activeSubs)
                val officeSlot =
                    activeSubs.firstOrNull { it.subscriptionId == officeSubscriptionId }?.simSlotIndex
                // Active-SIM count cannot prove a HISTORICAL row's owner: a removed personal SIM's
                // calls remain in CallLog after the office SIM becomes the only active one.
                val filterActive = officeSubscriptionId != null

                val projection = arrayOf(
                    CallLog.Calls.NUMBER,
                    CallLog.Calls.TYPE,
                    CallLog.Calls.DURATION,
                    CallLog.Calls.DATE,
                    CallLog.Calls.CACHED_NAME,
                    CallLog.Calls.PHONE_ACCOUNT_ID,
                )
                val rows = mutableListOf<MutableMap<String, Any?>>()
                activity.contentResolver.query(
                    CallLog.Calls.CONTENT_URI,
                    projection,
                    "${CallLog.Calls.DATE} >= ?",
                    arrayOf(since.toString()),
                    "${CallLog.Calls.DATE} DESC",
                )?.use { cursor ->
                    val numberCol = cursor.getColumnIndexOrThrow(CallLog.Calls.NUMBER)
                    val typeCol = cursor.getColumnIndexOrThrow(CallLog.Calls.TYPE)
                    val durationCol = cursor.getColumnIndexOrThrow(CallLog.Calls.DURATION)
                    val dateCol = cursor.getColumnIndexOrThrow(CallLog.Calls.DATE)
                    val nameCol = cursor.getColumnIndexOrThrow(CallLog.Calls.CACHED_NAME)
                    // Defensive: a few OEM providers omit PHONE_ACCOUNT_ID → -1 (never throws).
                    val accountCol = cursor.getColumnIndex(CallLog.Calls.PHONE_ACCOUNT_ID)

                    while (cursor.moveToNext()) {
                        val phoneAccountId =
                            if (accountCol >= 0) cursor.getString(accountCol) else null
                        // PHONE_ACCOUNT_ID is either a subscription id or an ICCID — look up both
                        // namespaces so a (pathological) ICCID==subId string can't cross-match.
                        val resolved = phoneAccountId?.let {
                            accountIndex["sub:$it"] ?: accountIndex["icc:$it"]
                        }

                        if (!CallSyncPolicy.officeCallRowAllowed(
                                officeSubscriptionId,
                                resolved?.subId,
                            )
                        ) {
                            // Not provably the office SIM (a different SIM, or unresolvable on this
                            // OEM) → drop for privacy. Never reaches attachRecordingMatches().
                            continue
                        }

                        val rawType = cursor.getInt(typeCol)
                        val mappedType = normalizeType(rawType)
                        if (mappedType == "unknown" &&
                            CallSyncPolicy.shouldLogUnmappedCallType(rawType)
                        ) {
                            // Permanent diagnostic (decision 26-Aug-2026): the raw OEM
                            // CallLog.Calls.TYPE integer, so a phone reporting a value outside
                            // the AOSP 1..7 range can be identified and mapped in
                            // androidCallType(). PII-free — no number/name. Rate-limited.
                            android.util.Log.w(
                                "AnvatrixCallType",
                                "unmapped raw TYPE=$rawType duration=${cursor.getLong(durationCol)}s " +
                                    "dateMs=${cursor.getLong(dateCol)} (fg reader)",
                            )
                        }
                        rows.add(
                            mutableMapOf(
                                "number" to (cursor.getString(numberCol) ?: ""),
                                "type" to mappedType,
                                // The raw OEM CallLog.Calls.TYPE integer. Retained for diagnostics
                                // (a value outside AOSP 1..7 identifies a new OEM type to map);
                                // the end-user chip that rendered it is being removed separately.
                                "rawType" to rawType,
                                "durationSeconds" to cursor.getLong(durationCol),
                                "dateMs" to cursor.getLong(dateCol),
                                "cachedName" to cursor.getString(nameCol),
                                // Transient SIM attribution. Dart keeps these OUT of the dedupe
                                // hash and never forwards them to the backend.
                                "subscriptionId" to
                                    (if (filterActive) officeSubscriptionId else resolved?.subId),
                                "phoneAccountId" to phoneAccountId,
                                "simSlotIndex" to (if (filterActive) officeSlot else resolved?.slotIndex),
                            ),
                        )
                    }
                }
                applyCallTiming(rows)
                attachRecordingMatches(rows)
                mainHandler.post { result.success(rows) }
            } catch (e: SecurityException) {
                mainHandler.post {
                    result.error("permission_denied", e.message ?: "Call log permission denied.", null)
                }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error("call_log_read_failed", e.message ?: "Could not read device calls.", null)
                }
            }
        }
    }

    /**
     * Makes a stable cache snapshot of a MediaStore recording for Flutter's foreground uploader.
     * The copy runs off the UI thread and is bounded/verified by RecordingUploader.
     */
    private fun materializeRecording(call: MethodCall, result: MethodChannel.Result) {
        val contentUri = call.argument<String>("contentUri")?.trim().orEmpty()
        val fileName = call.argument<String>("fileName")?.trim().orEmpty()
        val expectedSize = call.argument<Number>("expectedSizeBytes")?.toLong() ?: 0L
        val timestampMs = call.argument<Number>("timestampMs")?.toLong() ?: 0L
        if (contentUri.isEmpty() || fileName.isEmpty()) {
            result.error(
                "invalid_recording",
                "contentUri and fileName are required.",
                null,
            )
            return
        }
        recordingExecutor.execute {
            val path = RecordingUploader.materializeContentUri(
                activity,
                contentUri,
                fileName,
                expectedSize,
                timestampMs,
            )
            mainHandler.post { result.success(path) }
        }
    }

    // One active SIM/subscription resolved from a CallLog PHONE_ACCOUNT_ID.
    private data class ResolvedSub(val subId: Int, val slotIndex: Int)

    private fun subscriptionManager(): SubscriptionManager? =
        activity.getSystemService(Context.TELEPHONY_SUBSCRIPTION_SERVICE) as? SubscriptionManager

    // Active subscriptions, or empty if READ_PHONE_STATE is denied (we never throw — the caller
    // treats "no SIM info" as "can't attribute", which the Dart state machine surfaces).
    private fun activeSubscriptions(): List<SubscriptionInfo> {
        if (!hasPermission(Manifest.permission.READ_PHONE_STATE)) return emptyList()
        val sm = subscriptionManager() ?: return emptyList()
        return try {
            sm.activeSubscriptionInfoList ?: emptyList()
        } catch (_: SecurityException) {
            emptyList()
        }
    }

    // Map every candidate PHONE_ACCOUNT_ID string a CallLog row might carry → its subscription.
    // PHONE_ACCOUNT_ID is OEM-variable: usually the subscription id as a string, sometimes the
    // ICCID — so we index BOTH. (Asserted/verified on real dual-SIM hardware during rollout.)
    private fun accountIdToSub(subs: List<SubscriptionInfo>): Map<String, ResolvedSub> {
        val map = HashMap<String, ResolvedSub>()
        for (s in subs) {
            val resolved = ResolvedSub(s.subscriptionId, s.simSlotIndex)
            map["sub:${s.subscriptionId}"] = resolved
            val icc = s.iccId
            if (!icc.isNullOrBlank()) map["icc:$icc"] = resolved
        }
        return map
    }

    // Active SIMs for the in-app office-SIM picker. Empty if READ_PHONE_STATE is denied. Returns
    // only display-safe fields (carrier, slot, masked-ish number/ICCID when available) — never a
    // raw identifier that is then sent to the backend (the backend stores only a label + status).
    private fun listSims(): List<Map<String, Any?>> {
        val manager = subscriptionManager()
        return activeSubscriptions().map { info ->
            mapOf(
                "subscriptionId" to info.subscriptionId,
                "slotIndex" to info.simSlotIndex,
                "carrierName" to (info.carrierName?.toString() ?: ""),
                "displayName" to (info.displayName?.toString() ?: ""),
                "number" to simNumber(info),
                "iccid" to info.iccId?.takeIf { it.isNotBlank() },
                // Persist this hash (not the raw ICCID) beside the selected subscription id. Native
                // background capture can then resolve Android's post-reboot subscription-id churn.
                "simFingerprint" to CallLogScanner.simFingerprint(info, manager),
                // Every spelling this SIM may already be STORED under. Dart matches a saved pick
                // against the whole list, so a pick made before READ_PHONE_NUMBERS was granted
                // (number-less composite hash) keeps resolving instead of going selectedAbsent.
                "simFingerprintAlts" to CallLogScanner.simFingerprintCandidates(info, manager),
            )
        }
    }

    private fun simNumber(info: SubscriptionInfo): String? =
        CallLogScanner.subscriptionPhoneNumber(subscriptionManager(), info)

    private fun permissionStatus(): Map<String, Any?> {
        val mediaRequired = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU
        val storageRequired = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R
        val batteryRequired = Build.VERSION.SDK_INT >= Build.VERSION_CODES.M
        return mapOf(
            "supported" to true,
            "readCallLogGranted" to hasPermission(Manifest.permission.READ_CALL_LOG),
            "phoneStateGranted" to hasPermission(Manifest.permission.READ_PHONE_STATE),
            // Audit 26-Aug-2026 (P0-1). Diagnostic only — call reading never depends on it, but a
            // denial explains a missing ••1234 in the SIM picker and a sim_attribution_failed on
            // OEMs whose PHONE_ACCOUNT_ID carries the line number.
            "phoneNumbersGranted" to (
                Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
                    hasPermission(Manifest.permission.READ_PHONE_NUMBERS)
                ),
            "mediaAudioRequired" to mediaRequired,
            "mediaAudioGranted" to (!mediaRequired || hasPermission(Manifest.permission.READ_MEDIA_AUDIO)),
            // Day 108 — the media-read permission enables the MediaStore scan (the easy, universal
            // grant); `manageStorage` is now only the OPTIONAL all-files power path.
            "mediaReadGranted" to hasMediaReadPermission(),
            "manageStorageRequired" to storageRequired,
            "manageStorageGranted" to (!storageRequired || Environment.isExternalStorageManager()),
            // Authoritative: whether recordings can actually be scanned (either path). The Dart
            // CallLogPermissionStatus.recordingAccessGranted trusts this when present.
            "recordingScanGranted" to canScanRecordings(),
            "batteryOptimizationRequired" to batteryRequired,
            "batteryOptimizationIgnored" to (!batteryRequired || isIgnoringBatteryOptimizations()),
            // 23-Jul-2026 audit: the two silent background-network killers the setup UI never
            // knew about. Data Saver ON + metered network blocks ALL background requests (the
            // worker runs, every call fails, even health reports go dark); App-Info "Restricted"
            // battery blocks jobs outright and needs App Info — not the exemption dialog.
            "dataSaverBlocked" to isDataSaverBlocking(),
            "backgroundRestricted" to isBackgroundRestricted(),
            // Audit 21-Aug-2026: Android 11+ "Pause app activity if unused" revokes the call/media
            // permissions after ~60-90 unopened days — the exact usage pattern this product targets.
            // true → the setup UI must walk the agent to the unused-app settings toggle.
            "autoRevokeAtRisk" to CallMobileHealthReporter.autoRevokeAtRisk(activity),
            "oemAutostartRequired" to isOemWithKnownAutostart(),
            "manufacturer" to manufacturerName(),
            "batteryLevelPercent" to batteryLevelPercent(),
            "recordingSearchRoots" to recordingSearchRoots(),
            "recordingFolderUri" to SafRecordingFolder.selection(activity)?.uri,
            "recordingFolderLabel" to SafRecordingFolder.selection(activity)?.label,
            // Audit 21-Aug-2026: an OEM recorder folder that exists on disk but is invisible to
            // MediaStore can only be scanned through the user-picked SAF tree. true → setup must
            // treat the folder pick as REQUIRED, not optional, or those recordings never arrive.
            "recordingFolderRequired" to recordingFolderRequired(),
        )
    }

    private fun recordingFolderRequired(): Boolean {
        return try {
            if (SafRecordingFolder.selection(activity) != null) return false
            if (RecordingMatch.canRawScan(activity)) return false
            if (!hasMediaReadPermission()) return false
            val roots = OemRecordingPaths.pathStringsFor(manufacturerName())
                .filter { File(it).isDirectory }
            roots.isNotEmpty() && roots.none { mediaStoreSeesRoot(it) }
        } catch (_: Exception) {
            false
        }
    }

    private fun mediaStoreSeesRoot(root: String): Boolean = try {
        activity.contentResolver.query(
            android.provider.MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
            arrayOf(android.provider.MediaStore.Audio.Media._ID),
            "${android.provider.MediaStore.Audio.Media.DATA} LIKE ?",
            arrayOf("$root%"),
            null,
        )?.use { it.moveToFirst() } ?: false
    } catch (_: Exception) {
        false
    }

    private fun runtimePermissions(): List<String> {
        val permissions = mutableListOf(
            Manifest.permission.READ_CALL_LOG,
            Manifest.permission.READ_PHONE_STATE,
        )
        // Audit 26-Aug-2026 (P0-1): the SIM's own number is withheld on Android 11+ without this,
        // which kills the line-number arm of PHONE_ACCOUNT_ID resolution (and the ••1234 in the
        // SIM picker). Same PHONE group as READ_PHONE_STATE, so Android grants it in the SAME
        // dialog rather than adding a trip. Introduced in API 26 — never request it below that.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            permissions.add(Manifest.permission.READ_PHONE_NUMBERS)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            permissions.add(Manifest.permission.READ_MEDIA_AUDIO)
        } else {
            // API ≤32: the media-read permission that powers the MediaStore recording scan
            // (manifest declares it with maxSdkVersion=32). Bundled into the main grant so
            // recordings work right after the agent allows access — no separate trip.
            permissions.add(Manifest.permission.READ_EXTERNAL_STORAGE)
        }
        return permissions
    }

    private fun hasPermission(permission: String): Boolean {
        return Build.VERSION.SDK_INT < Build.VERSION_CODES.M ||
            activity.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
    }

    /**
     * Data Saver is ON and the active network is metered → Android blocks every background
     * network call for this app unless the user whitelists it ("Unrestricted data usage").
     * The sync worker still RUNS (its constraint is only CONNECTED), so without this flag the
     * stall is invisible — even the health report fails silently (audit 23-Jul-2026).
     */
    private fun isDataSaverBlocking(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return false
        val cm = activity.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            ?: return false
        return cm.isActiveNetworkMetered &&
            cm.restrictBackgroundStatus == ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED
    }

    /** App-Info "Restricted" battery mode — jobs are blocked outright; only App Info fixes it. */
    private fun isBackgroundRestricted(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return false
        val am = activity.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        return am?.isBackgroundRestricted == true
    }

    // Opens the app's "Unrestricted data usage" toggle (Data Saver whitelist); App Info fallback.
    private fun openDataSaverSettings(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            val intent = Intent(
                Settings.ACTION_IGNORE_BACKGROUND_DATA_RESTRICTIONS_SETTINGS,
                Uri.parse("package:${activity.packageName}"),
            )
            if (startActivitySafely(intent)) return true
        }
        return openAppSettings()
    }

    // Opens the "Pause app activity if unused" section so the agent can flip it off.
    // Intent.ACTION_AUTO_REVOKE_PERMISSIONS lands on the unused-app settings on Android 11+;
    // App Info remains the universal fallback (the toggle lives there too).
    private fun openAutoRevokeSettings(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val intent = Intent(
                Intent.ACTION_AUTO_REVOKE_PERMISSIONS,
                Uri.parse("package:${activity.packageName}"),
            )
            if (startActivitySafely(intent)) return true
        }
        return openAppSettings()
    }

    // Returns whether the all-files / app-details screen actually opened.
    private fun openManageStorageSettings(): Boolean {
        val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION).apply {
                data = Uri.parse("package:${activity.packageName}")
            }
        } else {
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = Uri.parse("package:${activity.packageName}")
            }
        }
        if (startActivitySafely(intent)) return true
        return openAppSettings()
    }

    // Returns whether the battery-optimization list opened (else falls back to App Info).
    private fun openBatteryOptimizationSettings(): Boolean {
        // 23-Jul-2026 permission audit: the ONE-TAP system dialog first ("Allow app to always
        // run in background?" with Allow/Deny — needs REQUEST_IGNORE_BATTERY_OPTIMIZATIONS in
        // the manifest). The full optimization LIST (agent must find the app manually) and App
        // Info remain as fallbacks for OEMs that block the dialog. Skip the dialog when the
        // exemption is already granted — Android rejects a redundant request there, and the
        // list screen lets the agent VERIFY the current state instead.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val power = activity.getSystemService(Context.POWER_SERVICE) as? PowerManager
            val alreadyIgnored =
                power?.isIgnoringBatteryOptimizations(activity.packageName) == true
            if (!alreadyIgnored) {
                val direct = Intent(
                    Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                    Uri.parse("package:${activity.packageName}"),
                )
                if (startActivitySafely(direct)) return true
            }
        }
        if (startActivitySafely(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))) return true
        return openAppSettings()
    }

    // Per-OEM "auto-start / background-launch" manager activities, most-specific first.
    // NO generic App Info fallback here — the caller (and Flutter) needs to know whether the
    // REAL autostart screen opened, so a silent miss (HyperOS renamed the activity, package
    // hidden on Android 11+ without <queries>) surfaces manual steps instead of a false "done".
    // Verified families: Xiaomi/Redmi/Poco (MIUI/HyperOS), Oppo/Realme (ColorOS), Vivo/iQOO
    // (Funtouch/OriginOS), Honor (MagicOS). Samsung/OnePlus have no stable autostart manager
    // (battery-unrestricted only) → empty list → no button shown for them.
    private fun oemAutostartComponents(): List<ComponentName> {
        val lower = manufacturerName().lowercase(Locale.US)
        return when {
            lower.contains("xiaomi") || lower.contains("redmi") || lower.contains("poco") -> listOf(
                ComponentName("com.miui.securitycenter", "com.miui.permcenter.autostart.AutoStartManagementActivity"),
            )
            lower.contains("oppo") || lower.contains("realme") -> listOf(
                ComponentName("com.coloros.safecenter", "com.coloros.safecenter.startupapp.StartupAppListActivity"),
                ComponentName("com.coloros.safecenter", "com.coloros.safecenter.permission.startup.StartupAppListActivity"),
                ComponentName("com.oppo.safe", "com.oppo.safe.permission.startup.StartupAppListActivity"),
            )
            lower.contains("vivo") || lower.contains("iqoo") -> listOf(
                ComponentName("com.vivo.permissionmanager", "com.vivo.permissionmanager.activity.BgStartUpManagerActivity"),
                ComponentName("com.iqoo.secure", "com.iqoo.secure.ui.phoneoptimize.AddWhiteListActivity"),
                ComponentName("com.iqoo.secure", "com.iqoo.secure.ui.phoneoptimize.BgStartUpManager"),
            )
            lower.contains("honor") -> listOf(
                ComponentName("com.hihonor.systemmanager", "com.hihonor.systemmanager.startupapp.StartupAppControlActivity"),
            )
            else -> emptyList()
        }
    }

    // True only on OEMs where we have a real autostart deep link (drives oemAutostartRequired
    // so the prompt/button shows on exactly those devices — not Pixel/Nothing/Samsung).
    private fun isOemWithKnownAutostart(): Boolean = oemAutostartComponents().isNotEmpty()

    // Returns whether an OEM autostart screen actually opened (false → caller shows manual steps).
    private fun openOemAutostartSettings(): Boolean {
        for (cn in oemAutostartComponents()) {
            if (startActivitySafely(Intent().setComponent(cn))) return true
        }
        return false
    }

    // Guaranteed-resolvable App Info screen — the explicit last-resort the UI offers when a
    // deep link misses. Returns whether it opened.
    private fun openAppSettings(): Boolean {
        return startActivitySafely(
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = Uri.parse("package:${activity.packageName}")
            },
        )
    }

    private fun startActivitySafely(intent: Intent): Boolean {
        return try {
            activity.startActivity(intent)
            true
        } catch (_: ActivityNotFoundException) {
            false
        } catch (_: SecurityException) {
            false
        }
    }

    private fun isIgnoringBatteryOptimizations(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        val powerManager = activity.getSystemService(Context.POWER_SERVICE) as? PowerManager
        return powerManager?.isIgnoringBatteryOptimizations(activity.packageName) == true
    }

    private fun manufacturerName(): String {
        val name = Build.MANUFACTURER.trim()
        return if (name.isEmpty()) "Android" else name
    }

    private fun batteryLevelPercent(): Int? {
        val intent = activity.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            ?: return null
        val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
        if (level < 0 || scale <= 0) return null
        return ((level * 100f) / scale).toInt().coerceIn(0, 100)
    }

    private fun recordingSearchRoots(): List<String> {
        val roots = OemRecordingPaths.pathStringsFor(manufacturerName()).toMutableList()
        // A user-picked folder (the manual override for phones the OEM table doesn't cover) is
        // scanned FIRST + de-duped, so ANY phone can be made to work without a code change.
        userRecordingFolder()?.let { if (!roots.contains(it)) roots.add(0, it) }
        return roots
    }

    private fun recordingTimeOnlyTrustedRoots(): List<String> {
        val roots = OemRecordingPaths.timeOnlyTrustedPathStringsFor(manufacturerName()).toMutableList()
        userRecordingFolder()?.let { if (!roots.contains(it)) roots.add(0, it) }
        return roots
    }

    // ── User-selectable recording folder (works on ANY phone) ────────────────────────────────
    // Stored NATIVELY so recordingSearchRoots() can include it with no Dart round-trip. We already
    // hold all-files access, so a plain File path + the existing FilesystemScanner / upload path
    // work as-is — no SAF / content-URI rewrite needed.
    private fun callLogPrefs() =
        activity.getSharedPreferences("anvatrix_call_log", Context.MODE_PRIVATE)

    private fun userRecordingFolder(): String? {
        val p = callLogPrefs().getString("recording_folder", null)?.trim()
        return if (p.isNullOrEmpty()) null else p
    }

    private fun setRecordingFolder(path: String?): Boolean {
        val clean = path?.trim()
        callLogPrefs().edit().apply {
            if (clean.isNullOrEmpty()) remove("recording_folder") else putString("recording_folder", clean)
        }.apply()
        return true
    }

    private fun clearRecordingFolder(): Boolean {
        val legacyCleared = callLogPrefs().edit().remove("recording_folder").commit()
        val safCleared = SafRecordingFolder.clear(activity)
        return legacyCleared && safCleared
    }

    private fun isAudioName(name: String): Boolean {
        val n = name.lowercase(Locale.US)
        return n.endsWith(".amr") || n.endsWith(".m4a") || n.endsWith(".wav") ||
            n.endsWith(".mp3") || n.endsWith(".3gp") || n.endsWith(".aac") || n.endsWith(".ogg")
    }

    // Sub-folders of [rawPath] (default: internal-storage root) for the in-app folder browser,
    // with a cheap "has audio" hint so the agent can spot their call-recordings folder. Never
    // throws — an unreadable path returns an empty list.
    private fun listRecordingFolders(rawPath: String?): Map<String, Any?> {
        val base = if (rawPath.isNullOrBlank()) "/storage/emulated/0" else rawPath.trim()
        val dir = File(base)
        if (!dir.exists() || !dir.isDirectory) {
            return mapOf("path" to base, "parent" to dir.parent, "folders" to emptyList<Any?>())
        }
        val folders = try {
            (dir.listFiles { f -> f.isDirectory && !f.name.startsWith(".") } ?: emptyArray())
                .sortedBy { it.name.lowercase(Locale.US) }
                .take(400)
                .map { f ->
                    val hasAudio = try {
                        (f.list { _, name -> isAudioName(name) }?.isNotEmpty()) ?: false
                    } catch (_: Exception) {
                        false
                    }
                    mapOf("name" to f.name, "path" to f.absolutePath, "hasAudio" to hasAudio)
                }
        } catch (_: SecurityException) {
            emptyList<Map<String, Any?>>()
        }
        return mapOf("path" to dir.absolutePath, "parent" to dir.parent, "folders" to folders)
    }

    // Media-read permission alone enables the MediaStore scan path (READ_MEDIA_AUDIO on 13+,
    // READ_EXTERNAL_STORAGE on ≤12; install-time granted on <23). This is the UNIVERSAL, Play-safe
    // path — it does NOT need the special "All files access" grant.
    private fun hasMediaReadPermission(): Boolean {
        // Android 10 raw DATA paths are scoped, but MediaStore content URIs remain readable and are
        // carried to the native uploader, so Q does not need all-files access.
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            hasPermission(Manifest.permission.READ_MEDIA_AUDIO)
        } else {
            hasPermission(Manifest.permission.READ_EXTERNAL_STORAGE)
        }
    }

    // The raw-file walk is the OPTIONAL power path (reaches folders MediaStore doesn't index); it
    // needs broad storage access: All-files access on 11+, legacy read on ≤10.
    private fun canRawScan(): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Environment.isExternalStorageManager()
        } else if (Build.VERSION.SDK_INT == Build.VERSION_CODES.Q) {
            false
        } else {
            hasMediaReadPermission()
        }

    // Scanning is possible via EITHER path, so MANAGE_EXTERNAL_STORAGE ("All files access") is no
    // longer required — the media-read permission is enough for the common case.
    private fun canScanRecordings(): Boolean =
        hasMediaReadPermission() || canRawScan() || SafRecordingFolder.selection(activity) != null

    private fun longValue(value: Any?): Long = when (value) {
        is Long -> value
        is Int -> value.toLong()
        is Number -> value.toLong()
        else -> 0L
    }

    private fun applyCallTiming(rows: MutableList<MutableMap<String, Any?>>) {
        if (rows.isEmpty()) return
        val nowMs = System.currentTimeMillis()
        val inputs = rows.mapIndexed { index, row ->
            CallTimingReconciler.CallInput(
                key = index.toString(),
                dateMs = longValue(row["dateMs"]),
                durationSeconds = longValue(row["durationSeconds"]),
                type = row["type"] as? String ?: "unknown",
            )
        }
        val timings = CallTimingReconciler.reconcile(
            inputs,
            CallTimelineStore.intervals(activity, nowMs),
        )
        for ((key, timing) in timings) {
            val index = key.toIntOrNull() ?: continue
            val row = rows.getOrNull(index) ?: continue
            row["durationSeconds"] = timing.durationSeconds
            row["startedAtMs"] = timing.startedAtMs
            row["endedAtMs"] = timing.endedAtMs
            timing.connectedAtMs?.let { row["connectedAtMs"] = it }
            row["timingSource"] = timing.source
        }
    }

    // Recording discovery + matching can be slow OR hang outright: the optional raw/SAF scan reads
    // per-file metadata via MediaMetadataRetriever, which is known to BLOCK indefinitely on a
    // malformed file and CANNOT be interrupted. Running it inline before the method-channel reply
    // once left the Call-logs page on "Checking call access…" forever. So the heavy part runs on a
    // dedicated daemon thread under a time budget, and is SINGLE-FLIGHT: while one scan is still
    // outstanding (possibly wedged in native code) we never launch another, so a stuck scan can never
    // pile up threads — at most ONE ever exists. The call list ALWAYS returns; recordings the budget
    // skipped are recovered by the background CallSyncWorker (and by a later read once any in-flight
    // scan settles). The worker reads only the immutable `calls` list + the scanner (never `rows`),
    // so a scan we stop waiting on can never race the reply we send.
    private fun attachRecordingMatches(rows: MutableList<MutableMap<String, Any?>>) {
        if (rows.isEmpty() || !canScanRecordings()) return
        // Match the whole connected-call batch at once. A missed/0-second row must never consume a
        // nearby connected call's only recording (the server refuses missed-call recordings anyway).
        val calls = rows.mapIndexedNotNull { index, row ->
            val type = row["type"] as? String ?: return@mapIndexedNotNull null
            val durationSeconds = longValue(row["durationSeconds"])
            if (!CallSyncPolicy.recordingEligible(type, durationSeconds)) return@mapIndexedNotNull null
            val number = row["number"] as? String ?: return@mapIndexedNotNull null
            val dateMs = longValue(row["dateMs"])
            FilesystemScanner.CallForMatching(
                key = index.toString(),
                number = number,
                startMs = dateMs,
                durationMs = durationSeconds * 1000L,
                startedAtMs = (row["startedAtMs"] as? Number)?.toLong(),
                endedAtMs = (row["endedAtMs"] as? Number)?.toLong(),
            )
        }
        if (calls.isEmpty()) return
        val nowMs = System.currentTimeMillis()
        if (recordingScanRunning.get()) {
            val started = recordingScanStartedAtMs.get()
            if (started > 0L && nowMs - started < RECORDING_SCAN_WATCHDOG_MS) return
        }
        val generation = recordingScanGeneration.incrementAndGet()
        recordingScanRunning.set(true)
        recordingScanStartedAtMs.set(nowMs)
        val future = recordingScanExecutor.submit(
            Callable {
                try {
                    discoverAndMatchRecordings(calls)
                } finally {
                    if (recordingScanGeneration.get() == generation) {
                        recordingScanRunning.set(false)
                    }
                }
            },
        )
        val matches = try {
            future.get(RECORDING_MATCH_BUDGET_MS, TimeUnit.MILLISECONDS)
        } catch (_: Exception) {
            // Timed out or failed. On timeout the scan keeps running on the daemon thread and
            // clears recordingScanRunning when it finally finishes (unless a watchdog steal
            // incremented the generation). A wedged MMR is recovered after RECORDING_SCAN_WATCHDOG_MS.
            null
        } ?: return
        for ((key, match) in matches) {
            val index = key.toIntOrNull() ?: continue
            val row = rows.getOrNull(index) ?: continue
            row["recording"] = match.first.toMap(match.second)
        }
    }

    // The heavy, possibly-blocking half of recording matching — run ONLY on the budgeted daemon
    // worker (see attachRecordingMatches). Reads only the passed-in [calls] and the scanner, so it
    // shares no mutable state with the caller.
    private fun discoverAndMatchRecordings(
        calls: List<FilesystemScanner.CallForMatching>,
    ): Map<String, Pair<FilesystemScanner.RecordingCandidate, Long>> {
        val recordings = FilesystemScanner.discover(
            activity,
            recordingSearchRoots(),
            sixMonthsAgoMillis(),
            useMediaStore = hasMediaReadPermission(),
            useRawScan = canRawScan(),
            timeOnlyTrustedRoots = recordingTimeOnlyTrustedRoots(),
            safTreeUri = SafRecordingFolder.selection(activity)?.uri,
        )
        if (recordings.isEmpty()) return emptyMap()
        return FilesystemScanner.matchAll(calls, recordings)
    }

    // This provider value feeds the DEDUPE HASH (via Dart DeviceCallLog.deviceCallId), so it does
    // not fold in DURATION. Preserve rejected/blocked/voicemail/unknown as exact dispositions;
    // externally answered calls remain connected inbound calls.
    private fun normalizeType(rawType: Int): String = CallSyncPolicy.androidCallType(rawType)

    private fun sixMonthsAgoMillis(): Long {
        return Calendar.getInstance().apply {
            add(Calendar.MONTH, -6)
        }.timeInMillis
    }

    companion object {
        private const val CHANNEL = "flutter_call_log_bridge"
        private const val REQUEST_CODE = 8101
        private const val RECORDING_FOLDER_REQUEST_CODE = 8102
        // Hard cap on the recording discovery+match a foreground call-list read will wait for, so a
        // slow or stuck MediaMetadataRetriever scan can never hang the Call-logs page. Recordings the
        // budget skipped are re-attempted on the next read and by the background sync worker.
        private const val RECORDING_MATCH_BUDGET_MS = 20_000L
        private const val RECORDING_SCAN_WATCHDOG_MS = 90_000L
    }
}
