package com.anvatrix.bg_bridge

import android.content.Context
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Background-isolate-safe MethodChannel. firebase_messaging's background isolate runs
 * GeneratedPluginRegistrant, which registers every pubspec plugin — including this one —
 * while MainActivity-registered channels (secure_store etc.) do NOT exist there. This is
 * the only supported native seam for the silent sync-nudge.
 */
class AnvatrixBgBridgePlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private var channel: MethodChannel? = null
    private var appContext: Context? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "anvatrix/bg_bridge").also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        appContext = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "enqueueCallSync" -> {
                val context = appContext
                val handler = BgNudgeRegistry.onCallSyncNudge
                val enqueued = context != null && handler != null &&
                    runCatching { handler(context) }.getOrDefault(false)
                result.success(enqueued)
            }
            else -> result.notImplemented()
        }
    }
}
