package com.anvatrix.anvatrix_crm

import android.app.Application
import com.anvatrix.bg_bridge.BgNudgeRegistry

/**
 * Runs on EVERY process entry — including the process Firebase spins up for background
 * messages — so the nudge callback is wired before any FCM data message can arrive. The
 * bg_bridge plugin module cannot reference app classes, so the app injects the behavior
 * into the plugin's static registry here.
 */
class AnvatrixApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        CallLogObserver.ensureRegistered(this)
        BgNudgeRegistry.onCallSyncNudge = { context ->
            // Workers self-gate on the persisted native config, so a logged-out or
            // never-configured install turns the nudge into a cheap no-op.
            CallSyncWorker.enqueueExpeditedNudge(context)
            true
        }
    }
}
