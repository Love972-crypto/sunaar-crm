package com.anvatrix.anvatrix_crm

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.telephony.TelephonyManager
import androidx.work.BackoffPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequest
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import java.util.concurrent.TimeUnit

/** Enqueues a serial metadata + delayed-recording retry chain whenever a carrier call ends. */
class PhoneStateReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != TelephonyManager.ACTION_PHONE_STATE_CHANGED) return
        val state = intent.getStringExtra(TelephonyManager.EXTRA_STATE) ?: return
        when (state) {
            TelephonyManager.EXTRA_STATE_RINGING ->
                CallTimelineStore.onRinging(context)

            TelephonyManager.EXTRA_STATE_OFFHOOK ->
                CallTimelineStore.onOffhook(context)

            TelephonyManager.EXTRA_STATE_IDLE -> {
                CallTimelineStore.onIdle(context)
                enqueueSync(context)
            }
        }
    }

    private fun enqueueSync(context: Context) {
        // Keep an existing chain instead of replacing it: a new call must never cancel a long
        // recording upload already in progress. Every worker scans the overlap, so the retained
        // stages (plus the 15-minute periodic backstop) also pick up later calls.
        val manager = WorkManager.getInstance(context)
        manager
            .beginUniqueWork(UNIQUE_WORK, ExistingWorkPolicy.KEEP, request(6))
            .then(request(105))
            .enqueue()
        // KEEP absorbs calls that end mid-chain. These REPLACE singles guarantee a capture
        // after the LATEST hangup once the file-stability + 8s finalization gates can pass.
        manager.enqueueUniqueWork(UNIQUE_WORK_IDLE_12, ExistingWorkPolicy.REPLACE, request(12))
        manager.enqueueUniqueWork(UNIQUE_WORK_IDLE_40, ExistingWorkPolicy.REPLACE, request(40))
        manager.enqueueUniqueWork(UNIQUE_WORK_LATE, ExistingWorkPolicy.REPLACE, request(120))
        manager.enqueueUniqueWork(UNIQUE_WORK_LATE_10M, ExistingWorkPolicy.REPLACE, request(600))
    }

    private fun request(delaySeconds: Long): OneTimeWorkRequest =
        OneTimeWorkRequestBuilder<CallCaptureWorker>()
            .setInitialDelay(delaySeconds, TimeUnit.SECONDS)
            // Capture is intentionally unconstrained: offline calls must reach the encrypted
            // outbox immediately. CallCaptureWorker separately enqueues a network-gated drain.
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
            .addTag(CallSyncWorker.WORK_TAG)
            .build()

    companion object {
        const val UNIQUE_WORK = "anvatrix_call_sync_oneoff"
        const val UNIQUE_WORK_IDLE_12 = "anvatrix_call_capture_idle_12"
        const val UNIQUE_WORK_IDLE_40 = "anvatrix_call_capture_idle_40"
        const val UNIQUE_WORK_LATE = "anvatrix_call_sync_oneoff_late"
        const val UNIQUE_WORK_LATE_10M = "anvatrix_call_sync_oneoff_late10m"
    }
}
