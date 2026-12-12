package com.anvatrix.anvatrix_crm

import android.content.Context
import android.database.ContentObserver
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.CallLog

/**
 * Recapture when Android updates a CallLog row in place (typical: duration 0 → talk time).
 * Debounced so a burst of provider writes becomes one WorkManager run.
 */
class CallLogObserver(
    private val appContext: Context,
    handler: Handler = Handler(Looper.getMainLooper()),
) : ContentObserver(handler) {
    private val debounceHandler = handler
    private val recapture = Runnable {
        CallCaptureWorker.enqueueNow(appContext)
    }

    override fun onChange(selfChange: Boolean) {
        onChange(selfChange, null)
    }

    override fun onChange(selfChange: Boolean, uri: Uri?) {
        debounceHandler.removeCallbacks(recapture)
        debounceHandler.postDelayed(recapture, DEBOUNCE_MS)
    }

    fun register() {
        try {
            appContext.contentResolver.registerContentObserver(
                CallLog.Calls.CONTENT_URI,
                true,
                this,
            )
        } catch (_: Exception) {
        }
    }

    companion object {
        private const val DEBOUNCE_MS = 2_000L

        @Volatile
        private var instance: CallLogObserver? = null

        fun ensureRegistered(context: Context) {
            if (instance != null) return
            synchronized(this) {
                if (instance != null) return
                val observer = CallLogObserver(context.applicationContext)
                observer.register()
                instance = observer
            }
        }
    }
}
