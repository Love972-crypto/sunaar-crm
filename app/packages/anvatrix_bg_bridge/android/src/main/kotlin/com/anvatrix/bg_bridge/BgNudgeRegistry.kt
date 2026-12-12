package com.anvatrix.bg_bridge

import android.content.Context

/**
 * Static seam the APP process wires at Application.onCreate (AnvatrixApplication). A
 * Gradle library module cannot reference app classes, so the app INJECTS behavior here
 * instead of this plugin importing it. Application.onCreate runs on every process entry
 * — before any Flutter engine, including the FCM background one — so the callback is
 * always wired before a message can arrive.
 */
object BgNudgeRegistry {
    @Volatile
    @JvmStatic
    var onCallSyncNudge: ((Context) -> Boolean)? = null
}
