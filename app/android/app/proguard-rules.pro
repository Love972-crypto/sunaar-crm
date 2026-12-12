# D191 — R8/ProGuard keep rules for the Anvatrix AI CRM release build.
#
# The Flutter Gradle plugin already contributes the Flutter engine + embedding keep
# rules, so this file only covers THIS app's reflection-reached surfaces. R8 strips
# everything not reachable statically; anything hit by reflection (Firebase JSON
# models, notification receivers, WorkManager workers, native method-channel classes)
# must be kept here or it vanishes and crashes at runtime.
#
# After changing this file the owner MUST rebuild --release and smoke-test:
#   push notification (FCM) · a local notification · Google Maps · a call-sync worker.

# ── Flutter (belt-and-suspenders; the plugin already keeps these) ──────────────────
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }
-dontwarn io.flutter.embedding.**

# ── Firebase / FCM (Day 2 push; reflective model + service registration) ──────────
-keep class com.google.firebase.** { *; }
-keep class com.google.android.gms.** { *; }
-dontwarn com.google.firebase.**
-dontwarn com.google.android.gms.**
# Firebase Messaging service + our token/receiver classes are referenced from the manifest.
-keep class * extends com.google.firebase.messaging.FirebaseMessagingService { *; }

# ── Local notifications (flutter_local_notifications) — receivers hit via the manifest ──
-keep class com.dexterous.** { *; }
-dontwarn com.dexterous.**

# ── WorkManager (Day 101 CallSyncWorker + PhoneStateReceiver, reflected by name) ───
-keep class androidx.work.** { *; }
-keep class * extends androidx.work.Worker { *; }
-keep class * extends androidx.work.ListenableWorker { *; }
-keep class * extends android.content.BroadcastReceiver { *; }

# ── androidx.security (Keystore MasterKey — reflection in the crypto backport) ─────
-keep class androidx.security.crypto.** { *; }
-dontwarn androidx.security.crypto.**

# ── The app's own platform-channel / native-referenced classes (kept by name so a
#    MethodChannel handler or a manifest-declared component is never obfuscated away). ──
-keep class com.anvatrix.** { *; }

# ── Kotlin metadata + coroutines (reflection-adjacent; keeps stack traces sane) ────
-keep class kotlin.Metadata { *; }
-dontwarn kotlin.**

# Keep annotations + generic signatures so JSON/reflection libs still see types.
-keepattributes *Annotation*, Signature, InnerClasses, EnclosingMethod
