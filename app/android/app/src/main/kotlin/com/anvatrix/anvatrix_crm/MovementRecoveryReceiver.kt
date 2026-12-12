package com.anvatrix.anvatrix_crm

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import java.util.concurrent.Executors

/**
 * Re-seeds durable uploads after reboot/app replacement and tells the truth about collection. An
 * active trip restarts only when Android background-location and notification readiness are present;
 * otherwise it attempts a tap-to-resume notification and never publishes a false tracking claim.
 */
class MovementRecoveryReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action
        if (action != Intent.ACTION_BOOT_COMPLETED && action != Intent.ACTION_MY_PACKAGE_REPLACED) {
            return
        }
        val pending = goAsync()
        val appContext = context.applicationContext
        val executor = Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "movement-recovery").apply { isDaemon = false }
        }
        try {
            executor.execute {
                try {
                    // Call-sync resurrection (audit 21-Aug-2026): a reboot clears Android's
                    // force-stopped state, and this receiver is the first code that runs — but
                    // it only ever recovered movement, so a battery-manager-killed phone stayed
                    // dark for CALLS until the agent manually opened the app. Both workers
                    // self-gate on the persisted native config, so a logged-out install no-ops.
                    CallSyncWorker.enqueuePeriodic(appContext)
                    CallCaptureWorker.enqueueNow(appContext)
                    MovementUploadWorker.enqueueAllPending(appContext)
                    val activeSession = MovementPointStore.activeSessionId(appContext)
                    val readiness = MovementReadiness.snapshot(appContext)
                    when (MovementControlPolicy.recoveryAction(
                        hasPersistedActiveSession = activeSession != null,
                        backgroundRestartSupported = readiness.backgroundRestartSupported,
                    )) {
                        MovementRecoveryAction.NONE -> Unit
                        MovementRecoveryAction.AUTO_RESTART -> {
                            try {
                                MovementTrackingService.recoverPersisted(
                                    appContext,
                                    requireNotNull(activeSession),
                                )
                            } catch (error: Exception) {
                                Log.w(TAG, "automatic movement recovery was denied", error)
                                MovementTrackingService.notifyRecoveryRequired(appContext, action)
                            }
                        }
                        MovementRecoveryAction.NOTIFY_TAP_TO_RESUME ->
                            MovementTrackingService.notifyRecoveryRequired(appContext, action)
                    }
                } catch (error: Exception) {
                    Log.w(TAG, "movement recovery check failed", error)
                } finally {
                    pending.finish()
                    executor.shutdown()
                }
            }
        } catch (error: Exception) {
            Log.w(TAG, "movement recovery work could not start", error)
            pending.finish()
            executor.shutdownNow()
        }
    }

    private companion object {
        const val TAG = "MovementRecovery"
    }
}
