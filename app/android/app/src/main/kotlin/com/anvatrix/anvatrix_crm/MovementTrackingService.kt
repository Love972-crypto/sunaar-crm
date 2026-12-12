package com.anvatrix.anvatrix_crm

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.android.gms.location.Granularity
import com.google.android.gms.location.LocationAvailability
import com.google.android.gms.location.LocationCallback
import com.google.android.gms.location.LocationRequest
import com.google.android.gms.location.LocationResult
import com.google.android.gms.location.LocationServices
import com.google.android.gms.location.Priority
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit

/**
 * Foreground five-second movement collector.
 *
 * Every location is committed to the encrypted SQLite/WAL queue before upload is signalled. Location
 * callbacks capture their session + subscription generation, so late callbacks after stop/switch can
 * never cross session boundaries. Foreground upload signals are conflated to one in-flight task and
 * one pending signal; WorkManager remains the process-death/offline/final-drain fallback.
 */
class MovementTrackingService : Service() {
    private lateinit var locationManager: LocationManager
    private var locationCallback: LocationCallback? = null
    private val systemLocationListeners = LinkedHashMap<String, LocationListener>()
    private var locationModeReceiver: BroadcastReceiver? = null
    private var uploader: ScheduledExecutorService? = null
    private var controlExecutor: ScheduledExecutorService? = null
    private var uploadSignal = MovementConflatedSignal()
    private var wakeLock: PowerManager.WakeLock? = null
    private var wakeLockRenewAtMs = 0L
    private val lifecycleLock = Any()
    private val mainHandler = Handler(Looper.getMainLooper())
    private lateinit var queueExecutor: ExecutorService

    @Volatile private var sessionId: String = ""
    @Volatile private var intervalMs: Long = MovementUploadPolicy.DEFAULT_INTERVAL_MS
    private var batchMax: Int = MovementUploadPolicy.MAX_BATCH
    private var started = false
    private var subscriptionGeneration = 0L
    private var commandGeneration = 0L
    private var destroyed = false
    @Volatile private var foregroundReady = false
    @Volatile private var coordinatorSessionId: String = ""
    @Volatile private var nextUploadAllowedAtMs = 0L
    @Volatile private var transientFailureCount = 0
    private var lastFixElapsedMs = 0L
    private var subscriptionStartedElapsedMs = 0L
    private var nextResubscribeAllowedAtMs = 0L
    private var resubscribeAttempt = 0
    private var healthRunnable: Runnable? = null

    private val iso = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US).apply {
        timeZone = TimeZone.getTimeZone("UTC")
    }

    override fun onCreate() {
        super.onCreate()
        // A startForegroundService launch has a short platform deadline. Show a provisional tracking
        // notification before opening SQLite, touching the legacy preference file, or doing crypto.
        foregroundReady = startForegroundSafely(PROVISIONAL_PURPOSE, starting = true)
        locationManager = getSystemService(Context.LOCATION_SERVICE) as LocationManager
        registerLocationModeReceiver()
        queueExecutor = Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "movement-queue").apply { isDaemon = false }
        }
        submitQueue { MovementUploadWorker.enqueueAllPending(this) }
    }

    private fun registerLocationModeReceiver() {
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent?.action != LocationManager.MODE_CHANGED_ACTION &&
                    intent?.action != LocationManager.PROVIDERS_CHANGED_ACTION
                ) return
                val enabled = deviceLocationEnabled()
                runtimeLocationAvailable = enabled
                val expected = synchronized(lifecycleLock) { sessionId }
                if (expected.isNotEmpty()) {
                    if (enabled) synchronized(lifecycleLock) { nextResubscribeAllowedAtMs = 0L }
                    nudgeHealthWatchdog(expected)
                }
            }
        }
        val filter = IntentFilter().apply {
            addAction(LocationManager.MODE_CHANGED_ACTION)
            addAction(LocationManager.PROVIDERS_CHANGED_ACTION)
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                @Suppress("DEPRECATION")
                registerReceiver(receiver, filter)
            }
            locationModeReceiver = receiver
        } catch (error: Exception) {
            Log.w(TAG, "could not register movement provider-change receiver", error)
        }
    }

    private fun unregisterLocationModeReceiver() {
        val receiver = locationModeReceiver ?: return
        locationModeReceiver = null
        try { unregisterReceiver(receiver) } catch (_: Exception) {}
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) return handleStopAsync(intent, startId)
        if (intent?.action == ACTION_RECOVER) return handleRecoveryAsync(intent, startId)
        val explicitSessionId = intent?.getStringExtra(EXTRA_SESSION_ID)?.trim().orEmpty()
        if (!foregroundReady) {
            if (explicitSessionId.isNotEmpty()) {
                clearStaticSession(explicitSessionId)
                MovementStartHandshake.resolve(
                    explicitSessionId,
                    "start_failed",
                    "Android could not start the tracking notification.",
                )
            }
            finishIdleCommand(startId, nextCommandGeneration())
            return START_NOT_STICKY
        }

        if (explicitSessionId.isNotEmpty()) {
            val config = configFromIntent(intent!!, explicitSessionId)
            if (config == null) {
                MovementStartHandshake.resolve(
                    explicitSessionId,
                    "start_failed",
                    "A movement session, token, and API address are required.",
                )
                if (synchronized(lifecycleLock) { sessionId.isEmpty() }) {
                    finishIdleCommand(startId, nextCommandGeneration())
                }
                return START_NOT_STICKY
            }
            scheduleStart(config, startId, nextCommandGeneration())
            return START_STICKY
        }

        if (intent == null) {
            val command = nextCommandGeneration()
            if (!submitQueue {
                    // START_STICKY restores only a config still marked active and unpaused in SQLite.
                    val config = MovementPointStore.readActiveConfig(this)
                    if (config == null) {
                        mainHandler.post { finishIdleCommand(startId, command) }
                    } else {
                        prepareStartOffMain(config, startId, command)
                    }
                }
            ) {
                finishIdleCommand(startId, command)
                return START_NOT_STICKY
            }
            return START_STICKY
        }

        finishIdleCommand(startId, nextCommandGeneration())
        return START_NOT_STICKY
    }

    /** Reboot/package recovery is allowed only after the receiver verified background readiness. */
    private fun handleRecoveryAsync(intent: Intent, startId: Int): Int {
        val expected = intent.getStringExtra(EXTRA_EXPECTED_SESSION_ID)?.trim().orEmpty()
        val command = nextCommandGeneration()
        if (expected.isEmpty()) {
            finishIdleCommand(startId, command)
            return START_NOT_STICKY
        }
        if (!submitQueue {
                val persistedId = MovementPointStore.activeSessionId(this)
                val config = if (persistedId == expected) {
                    MovementPointStore.readConfig(this, expected)
                } else {
                    null
                }
                if (config == null || !config.active || config.uploadPaused) {
                    mainHandler.post {
                        clearStaticSession(expected)
                        finishIdleCommand(startId, command)
                    }
                } else {
                    prepareStartOffMain(config, startId, command)
                }
            }
        ) {
            clearStaticSession(expected)
            finishIdleCommand(startId, command)
            return START_NOT_STICKY
        }
        return START_STICKY
    }

    private fun scheduleStart(
        config: MovementPointStore.SessionConfig,
        startId: Int,
        command: Long,
    ) {
        if (!submitQueue { prepareStartOffMain(config, startId, command) }) {
            clearStaticSession(config.sessionId)
            MovementStartHandshake.resolve(
                config.sessionId,
                "start_failed",
                "Android could not start the secure tracking queue.",
            )
            finishIdleCommand(startId, command)
        }
    }

    /** SQLite open, legacy migration, Keystore operations, and activation never run on main. */
    private fun prepareStartOffMain(
        config: MovementPointStore.SessionConfig,
        startId: Int,
        command: Long,
    ) {
        if (!commandIsCurrent(command)) return
        val normalizedInterval = MovementUploadPolicy.normalizedInterval(config.intervalMs)
        val activeConfig = config.copy(
            intervalMs = normalizedInterval,
            batchMax = config.batchMax.coerceIn(1, MovementUploadPolicy.MAX_BATCH),
            active = true,
            uploadPaused = false,
            pauseReason = null,
        )
        val previousSession = synchronized(lifecycleLock) { sessionId }
        if (!MovementPointStore.activate(this, activeConfig)) {
            mainHandler.post {
                if (!commandIsCurrent(command)) return@post
                clearStaticSession(config.sessionId)
                MovementStartHandshake.resolve(
                    config.sessionId,
                    "start_failed",
                    "Android could not securely persist the movement session.",
                )
                finishIdleCommand(startId, command)
            }
            return
        }
        if (!commandIsCurrent(command)) return

        if (previousSession.isNotEmpty() && previousSession != config.sessionId) {
            schedulePendingDrainOffMain(previousSession)
        }
        mainHandler.post {
            completeStartOnMain(activeConfig, startId, command)
        }
    }

    /** Provider subscription stays on main; success is acknowledged only after requestUpdates returns. */
    private fun completeStartOnMain(
        config: MovementPointStore.SessionConfig,
        startId: Int,
        command: Long,
    ) {
        if (!commandIsCurrent(command)) return
        val previousSession: String
        val previousInterval: Long
        val wasStarted: Boolean
        synchronized(lifecycleLock) {
            previousSession = sessionId
            previousInterval = intervalMs
            wasStarted = started
        }
        if (previousSession.isNotEmpty() && previousSession != config.sessionId) {
            resetCollectorForSessionSwitchOnMain(previousSession)
        }
        synchronized(lifecycleLock) {
            sessionId = config.sessionId
            intervalMs = config.intervalMs
            batchMax = config.batchMax
            activeSessionId = config.sessionId
        }

        if (!startForegroundSafely(config.purpose, starting = false)) {
            MovementStartHandshake.resolve(
                config.sessionId,
                "start_failed",
                "Android could not update the tracking notification.",
            )
            detachCollectorOnMain(config.sessionId, preserveQueue = true, markInactive = true)
            return
        }

        val cadenceChanged = wasStarted && previousSession == config.sessionId &&
            previousInterval != config.intervalMs
        if (!wasStarted || previousSession != config.sessionId || cadenceChanged) {
            stopLocationUpdates()
            synchronized(lifecycleLock) { started = false }
            ensureWakeLock()
            if (uploader == null || coordinatorSessionId != config.sessionId) {
                startUploadCoordinator(config.sessionId)
            }
            startHealthWatchdog(config.sessionId)
            completeProviderStart(config.sessionId, requestUpdates(config.sessionId))
        } else {
            // Healthy same-session reconnect: the provider is already subscribed.
            ensureWakeLock()
            if (uploader == null || coordinatorSessionId != config.sessionId) {
                startUploadCoordinator(config.sessionId)
            }
            signalControlHeartbeat(config.sessionId)
        }
    }

    private fun completeProviderStart(expectedSessionId: String, provider: ProviderStart) {
        when (provider) {
            ProviderStart.Starting -> Unit // Fused provider resolves the start handshake asynchronously.
            ProviderStart.Ready -> {
                synchronized(lifecycleLock) { started = true }
                publishRuntime(expectedSessionId, subscribed = true)
                signalControlHeartbeat(expectedSessionId)
            }
            ProviderStart.LocationDisabled -> {
                publishRuntime(expectedSessionId, subscribed = false)
                MovementStartHandshake.resolve(
                    expectedSessionId,
                    "location_disabled",
                    "Turn on device location. This trip will resume tracking automatically.",
                )
                nudgeHealthWatchdog(expectedSessionId)
            }
            ProviderStart.PermissionDenied -> {
                publishRuntime(expectedSessionId, subscribed = false)
                MovementStartHandshake.resolve(
                    expectedSessionId,
                    "permission_denied",
                    "Allow precise location, then open Anvatrix to resume this trip.",
                )
                if (!submitQueue {
                        MovementPointStore.haltCollection(
                            this,
                            expectedSessionId,
                            "foreground_location_denied",
                        )
                        notifyPaused(this, "foreground_location_denied")
                        requestDetachCollector(
                            expectedSessionId,
                            preserveQueue = true,
                            markInactive = false,
                        )
                    }
                ) {
                    detachCollectorOnMain(
                        expectedSessionId,
                        preserveQueue = true,
                        markInactive = true,
                    )
                }
            }
            is ProviderStart.Failed -> {
                publishRuntime(expectedSessionId, subscribed = false)
                MovementStartHandshake.resolve(
                    expectedSessionId,
                    "start_failed",
                    provider.message,
                )
                nudgeHealthWatchdog(expectedSessionId)
            }
        }
    }

    private fun nextCommandGeneration(): Long = synchronized(lifecycleLock) {
        commandGeneration += 1L
        commandGeneration
    }

    private fun commandIsCurrent(command: Long): Boolean = synchronized(lifecycleLock) {
        !destroyed && commandGeneration == command
    }

    private fun submitQueue(block: () -> Unit): Boolean = try {
        if (!::queueExecutor.isInitialized || queueExecutor.isShutdown) return false
        queueExecutor.execute(block)
        true
    } catch (e: Exception) {
        Log.w(TAG, "movement queue executor rejected work", e)
        false
    }

    private fun finishIdleCommand(startId: Int, command: Long) {
        if (!commandIsCurrent(command)) return
        val idle = synchronized(lifecycleLock) { sessionId.isEmpty() }
        if (idle) {
            stopForegroundCompat()
            stopSelf(startId)
        }
    }

    private fun configFromIntent(
        intent: Intent,
        incomingSessionId: String,
    ): MovementPointStore.SessionConfig? {
        val incomingBaseUrl = intent.getStringExtra(EXTRA_BASE_URL)?.trim()?.trimEnd('/').orEmpty()
        val incomingToken = intent.getStringExtra(EXTRA_TOKEN).orEmpty()
        if (incomingBaseUrl.isEmpty() || incomingToken.isEmpty()) return null
        return MovementPointStore.SessionConfig(
            sessionId = incomingSessionId,
            baseUrl = incomingBaseUrl,
            token = incomingToken,
            intervalMs = MovementUploadPolicy.normalizedInterval(
                intent.getLongExtra(EXTRA_INTERVAL_MS, MovementUploadPolicy.DEFAULT_INTERVAL_MS),
            ),
            batchMax = intent.getIntExtra(EXTRA_BATCH_MAX, MovementUploadPolicy.MAX_BATCH)
                .coerceIn(1, MovementUploadPolicy.MAX_BATCH),
            purpose = intent.getStringExtra(EXTRA_PURPOSE) ?: "Field movement",
            active = true,
        )
    }

    private fun handleStopAsync(intent: Intent, startId: Int): Int {
        val expected = intent.getStringExtra(EXTRA_EXPECTED_SESSION_ID)?.trim().orEmpty()
        val current = synchronized(lifecycleLock) { sessionId }
        if (expected.isEmpty()) {
            Log.w(TAG, "ignored stop for non-matching movement session")
            if (current.isEmpty()) finishIdleCommand(startId, nextCommandGeneration())
            return START_NOT_STICKY
        }

        if (current.isNotEmpty()) {
            if (current != expected) {
                // The static owner changes as soon as startForegroundService is requested, while
                // secure activation is asynchronous. Let the queue resolve that pending owner.
                if (activeSessionId != expected) {
                    Log.w(TAG, "ignored stop for non-matching movement session")
                    return START_NOT_STICKY
                }
            }
        }

        val command = nextCommandGeneration()
        if (current.isNotEmpty()) {
            if (current == expected) {
                beginStopOnMain(expected, startId, command)
                return START_NOT_STICKY
            }
        }

        // A stop can recreate the service after process death. Read the persisted owner off main.
        if (!submitQueue {
                val persisted = MovementPointStore.activeSessionId(this)
                mainHandler.post {
                    if (!commandIsCurrent(command)) return@post
                    if (persisted == expected) {
                        beginStopOnMain(expected, startId, command)
                    } else {
                        Log.w(TAG, "ignored stop for non-matching persisted movement session")
                        clearStaticSession(expected)
                        finishIdleCommand(startId, command)
                    }
                }
            }
        ) {
            finishIdleCommand(startId, command)
        }
        return START_NOT_STICKY
    }

    private fun beginStopOnMain(expected: String, startId: Int, command: Long) {
        if (!commandIsCurrent(command)) return
        stopHealthWatchdog()
        stopLocationUpdates()
        synchronized(lifecycleLock) {
            sessionId = ""
            started = false
            if (activeSessionId == expected) activeSessionId = null
        }
        clearRuntime(expected)
        releaseWakeLock()
        stopUploadCoordinator()

        if (!submitQueue {
                MovementPointStore.markInactive(this, expected)
                val finalExecutor = Executors.newSingleThreadExecutor { runnable ->
                    Thread(runnable, "movement-final-drain").apply { isDaemon = false }
                }
                try {
                    finalExecutor.execute {
                        try {
                            flushFinal(expected)
                            schedulePendingDrainOffMain(expected)
                        } finally {
                            mainHandler.post {
                                if (commandIsCurrent(command) &&
                                    synchronized(lifecycleLock) { sessionId.isEmpty() }
                                ) {
                                    stopForegroundCompat()
                                    stopSelf(startId)
                                }
                            }
                            finalExecutor.shutdown()
                        }
                    }
                } catch (e: Exception) {
                    Log.w(TAG, "could not start movement final drain", e)
                    schedulePendingDrainOffMain(expected)
                    finalExecutor.shutdownNow()
                    mainHandler.post { finishIdleCommand(startId, command) }
                }
            }
        ) {
            finishIdleCommand(startId, command)
        }
    }

    /**
     * Subscribes to the fused provider. Unlike the previous raw-GPS-only listener, this combines the
     * best currently available GNSS, Wi-Fi, and cellular evidence and keeps the request registered
     * through ordinary screen lock. Provider unavailability is a recoverable state: the durable
     * session and foreground service remain active and the health watchdog retries automatically.
     */
    private fun requestUpdates(expectedSessionId: String): ProviderStart {
        if (!MovementReadiness.snapshot(this).foregroundLocationGranted) {
            return ProviderStart.PermissionDenied
        }
        locationManager = getSystemService(Context.LOCATION_SERVICE) as LocationManager
        if (!deviceLocationEnabled()) return ProviderStart.LocationDisabled
        if (GoogleApiAvailability.getInstance().isGooglePlayServicesAvailable(this) !=
            ConnectionResult.SUCCESS
        ) {
            return requestSystemLocationUpdates(expectedSessionId)
        }

        val generation = synchronized(lifecycleLock) {
            subscriptionGeneration += 1L
            subscriptionGeneration
        }
        val callback = object : LocationCallback() {
            override fun onLocationResult(result: LocationResult) {
                // Batches are oldest-first in normal Play-services delivery, but explicitly sorting
                // makes queue order deterministic across OEM implementations.
                result.locations
                    .sortedWith(compareBy<Location>({ it.elapsedRealtimeNanos }, { it.time }))
                    .forEach { handleLocation(expectedSessionId, generation, it) }
            }

            override fun onLocationAvailability(availability: LocationAvailability) {
                if (!locationSubscriptionIsCurrent(expectedSessionId, generation)) return
                runtimeLocationAvailable = availability.isLocationAvailable
                if (availability.isLocationAvailable) {
                    nudgeHealthWatchdog(expectedSessionId)
                }
                // Never tear down or mark the trip inactive here. Fused location resumes the same
                // request when providers recover; the watchdog is the bounded fallback.
            }
        }
        val now = SystemClock.elapsedRealtime()
        synchronized(lifecycleLock) {
            locationCallback = callback
            started = false
            subscriptionStartedElapsedMs = now
        }
        publishRuntime(expectedSessionId, subscribed = false)

        val request = LocationRequest.Builder(Priority.PRIORITY_HIGH_ACCURACY, intervalMs)
            .setMinUpdateIntervalMillis(intervalMs)
            .setMaxUpdateAgeMillis(0L)
            .setMaxUpdateDelayMillis(intervalMs)
            .setGranularity(Granularity.GRANULARITY_FINE)
            .setWaitForAccurateLocation(false)
            .build()
        return try {
            LocationServices.getFusedLocationProviderClient(this)
                .requestLocationUpdates(request, callback, Looper.getMainLooper())
                .addOnSuccessListener {
                    val current = synchronized(lifecycleLock) {
                        val matches = locationCallback === callback &&
                            MovementUploadPolicy.callbackMatches(
                                sessionId,
                                subscriptionGeneration,
                                expectedSessionId,
                                generation,
                            ) && !destroyed
                        if (matches) started = true
                        matches
                    }
                    if (!current) {
                        LocationServices.getFusedLocationProviderClient(this)
                            .removeLocationUpdates(callback)
                        return@addOnSuccessListener
                    }
                    ensureWakeLock()
                    startHealthWatchdog(expectedSessionId)
                    publishRuntime(expectedSessionId, subscribed = true)
                    signalControlHeartbeat(expectedSessionId)
                }
                .addOnFailureListener { error ->
                    if (!clearLocationCallbackIfCurrent(callback, expectedSessionId, generation)) {
                        return@addOnFailureListener
                    }
                    publishRuntime(expectedSessionId, subscribed = false)
                    Log.w(TAG, "fused location subscription failed; using system providers", error)
                    completeProviderStart(
                        expectedSessionId,
                        requestSystemLocationUpdates(expectedSessionId),
                    )
                }
            ProviderStart.Starting
        } catch (e: SecurityException) {
            clearLocationCallbackIfCurrent(callback, expectedSessionId, generation)
            ProviderStart.PermissionDenied
        } catch (e: Exception) {
            clearLocationCallbackIfCurrent(callback, expectedSessionId, generation)
            Log.w(TAG, "fused location setup failed; using system providers", e)
            requestSystemLocationUpdates(expectedSessionId)
        }
    }

    /** Google-less/AOSP fallback: subscribe to both enabled system providers, never just raw GPS. */
    private fun requestSystemLocationUpdates(expectedSessionId: String): ProviderStart {
        locationManager = getSystemService(Context.LOCATION_SERVICE) as LocationManager
        val providers = listOf(LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER)
            .filter { provider ->
                try { locationManager.isProviderEnabled(provider) } catch (_: Exception) { false }
            }
        if (providers.isEmpty()) return ProviderStart.LocationDisabled
        val generation = synchronized(lifecycleLock) {
            subscriptionGeneration += 1L
            subscriptionGeneration
        }
        val registered = LinkedHashMap<String, LocationListener>()
        var permissionFailure = false
        for (provider in providers) {
            val listener = object : LocationListener {
                override fun onLocationChanged(location: Location) {
                    handleLocation(expectedSessionId, generation, location)
                }

                override fun onProviderDisabled(disabledProvider: String) {
                    if (!locationSubscriptionIsCurrent(expectedSessionId, generation)) return
                    runtimeLocationAvailable = false
                    nudgeHealthWatchdog(expectedSessionId)
                    // Keep every other provider registered and keep the session active. Android will
                    // resume this same listener if the disabled provider is enabled again.
                }

                override fun onProviderEnabled(enabledProvider: String) {
                    if (locationSubscriptionIsCurrent(expectedSessionId, generation)) {
                        nudgeHealthWatchdog(expectedSessionId)
                    }
                }
            }
            try {
                locationManager.requestLocationUpdates(
                    provider,
                    intervalMs,
                    0f,
                    listener,
                    Looper.getMainLooper(),
                )
                registered[provider] = listener
            } catch (_: SecurityException) {
                permissionFailure = true
            } catch (error: Exception) {
                Log.w(TAG, "system location provider $provider could not be registered", error)
            }
        }
        if (registered.isEmpty()) {
            return if (permissionFailure) {
                ProviderStart.PermissionDenied
            } else {
                ProviderStart.Failed("Android could not subscribe to device location.")
            }
        }
        synchronized(lifecycleLock) {
            systemLocationListeners.putAll(registered)
            started = true
            subscriptionStartedElapsedMs = SystemClock.elapsedRealtime()
        }
        ensureWakeLock()
        startHealthWatchdog(expectedSessionId)
        publishRuntime(expectedSessionId, subscribed = true)
        return ProviderStart.Ready
    }

    private fun handleLocation(expectedSessionId: String, generation: Long, loc: Location) {
        // First fence is on the callback thread. The second fence inside queueExecutor is mandatory:
        // stop/switch may invalidate the generation while this Runnable is waiting behind AES/SQLite.
        if (!locationCallbackIsCurrent(expectedSessionId, generation)) return
        ensureWakeLock()
        val snapshot = Location(loc)
        synchronized(lifecycleLock) {
            lastFixElapsedMs = SystemClock.elapsedRealtime()
            nextResubscribeAllowedAtMs = 0L
            resubscribeAttempt = 0
        }
        runtimeLastFixAtMs = snapshot.time.takeIf { it > 0L } ?: System.currentTimeMillis()
        runtimeLocationAvailable = true
        publishRuntime(expectedSessionId, subscribed = true)
        submitQueue {
            if (!locationCallbackIsCurrent(expectedSessionId, generation)) return@submitQueue
            val point = JSONObject().apply {
                put("recorded_at", iso.format(Date(snapshot.time)))
                put("lat", snapshot.latitude)
                put("lng", snapshot.longitude)
                if (snapshot.hasAccuracy()) put("accuracy_m", snapshot.accuracy.toDouble())
                if (snapshot.hasSpeed()) put("speed_kmh", snapshot.speed * 3.6)
                put(
                    "is_mock",
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        snapshot.isMock
                    } else {
                        @Suppress("DEPRECATION")
                        snapshot.isFromMockProvider
                    },
                )
            }

            val appended = appendPointDurably(expectedSessionId, point)
            if (!appended.appended) {
                // Explicit stop/session switch may invalidate the callback while
                // SQLite/Keystore work is in flight. That late callback is an
                // expected no-op, not a storage failure that should alarm the
                // employee or pause a now-ended trip.
                if (!locationCallbackIsCurrent(expectedSessionId, generation)) {
                    return@submitQueue
                }
                if (appended.failure == MovementPointStore.AppendFailure.HARD_LIMIT) {
                    notifyPaused(this, "local_storage_full")
                    // Report the exact degradation before tearing down the foreground runtime. This
                    // call has no coordinates and cannot delete the queue if the server is offline.
                    runControlHeartbeat(expectedSessionId)
                    requestDetachCollector(
                        expectedSessionId,
                        preserveQueue = true,
                        markInactive = false,
                    )
                    return@submitQueue
                }
                if (appended.failure == MovementPointStore.AppendFailure.SESSION_NOT_ACTIVE) {
                    requestDetachCollector(
                        expectedSessionId,
                        preserveQueue = true,
                        markInactive = false,
                    )
                    return@submitQueue
                }
                if (!MovementPointStore.isUploadPaused(this, expectedSessionId)) {
                    MovementPointStore.pauseSession(
                        this,
                        expectedSessionId,
                        "local_queue_write_failed",
                    )
                }
                notifyPaused(this, "local_queue_write_failed")
                requestDetachCollector(expectedSessionId, preserveQueue = true, markInactive = false)
                return@submitQueue
            }
            if (appended.hardLimitReached) {
                notifyPaused(this, "local_storage_full")
                runControlHeartbeat(expectedSessionId)
                MovementUploadWorker.enqueue(this, expectedSessionId, immediate = true)
                requestDetachCollector(
                    expectedSessionId,
                    preserveQueue = true,
                    markInactive = false,
                )
                return@submitQueue
            }
            if (appended.queueBecameNonEmpty) {
                MovementUploadWorker.enqueue(this, expectedSessionId, immediate = false)
            }
            if (appended.highWaterReached) {
                MovementUploadWorker.enqueue(this, expectedSessionId, immediate = true)
                signalControlHeartbeat(expectedSessionId)
            }
            signalForegroundUpload(expectedSessionId)
        }
    }

    /** A delivered OS fix is never silently discarded after a transient SQLite/Keystore failure. */
    private fun appendPointDurably(
        expectedSessionId: String,
        point: JSONObject,
    ): MovementPointStore.AppendResult {
        var result = MovementPointStore.AppendResult(false)
        for (attempt in 1..MovementUploadPolicy.LOCAL_APPEND_ATTEMPTS) {
            result = MovementPointStore.appendPoint(this, expectedSessionId, point)
            if (result.appended ||
                result.failure != MovementPointStore.AppendFailure.STORAGE_ERROR ||
                MovementPointStore.isUploadPaused(this, expectedSessionId)
            ) {
                return result
            }
            if (attempt < MovementUploadPolicy.LOCAL_APPEND_ATTEMPTS) {
                try {
                    Thread.sleep(MovementUploadPolicy.localAppendRetryDelayMs(attempt))
                } catch (_: InterruptedException) {
                    Thread.currentThread().interrupt()
                    return result
                }
            }
        }
        return result
    }

    private fun locationCallbackIsCurrent(expectedSessionId: String, generation: Long): Boolean =
        synchronized(lifecycleLock) {
            MovementUploadPolicy.callbackMatches(
                activeSessionId = sessionId,
                activeGeneration = subscriptionGeneration,
                callbackSessionId = expectedSessionId,
                callbackGeneration = generation,
            ) && started && !destroyed
        }

    private fun locationSubscriptionIsCurrent(expectedSessionId: String, generation: Long): Boolean =
        synchronized(lifecycleLock) {
            MovementUploadPolicy.callbackMatches(
                sessionId,
                subscriptionGeneration,
                expectedSessionId,
                generation,
            ) && !destroyed
        }

    private fun clearLocationCallbackIfCurrent(
        callback: LocationCallback,
        expectedSessionId: String,
        generation: Long,
    ): Boolean = synchronized(lifecycleLock) {
        if (locationCallback !== callback ||
            !MovementUploadPolicy.callbackMatches(
                sessionId,
                subscriptionGeneration,
                expectedSessionId,
                generation,
            )
        ) return@synchronized false
        locationCallback = null
        started = false
        subscriptionGeneration += 1L
        true
    }

    private fun deviceLocationEnabled(): Boolean = try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            locationManager.isLocationEnabled
        } else {
            @Suppress("DEPRECATION")
            (locationManager.isProviderEnabled(LocationManager.GPS_PROVIDER) ||
                locationManager.isProviderEnabled(LocationManager.NETWORK_PROVIDER))
        }
    } catch (_: Exception) {
        false
    }

    /** Initializes a fresh, session-bound conflated foreground upload actor. */
    private fun startUploadCoordinator(expectedSessionId: String) {
        stopUploadCoordinator()
        uploadSignal = MovementConflatedSignal()
        uploader = Executors.newSingleThreadScheduledExecutor()
        coordinatorSessionId = expectedSessionId
        nextUploadAllowedAtMs = 0L
        transientFailureCount = 0
        startControlHeartbeat(expectedSessionId)
        submitQueue {
            if (collectorOwns(expectedSessionId) &&
                !MovementPointStore.isUploadPaused(this, expectedSessionId) &&
                MovementPointStore.queuedCount(this, expectedSessionId) > 0L
            ) signalForegroundUpload(expectedSessionId)
        }
    }

    /** One PII-free control exchange per minute while this exact foreground collector is owned. */
    private fun startControlHeartbeat(expectedSessionId: String) {
        controlExecutor?.shutdownNow()
        controlExecutor = Executors.newSingleThreadScheduledExecutor { runnable ->
            Thread(runnable, "movement-control").apply { isDaemon = false }
        }.also { executor ->
            executor.scheduleWithFixedDelay(
                { runControlHeartbeat(expectedSessionId) },
                0L,
                MovementControlPolicy.HEARTBEAT_INTERVAL_MS,
                TimeUnit.MILLISECONDS,
            )
        }
    }

    private fun signalControlHeartbeat(expectedSessionId: String) {
        if (!collectorOwns(expectedSessionId)) return
        try {
            controlExecutor?.execute { runControlHeartbeat(expectedSessionId) }
        } catch (_: Exception) {}
    }

    private fun runControlHeartbeat(expectedSessionId: String) {
        if (!collectorOwns(expectedSessionId)) return
        val config = MovementPointStore.readConfig(this, expectedSessionId) ?: return
        val queue = MovementPointStore.queueStats(this, expectedSessionId)
        val readiness = MovementReadiness.snapshot(this)
        val runtimeMatches = runtimeSessionId == expectedSessionId
        val reportedSubscribed = runtimeMatches && runtimeSubscribed
        val reportedLocationAvailable = runtimeMatches && runtimeLocationAvailable
        val statusOverride = MovementControlPolicy.collectionStatusForPauseReason(
            MovementPointStore.pausedReason(this, expectedSessionId),
        )
        val result = MovementControlClient.post(
            context = this,
            config = config,
            queue = queue,
            readiness = readiness,
            subscribed = reportedSubscribed,
            locationAvailable = reportedLocationAvailable,
            statusOverride = statusOverride,
        )
        // Collection and upload are independent server health rows. Re-publish the persisted
        // upload outcome beside this heartbeat without allowing a healthy collector to overwrite it.
        MovementUploadHealthReporter.reportCurrent(this, config)
        // The request may have raced an employee stop or a replacement session. Never let its
        // response mutate whichever collector now owns the process.
        if (!collectorOwns(expectedSessionId)) return
        when (result) {
            is MovementControlClient.Result.Directive -> when (val decision = result.decision) {
                is MovementControlDecision.Continue -> {
                    if (!MovementPointStore.updateToken(
                            this,
                            expectedSessionId,
                            decision.replacementToken,
                        )
                    ) {
                        pauseForControlFailure(expectedSessionId, "control_token_store_failed")
                    } else if (MovementControlPolicy.confirmsCollectorStart(
                            reportedSubscribed,
                            decision,
                        )
                    ) {
                        // "Live" is truthful only after the exact server session acknowledges this
                        // collector, that request reported a ready provider, and the renewed exact-
                        // session token is durable. An earlier degraded acknowledgement cannot win.
                        MovementStartHandshake.resolve(expectedSessionId, "start_confirmed")
                    }
                }
                MovementControlDecision.StopAfterDrain -> {
                    MovementStartHandshake.resolve(
                        expectedSessionId,
                        "start_failed",
                        "This movement has already ended on the server.",
                    )
                    MovementPointStore.markInactive(this, expectedSessionId)
                    requestDetachCollector(
                        expectedSessionId,
                        preserveQueue = true,
                        markInactive = false,
                    )
                }
                MovementControlDecision.StopNow -> {
                    MovementStartHandshake.resolve(
                        expectedSessionId,
                        "start_failed",
                        "This movement was stopped on the server.",
                    )
                    pauseForControlFailure(expectedSessionId, "control_stop_now")
                }
                is MovementControlDecision.ProtocolError -> {
                    MovementStartHandshake.resolve(
                        expectedSessionId,
                        "start_failed",
                        "The movement server response could not be verified.",
                    )
                    pauseForControlFailure(expectedSessionId, decision.reason)
                }
            }
            is MovementControlClient.Result.Unauthorized -> {
                MovementStartHandshake.resolve(
                    expectedSessionId,
                    "start_failed",
                    "The server rejected this phone's movement credential.",
                )
                pauseForControlFailure(expectedSessionId, result.detail)
            }
            is MovementControlClient.Result.Permanent -> {
                MovementStartHandshake.resolve(
                    expectedSessionId,
                    "start_failed",
                    "The server could not acknowledge this movement collector.",
                )
                pauseForControlFailure(expectedSessionId, result.detail)
            }
            is MovementControlClient.Result.Transient -> Unit
        }
    }

    private fun pauseForControlFailure(expectedSessionId: String, reason: String) {
        if (!collectorOwns(expectedSessionId)) return
        MovementPointStore.pauseSession(this, expectedSessionId, reason)
        notifyPaused(this, reason)
        requestDetachCollector(expectedSessionId, preserveQueue = true, markInactive = false)
    }

    private fun signalForegroundUpload(expectedSessionId: String) {
        if (expectedSessionId != coordinatorSessionId) return
        val signal = uploadSignal
        if (!signal.signal()) return
        val executor = uploader
        if (executor == null) {
            signal.release()
            MovementUploadWorker.enqueue(this, expectedSessionId, immediate = true)
            return
        }
        try {
            executor.execute { runUploadCoordinator(expectedSessionId, signal) }
        } catch (_: Exception) {
            signal.release()
            MovementUploadWorker.enqueue(this, expectedSessionId, immediate = true)
        }
    }

    private fun runUploadCoordinator(expectedSessionId: String, signal: MovementConflatedSignal) {
        try {
            while (signal.takePending()) {
                if (!collectorOwns(expectedSessionId) ||
                    MovementPointStore.isUploadPaused(this, expectedSessionId)
                ) return
                val waitMs = (nextUploadAllowedAtMs - SystemClock.elapsedRealtime()).coerceAtLeast(0L)
                if (waitMs > 0L) Thread.sleep(waitMs)
                if (!collectorOwns(expectedSessionId)) return
                ensureWakeLock()

                val posted = uploadOne(expectedSessionId)
                if (posted == null) {
                    transientFailureCount = 0
                    nextUploadAllowedAtMs = 0L
                    continue
                }
                when (posted.outcome) {
                    MovementBatchUploader.Outcome.SUCCESS -> {
                        transientFailureCount = 0
                        nextUploadAllowedAtMs = SystemClock.elapsedRealtime() + intervalMs
                        if (MovementPointStore.queuedCount(this, expectedSessionId) > 0L) {
                            signal.signal()
                        }
                    }
                    MovementBatchUploader.Outcome.UNAUTHORIZED -> {
                        // A 401 may be an expired session-scoped upload token. Preserve every encrypted
                        // fix so an authorized same-session foreground reconciliation can remint the
                        // token and drain the exact queue without data loss.
                        MovementPointStore.pauseSession(
                            this,
                            expectedSessionId,
                            posted.detail ?: "upload_unauthorized",
                        )
                        notifyPaused(this, posted.detail)
                        requestDetachCollector(
                            expectedSessionId,
                            preserveQueue = true,
                            markInactive = false,
                        )
                        return
                    }
                    MovementBatchUploader.Outcome.TRANSIENT -> {
                        transientFailureCount += 1
                        val delay = maxOf(
                            MovementUploadPolicy.retryDelayMs(transientFailureCount),
                            posted.retryAfterMs ?: 0L,
                        )
                        nextUploadAllowedAtMs = SystemClock.elapsedRealtime() + delay
                        MovementUploadWorker.enqueue(this, expectedSessionId, immediate = true)
                        return
                    }
                    MovementBatchUploader.Outcome.PERMANENT -> {
                        MovementPointStore.pauseSession(
                            this,
                            expectedSessionId,
                            posted.detail ?: "permanent_upload_rejection",
                        )
                        notifyPaused(this, posted.detail)
                        requestDetachCollector(
                            expectedSessionId,
                            preserveQueue = true,
                            markInactive = false,
                        )
                        return
                    }
                }
            }
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
        } finally {
            if (signal.release() && collectorOwns(expectedSessionId)) {
                signalForegroundUpload(expectedSessionId)
            }
        }
    }

    /** Returns null for an empty queue; otherwise returns the validated HTTP outcome. */
    private fun uploadOne(expectedSessionId: String): MovementBatchUploader.PostResult? =
        MovementQueuedUploader.uploadOne(this, expectedSessionId)

    /** Stop path drains every currently available page, preserving failures for WorkManager. */
    private fun flushFinal(expectedSessionId: String) {
        while (true) {
            val posted = MovementQueuedUploader.uploadOne(this, expectedSessionId) ?: return
            when (posted.outcome) {
                MovementBatchUploader.Outcome.SUCCESS -> Unit
                MovementBatchUploader.Outcome.UNAUTHORIZED -> {
                    MovementPointStore.pauseSession(
                        this,
                        expectedSessionId,
                        posted.detail ?: "upload_unauthorized",
                    )
                    notifyPaused(this, posted.detail)
                    return
                }
                MovementBatchUploader.Outcome.TRANSIENT -> {
                    MovementUploadWorker.enqueue(this, expectedSessionId, immediate = true)
                    return
                }
                MovementBatchUploader.Outcome.PERMANENT -> {
                    MovementPointStore.pauseSession(
                        this,
                        expectedSessionId,
                        posted.detail ?: "permanent_upload_rejection",
                    )
                    notifyPaused(this, posted.detail)
                    return
                }
            }
        }
    }

    private fun collectorOwns(expectedSessionId: String): Boolean = synchronized(lifecycleLock) {
        sessionId == expectedSessionId && coordinatorSessionId == expectedSessionId && !destroyed
    }

    private fun requestDetachCollector(
        expectedSessionId: String,
        preserveQueue: Boolean,
        markInactive: Boolean,
    ) {
        mainHandler.post {
            detachCollectorOnMain(expectedSessionId, preserveQueue, markInactive)
        }
    }

    /** Invalidates callbacks on main, then performs all queue cleanup on queueExecutor. */
    private fun detachCollectorOnMain(
        expectedSessionId: String,
        preserveQueue: Boolean,
        markInactive: Boolean,
    ) {
        var command = 0L
        val owns = synchronized(lifecycleLock) {
            if (sessionId != expectedSessionId) return@synchronized false
            commandGeneration += 1L
            command = commandGeneration
            sessionId = ""
            started = false
            subscriptionGeneration += 1L
            if (activeSessionId == expectedSessionId) activeSessionId = null
            true
        }
        if (!owns) return
        clearRuntime(expectedSessionId)
        stopHealthWatchdog()
        stopLocationUpdates()
        stopUploadCoordinator()
        releaseWakeLock()
        if (!submitQueue {
                if (markInactive) MovementPointStore.markInactive(this, expectedSessionId)
                if (preserveQueue) schedulePendingDrainOffMain(expectedSessionId)
                mainHandler.post {
                    if (commandIsCurrent(command) &&
                        synchronized(lifecycleLock) { sessionId.isEmpty() }
                    ) {
                        stopForegroundCompat()
                        stopSelf()
                    }
                }
            }
        ) {
            if (commandIsCurrent(command)) {
                stopForegroundCompat()
                stopSelf()
            }
        }
    }

    private fun schedulePendingDrainOffMain(expectedSessionId: String) {
        val queued = MovementPointStore.queuedCount(this, expectedSessionId)
        if (queued > 0L) {
            if (!MovementPointStore.isUploadPaused(this, expectedSessionId)) {
                MovementUploadWorker.enqueue(this, expectedSessionId, immediate = true)
            }
        } else {
            MovementPointStore.clearIfDrainedAndInactive(this, expectedSessionId)
        }
    }

    private fun resetCollectorForSessionSwitchOnMain(previousSessionId: String) {
        stopHealthWatchdog()
        stopLocationUpdates()
        stopUploadCoordinator()
        synchronized(lifecycleLock) {
            sessionId = ""
            started = false
            if (activeSessionId == previousSessionId) activeSessionId = null
        }
        clearRuntime(previousSessionId)
        releaseWakeLock()
    }

    private fun stopLocationUpdates() {
        val snapshot = synchronized(lifecycleLock) {
            subscriptionGeneration += 1L
            val fused = locationCallback
            val system = systemLocationListeners.values.toList()
            locationCallback = null
            systemLocationListeners.clear()
            started = false
            subscriptionStartedElapsedMs = 0L
            Triple(fused, system, sessionId)
        }
        try {
            snapshot.first?.let {
                LocationServices.getFusedLocationProviderClient(this).removeLocationUpdates(it)
            }
        } catch (_: Exception) {}
        if (::locationManager.isInitialized) {
            snapshot.second.forEach { listener ->
                try { locationManager.removeUpdates(listener) } catch (_: Exception) {}
            }
        }
        if (snapshot.third.isNotEmpty()) {
            if (runtimeSessionId == snapshot.third) runtimeLocationAvailable = false
            publishRuntime(snapshot.third, subscribed = false)
        }
    }

    private fun startHealthWatchdog(expectedSessionId: String) {
        healthRunnable?.let(mainHandler::removeCallbacks)
        healthRunnable = null
        val runnable = object : Runnable {
            override fun run() {
                if (healthRunnable !== this) return
                runHealthCheck(expectedSessionId)
                if (healthRunnable === this) {
                    mainHandler.postDelayed(this, MovementUploadPolicy.HEALTH_CHECK_MS)
                }
            }
        }
        healthRunnable = runnable
        mainHandler.postDelayed(runnable, MovementUploadPolicy.HEALTH_CHECK_MS)
    }

    private fun stopHealthWatchdog() {
        healthRunnable?.let(mainHandler::removeCallbacks)
        healthRunnable = null
        synchronized(lifecycleLock) {
            nextResubscribeAllowedAtMs = 0L
            resubscribeAttempt = 0
            subscriptionStartedElapsedMs = 0L
            lastFixElapsedMs = 0L
        }
    }

    private fun nudgeHealthWatchdog(expectedSessionId: String) {
        mainHandler.post {
            if (synchronized(lifecycleLock) { sessionId != expectedSessionId || destroyed }) {
                return@post
            }
            val runnable = healthRunnable
            if (runnable == null) {
                startHealthWatchdog(expectedSessionId)
            } else {
                mainHandler.removeCallbacks(runnable)
                mainHandler.post(runnable)
            }
        }
    }

    private fun runHealthCheck(expectedSessionId: String) {
        val now = SystemClock.elapsedRealtime()
        val snapshot = synchronized(lifecycleLock) {
            if (sessionId != expectedSessionId || destroyed) return
            HealthSnapshot(
                subscribed = started,
                lastFixElapsedMs = lastFixElapsedMs,
                subscriptionStartedElapsedMs = subscriptionStartedElapsedMs,
                nextAllowedElapsedMs = nextResubscribeAllowedAtMs,
                intervalMs = intervalMs,
            )
        }
        ensureWakeLock()
        if (!MovementUploadPolicy.shouldResubscribe(
                sessionActive = true,
                subscribed = snapshot.subscribed,
                nowElapsedMs = now,
                lastFixElapsedMs = snapshot.lastFixElapsedMs,
                subscriptionStartedElapsedMs = snapshot.subscriptionStartedElapsedMs,
                nextAllowedElapsedMs = snapshot.nextAllowedElapsedMs,
                intervalMs = snapshot.intervalMs,
            )
        ) return

        val attempt = synchronized(lifecycleLock) {
            resubscribeAttempt += 1
            nextResubscribeAllowedAtMs = now +
                MovementUploadPolicy.resubscribeDelayMs(resubscribeAttempt)
            resubscribeAttempt
        }
        Log.i(TAG, "restarting stale movement location subscription (attempt $attempt)")
        stopLocationUpdates()
        if (synchronized(lifecycleLock) { sessionId != expectedSessionId || destroyed }) return
        completeProviderStart(expectedSessionId, requestUpdates(expectedSessionId))
    }

    private data class HealthSnapshot(
        val subscribed: Boolean,
        val lastFixElapsedMs: Long,
        val subscriptionStartedElapsedMs: Long,
        val nextAllowedElapsedMs: Long,
        val intervalMs: Long,
    )

    private fun stopUploadCoordinator() {
        coordinatorSessionId = ""
        controlExecutor?.shutdownNow()
        controlExecutor = null
        uploader?.shutdownNow()
        uploader = null
        nextUploadAllowedAtMs = 0L
        transientFailureCount = 0
        uploadSignal = MovementConflatedSignal()
    }

    private fun startForegroundSafely(purpose: String, starting: Boolean): Boolean = try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL,
                "Movement tracking",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "Shows while your field movement is being tracked"
                setShowBadge(false)
            }
            getSystemService(NotificationManager::class.java)?.createNotificationChannel(channel)
        }
        val open = packageManager.getLaunchIntentForPackage(packageName)
        val pendingIntent = PendingIntent.getActivity(
            this,
            0,
            open,
            PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    PendingIntent.FLAG_IMMUTABLE
                } else {
                    0
                }),
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val notification = builder
            .setContentTitle(if (starting) "Starting live tracking" else "Field movement in progress")
            .setContentText(purpose)
            .setSmallIcon(android.R.drawable.ic_menu_mylocation)
            .setOngoing(true)
            .setContentIntent(pendingIntent)
            .build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION,
                )
            } catch (e: Exception) {
                // Android 14+ requires a live location grant to start a location-type FGS. When a
                // stop/cleanup path recreates this service after the permission was revoked (and
                // the collector process already died), fall back to shortService — permissionless,
                // no manifest type needed, and its ~3-minute budget dwarfs stop cleanup. A degraded
                // START cannot silently track: requestUpdates re-checks the permission and fails
                // the session cleanly downstream.
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                    Log.w(TAG, "location-type startForeground failed; using shortService for cleanup", e)
                    startForeground(
                        NOTIFICATION_ID,
                        notification,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_SHORT_SERVICE,
                    )
                } else {
                    throw e
                }
            }
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        true
    } catch (e: Exception) {
        Log.w(TAG, "movement startForeground denied/failed", e)
        false
    }

    /** Renewable lease: active callbacks extend tracking beyond twelve hours; every stop releases it. */
    private fun ensureWakeLock() = synchronized(lifecycleLock) {
        val now = SystemClock.elapsedRealtime()
        if (wakeLock?.isHeld == true && now < wakeLockRenewAtMs) return@synchronized
        releaseWakeLockLocked()
        val powerManager = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = powerManager.newWakeLock(
            PowerManager.PARTIAL_WAKE_LOCK,
            "anvatrix:movement_tracking",
        ).apply {
            setReferenceCounted(false)
            acquire(WAKE_LOCK_LEASE_MS)
        }
        wakeLockRenewAtMs = now + WAKE_LOCK_RENEW_MS
    }

    private fun releaseWakeLock() = synchronized(lifecycleLock) { releaseWakeLockLocked() }

    private fun releaseWakeLockLocked() {
        try {
            wakeLock?.let { if (it.isHeld) it.release() }
        } catch (_: Exception) {}
        wakeLock = null
        wakeLockRenewAtMs = 0L
    }

    private fun stopForegroundCompat() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
    }

    // Fires ONLY when startForegroundSafely fell back to shortService (the location type has
    // no timeout). The ~3-minute budget expired mid-cleanup: persist what we can and stop NOW,
    // or the system kills the whole process with ForegroundServiceDidNotStopInTimeException.
    override fun onTimeout(startId: Int) {
        handleShortServiceTimeout()
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        handleShortServiceTimeout()
    }

    private fun handleShortServiceTimeout() {
        try {
            if (::queueExecutor.isInitialized && !queueExecutor.isShutdown) {
                submitQueue { MovementUploadWorker.enqueueAllPending(this) }
            } else {
                MovementUploadWorker.enqueueAllPending(this)
            }
        } catch (_: Exception) {}
        try {
            stopSelf()
        } catch (_: Exception) {}
    }

    override fun onDestroy() {
        val endingSessionId = synchronized(lifecycleLock) {
            destroyed = true
            commandGeneration += 1L
            started = false
            sessionId
        }
        if (endingSessionId.isNotEmpty()) clearRuntime(endingSessionId)
        unregisterLocationModeReceiver()
        stopHealthWatchdog()
        releaseWakeLock()
        stopLocationUpdates()
        stopUploadCoordinator()
        if (::queueExecutor.isInitialized && !queueExecutor.isShutdown) {
            try {
                queueExecutor.execute {
                    if (endingSessionId.isNotEmpty()) schedulePendingDrainOffMain(endingSessionId)
                    val persisted = MovementPointStore.activeSessionId(this)
                    if (persisted != endingSessionId && activeSessionId == endingSessionId) {
                        activeSessionId = null
                    }
                }
            } catch (e: Exception) {
                Log.w(TAG, "could not schedule movement destroy recovery", e)
            }
            queueExecutor.shutdown()
        }
        super.onDestroy()
    }

    private fun publishRuntime(expectedSessionId: String, subscribed: Boolean) {
        val owns = synchronized(lifecycleLock) { sessionId == expectedSessionId && !destroyed }
        if (!owns) return
        runtimeSessionId = expectedSessionId
        runtimeSubscribed = subscribed
    }

    private fun clearRuntime(expectedSessionId: String) {
        if (runtimeSessionId != expectedSessionId) return
        runtimeSessionId = ""
        runtimeSubscribed = false
        runtimeLocationAvailable = false
        runtimeLastFixAtMs = 0L
    }

    private sealed interface ProviderStart {
        data object Starting : ProviderStart
        data object Ready : ProviderStart
        data object LocationDisabled : ProviderStart
        data object PermissionDenied : ProviderStart
        data class Failed(val message: String) : ProviderStart
    }

    companion object {
        private const val TAG = "MovementTracker"
        private const val CHANNEL = "anvatrix_movement"
        private const val ERROR_CHANNEL = "anvatrix_movement_errors"
        private const val NOTIFICATION_ID = 4711
        private const val ERROR_NOTIFICATION_ID = 4712
        private const val RECOVERY_NOTIFICATION_ID = 4713
        private const val PROVISIONAL_PURPOSE = "Preparing secure location tracking…"
        private const val WAKE_LOCK_LEASE_MS = 30 * 60_000L
        private const val WAKE_LOCK_RENEW_MS = 15 * 60_000L
        const val ACTION_STOP = "com.anvatrix.anvatrix_crm.MOVEMENT_STOP"
        const val ACTION_RECOVER = "com.anvatrix.anvatrix_crm.MOVEMENT_RECOVER"
        const val EXTRA_SESSION_ID = "session_id"
        const val EXTRA_EXPECTED_SESSION_ID = "expected_session_id"
        const val EXTRA_BASE_URL = "base_url"
        const val EXTRA_TOKEN = "token"
        const val EXTRA_INTERVAL_MS = "interval_ms"
        const val EXTRA_BATCH_MAX = "batch_max"
        const val EXTRA_PURPOSE = "purpose"

        @Volatile private var activeSessionId: String? = null
        @Volatile private var runtimeSessionId: String = ""
        @Volatile private var runtimeSubscribed: Boolean = false
        @Volatile private var runtimeLocationAvailable: Boolean = false
        @Volatile private var runtimeLastFixAtMs: Long = 0L

        /** Read-only snapshot of whichever exact session currently owns native movement state. */
        fun activeStatus(context: Context): Map<String, Any?> {
            val appContext = context.applicationContext
            val persisted = MovementPointStore.activeSessionId(appContext)
            val runtime = runtimeSessionId.takeIf(String::isNotEmpty)
            val announced = activeSessionId?.takeIf(String::isNotEmpty)
            val known = listOfNotNull(persisted, runtime, announced).distinct()
            if (known.size > 1) {
                return mapOf(
                    "supported" to true,
                    "ok" to false,
                    "code" to "session_mismatch",
                    "session_id" to null,
                    "active_session_id" to persisted,
                    "collector_state" to "session_mismatch",
                    "action_required" to true,
                )
            }
            val owner = known.singleOrNull() ?: return mapOf(
                "supported" to true,
                "ok" to true,
                "code" to "collector_inactive",
                "session_id" to null,
                "active_session_id" to null,
                "active" to false,
                "subscribed" to false,
                "collector_state" to "inactive",
                "action_required" to false,
            )
            return status(appContext, owner)
        }

        /** Logout/account-switch boundary: resolve one owner, then issue the normal exact stop. */
        fun stopActive(context: Context): Map<String, Any?> {
            val appContext = context.applicationContext
            val persisted = MovementPointStore.activeSessionId(appContext)
            val runtime = runtimeSessionId.takeIf(String::isNotEmpty)
            val announced = activeSessionId?.takeIf(String::isNotEmpty)
            val known = listOfNotNull(persisted, runtime, announced).distinct()
            if (known.isEmpty()) {
                return mapOf(
                    "ok" to true,
                    "code" to "already_stopped",
                    "sessionId" to null,
                    "message" to null,
                )
            }
            if (known.size > 1) {
                return mapOf(
                    "ok" to false,
                    "code" to "session_mismatch",
                    "sessionId" to null,
                    "message" to "Native movement state has conflicting session owners.",
                )
            }
            val expected = known.single()
            return try {
                val code = stop(appContext, expected)
                mapOf(
                    "ok" to (code == "stop_requested" || code == "already_stopped"),
                    "code" to code,
                    "sessionId" to expected,
                    "message" to if (code == "session_mismatch") {
                        "Another movement session owns the active collector."
                    } else {
                        null
                    },
                )
            } catch (error: Exception) {
                mapOf(
                    "ok" to false,
                    "code" to "stop_failed",
                    "sessionId" to expected,
                    "message" to (error.message ?: "Android could not stop movement tracking."),
                )
            }
        }

        /** Read-only health snapshot for the employee app; never contains coordinates or tokens. */
        fun status(context: Context, requestedSessionId: String): Map<String, Any?> {
            val appContext = context.applicationContext
            val persistedActiveId = MovementPointStore.activeSessionId(appContext)
            val persistedActive = MovementPointStore.isSessionActive(appContext, requestedSessionId)
            val pauseReason = MovementPointStore.pausedReason(appContext, requestedSessionId)
            val queue = MovementPointStore.queueStats(appContext, requestedSessionId)
            val readiness = MovementReadiness.snapshot(appContext)
            val queueLevel = MovementQueueCapacityPolicy.levelForStored(
                queue.totalCount,
                queue.totalBytes,
            )
            val runtimeId = runtimeSessionId
            val mismatch = (persistedActiveId != null && persistedActiveId != requestedSessionId) ||
                (runtimeId.isNotEmpty() && runtimeId != requestedSessionId)
            val runtimeMatches = runtimeId == requestedSessionId
            val actionablePause = pauseReason != null &&
                pauseReason != MovementPointStore.COMPLETION_PENDING_REASON
            val collectorState = when {
                mismatch -> "session_mismatch"
                actionablePause -> "paused"
                persistedActive && runtimeMatches && runtimeSubscribed && runtimeLocationAvailable ->
                    "tracking"
                // A persisted active row with no in-process service runtime
                // cannot own a watchdog. Report a real recovery action instead
                // of leaving the UI in "recovering" forever after process loss.
                persistedActive && runtimeId.isEmpty() -> "inactive"
                persistedActive && runtimeMatches -> "recovering"
                else -> "inactive"
            }
            val code = when (collectorState) {
                "paused" -> if (pauseReason == "local_storage_full") {
                    "local_storage_full"
                } else {
                    "collector_paused"
                }
                "tracking" -> "collector_active"
                "recovering" -> "collector_recovering"
                "session_mismatch" -> "session_mismatch"
                else -> "collector_inactive"
            }
            return mapOf(
                "supported" to true,
                "ok" to !mismatch,
                "code" to code,
                "session_id" to requestedSessionId,
                "active_session_id" to persistedActiveId,
                "active" to persistedActive,
                "subscribed" to (runtimeMatches && runtimeSubscribed),
                "collector_state" to collectorState,
                "action_required" to (collectorState == "paused" ||
                    collectorState == "inactive" || collectorState == "session_mismatch"),
                "location_available" to (runtimeMatches && runtimeLocationAvailable),
                "last_fix_at" to runtimeLastFixAtMs.takeIf { runtimeMatches && it > 0L },
                "queue_count" to queue.sessionCount,
                "queue_bytes" to queue.sessionBytes,
                "total_queue_count" to queue.totalCount,
                "total_queue_bytes" to queue.totalBytes,
                "queue_high_water" to (queueLevel != MovementQueueCapacityPolicy.Level.NORMAL),
                "queue_hard_limit" to (queueLevel == MovementQueueCapacityPolicy.Level.HARD_LIMIT ||
                    pauseReason == "local_storage_full"),
                "battery_optimization_ignored" to readiness.batteryOptimizationIgnored,
                "battery_optimized" to !readiness.batteryOptimizationIgnored,
                "background_restricted" to readiness.backgroundRestricted,
                "battery_restricted" to readiness.batteryRestricted,
                "foreground_location_granted" to readiness.foregroundLocationGranted,
                "background_location_granted" to readiness.backgroundLocationGranted,
                "notification_permission_granted" to readiness.notificationGranted,
                "background_restart_supported" to readiness.backgroundRestartSupported,
                "provider_enabled" to readiness.providerEnabled,
                "permission_state" to readiness.permissionState,
                "provider_state" to readiness.providerState,
                "pause_reason" to pauseReason,
            )
        }

        fun start(
            context: Context,
            sessionId: String,
            baseUrl: String,
            token: String,
            intervalMs: Long,
            batchMax: Int,
            purpose: String,
        ) {
            val intent = Intent(context, MovementTrackingService::class.java).apply {
                putExtra(EXTRA_SESSION_ID, sessionId)
                putExtra(EXTRA_BASE_URL, baseUrl)
                putExtra(EXTRA_TOKEN, token)
                putExtra(EXTRA_INTERVAL_MS, MovementUploadPolicy.normalizedInterval(intervalMs))
                putExtra(EXTRA_BATCH_MAX, batchMax.coerceIn(1, MovementUploadPolicy.MAX_BATCH))
                putExtra(EXTRA_PURPOSE, purpose)
            }
            val previous = activeSessionId
            activeSessionId = sessionId
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (e: Exception) {
                if (activeSessionId == sessionId) activeSessionId = previous
                throw e
            }
        }

        /** Called only from trusted in-app recovery code after background-location readiness. */
        fun recoverPersisted(context: Context, expectedSessionId: String) {
            val expected = expectedSessionId.trim()
            require(expected.isNotEmpty()) { "movement session is required" }
            val previous = activeSessionId
            activeSessionId = expected
            val intent = Intent(context, MovementTrackingService::class.java).apply {
                action = ACTION_RECOVER
                putExtra(EXTRA_EXPECTED_SESSION_ID, expected)
            }
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (error: Exception) {
                if (activeSessionId == expected) activeSessionId = previous
                throw error
            }
        }

        fun stop(context: Context, expectedSessionId: String): String {
            val expected = expectedSessionId.trim()
            when (MovementControlPolicy.stopDecision(
                expectedSessionId = expected,
                announcedSessionId = activeSessionId,
                runtimeSessionId = runtimeSessionId,
            )) {
                MovementStopDecision.INVALID_SESSION -> return "invalid_session"
                MovementStopDecision.SESSION_MISMATCH -> return "session_mismatch"
                MovementStopDecision.REQUEST -> Unit
            }
            val intent = Intent(context, MovementTrackingService::class.java).apply {
                action = ACTION_STOP
                putExtra(EXTRA_EXPECTED_SESSION_ID, expected)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
            return "stop_requested"
        }

        /** User-visible permanent/degraded state; contains no coordinates or credentials. */
        fun notifyPaused(context: Context, detail: String?) {
            try {
                val appContext = context.applicationContext
                val manager = appContext.getSystemService(NotificationManager::class.java) ?: return
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    manager.createNotificationChannel(
                        NotificationChannel(
                            ERROR_CHANNEL,
                            "Movement tracking alerts",
                            NotificationManager.IMPORTANCE_DEFAULT,
                        ).apply {
                            description = "Movement tracking status and action required"
                            setShowBadge(false)
                        },
                    )
                }
                val open = appContext.packageManager.getLaunchIntentForPackage(appContext.packageName)
                val pendingIntent = PendingIntent.getActivity(
                    appContext,
                    ERROR_NOTIFICATION_ID,
                    open,
                    PendingIntent.FLAG_UPDATE_CURRENT or
                        (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                            PendingIntent.FLAG_IMMUTABLE
                        } else {
                            0
                        }),
                )
                val text = when {
                    detail == "local_storage_full" ->
                        "Encrypted trip storage is full. Saved points were kept; open Anvatrix to resume."
                    detail == "control_stop_now" || detail?.contains("session_not_active") == true ->
                        "This trip ended on the server. Open Anvatrix to review its tracking status."
                    detail?.contains("permission", ignoreCase = true) == true ->
                        "Precise location is not allowed. Open Anvatrix and allow it to resume tracking."
                    detail?.contains("encrypted", ignoreCase = true) == true ->
                        "Stored trip data could not be verified. Open Anvatrix to reconnect tracking."
                    detail?.contains("provider", ignoreCase = true) == true ||
                        detail?.contains("location", ignoreCase = true) == true ->
                        "Device location became unavailable. Open Anvatrix to reconnect tracking."
                    else -> "Live tracking paused. Open Anvatrix to reconnect this trip."
                }
                val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    Notification.Builder(appContext, ERROR_CHANNEL)
                } else {
                    @Suppress("DEPRECATION")
                    Notification.Builder(appContext)
                }
                manager.notify(
                    ERROR_NOTIFICATION_ID,
                    builder
                        .setContentTitle("Movement tracking needs attention")
                        .setContentText(text)
                        .setSmallIcon(android.R.drawable.ic_dialog_alert)
                        .setContentIntent(pendingIntent)
                        .setAutoCancel(true)
                        .build(),
                )
            } catch (e: Exception) {
                Log.w(TAG, "could not show movement tracking error notification", e)
            }
        }

        /** Reboot/update cannot truthfully restart location without a user-visible launch on all OSes. */
        fun notifyRecoveryRequired(context: Context, cause: String?) {
            try {
                val appContext = context.applicationContext
                val manager = appContext.getSystemService(NotificationManager::class.java) ?: return
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    manager.createNotificationChannel(
                        NotificationChannel(
                            ERROR_CHANNEL,
                            "Movement tracking alerts",
                            NotificationManager.IMPORTANCE_DEFAULT,
                        ).apply {
                            description = "Movement tracking status and action required"
                            setShowBadge(false)
                        },
                    )
                }
                val open = appContext.packageManager.getLaunchIntentForPackage(appContext.packageName)
                    ?: return
                val pendingIntent = PendingIntent.getActivity(
                    appContext,
                    RECOVERY_NOTIFICATION_ID,
                    open,
                    PendingIntent.FLAG_UPDATE_CURRENT or
                        (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                            PendingIntent.FLAG_IMMUTABLE
                        } else {
                            0
                        }),
                )
                val body = if (cause == Intent.ACTION_MY_PACKAGE_REPLACED) {
                    "Anvatrix was updated while a trip was active. Tap to resume live tracking."
                } else {
                    "Your phone restarted while a trip was active. Tap to resume live tracking."
                }
                val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    Notification.Builder(appContext, ERROR_CHANNEL)
                } else {
                    @Suppress("DEPRECATION")
                    Notification.Builder(appContext)
                }
                manager.notify(
                    RECOVERY_NOTIFICATION_ID,
                    builder
                        .setContentTitle("Resume movement tracking")
                        .setContentText(body)
                        .setStyle(Notification.BigTextStyle().bigText(body))
                        .setSmallIcon(android.R.drawable.ic_dialog_alert)
                        .setContentIntent(pendingIntent)
                        .setAutoCancel(true)
                        .build(),
                )
            } catch (e: Exception) {
                Log.w(TAG, "could not show movement recovery notification", e)
            }
        }

        private fun clearStaticSession(expectedSessionId: String) {
            if (activeSessionId == expectedSessionId) activeSessionId = null
        }
    }
}
