import java.util.Properties
import org.gradle.api.GradleException

plugins {
    id("com.android.application")
    // START: FlutterFire Configuration
    id("com.google.gms.google-services")
    // END: FlutterFire Configuration
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Google Maps Android SDK key from android/local.properties (gitignored) → fed into
// the AndroidManifest placeholder, so the real key is NEVER committed. Empty if unset
// → the build still succeeds and the map errors gracefully until the key is set.
val mapsApiKey: String = Properties().apply {
    val f = rootProject.file("local.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}.getProperty("MAPS_API_KEY") ?: ""

// Release credentials live only in android/key.properties (gitignored). Keep the
// release signing config separate from the debug config so a production artifact
// can never silently fall back to Android's public debug key.
val releaseSigningPropertiesFile = rootProject.file("key.properties")
val releaseSigningProperties = Properties()
val releaseSigningPropertiesLoadFailure =
    if (releaseSigningPropertiesFile.isFile) {
        runCatching {
            releaseSigningPropertiesFile.inputStream().use(releaseSigningProperties::load)
        }.exceptionOrNull()
    } else {
        null
    }

fun releaseSigningProperty(name: String): String? =
    releaseSigningProperties.getProperty(name)?.takeUnless(String::isBlank)

val releaseKeystorePath = releaseSigningProperty("storeFile")
val releaseKeystoreFile = releaseKeystorePath?.let(rootProject::file)
val requiredReleaseSigningProperties =
    listOf("storeFile", "storePassword", "keyAlias", "keyPassword")
val releaseSigningProblems =
    buildList {
        if (!releaseSigningPropertiesFile.isFile) {
            add("missing ${releaseSigningPropertiesFile.absolutePath}")
        } else if (releaseSigningPropertiesLoadFailure != null) {
            add("could not read ${releaseSigningPropertiesFile.absolutePath}")
        } else {
            val missingProperties =
                requiredReleaseSigningProperties.filter { releaseSigningProperty(it) == null }
            if (missingProperties.isNotEmpty()) {
                add("missing properties: ${missingProperties.joinToString()}")
            }
            if (releaseKeystoreFile != null && !releaseKeystoreFile.isFile) {
                add("keystore not found: ${releaseKeystoreFile.absolutePath}")
            }
        }
    }

fun releaseSigningErrorMessage(): String =
    buildString {
        appendLine("Android release signing is not configured; refusing to build a release artifact.")
        releaseSigningProblems.forEach { appendLine(" - $it") }
        appendLine("Copy app/android/key.properties.example to app/android/key.properties, fill all four values,")
        append("and point storeFile at the owner's existing production/upload keystore. See the repo-root docs/ANDROID-RELEASE-SIGNING.md.")
    }

android {
    namespace = "com.anvatrix.anvatrix_crm"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        // Required by flutter_local_notifications (uses java.time APIs that must be
        // desugared for older Android API levels).
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // Matches google-services.json (Firebase project anvatrix-crm).
        applicationId = "com.anvatrix.aicrm"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        // Fed into AndroidManifest's com.google.android.geo.API_KEY meta-data.
        manifestPlaceholders["MAPS_API_KEY"] = mapsApiKey
    }

    signingConfigs {
        create("release") {
            // Harmless sentinels keep this config distinct from debug even when the
            // owner-only file is absent. validateReleaseSigning supplies the clear
            // failure before any release artifact can be packaged.
            keyAlias = releaseSigningProperty("keyAlias") ?: "__MISSING_RELEASE_KEY_ALIAS__"
            keyPassword = releaseSigningProperty("keyPassword") ?: "__MISSING_RELEASE_KEY_PASSWORD__"
            storeFile = releaseKeystoreFile ?: rootProject.file(".missing-release-keystore")
            storePassword = releaseSigningProperty("storePassword") ?: "__MISSING_RELEASE_STORE_PASSWORD__"
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")

            // D191 — APK size reduction. R8 (Android's default shrinker/optimizer/obfuscator)
            // strips unused code + shrinks resources. Combined with the per-ABI split (see the
            // build command in docs/APK-SIZE-NOTES.md) this brings each ABI APK well under 30 MB.
            // NOTE: R8 can strip reflection-reached code — the keep rules in proguard-rules.pro
            // cover the known reflective libs (Firebase/FCM, notifications, WorkManager). The owner
            // MUST run a --release build + smoke-test push/notifications/maps before shipping.
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    // MovementTrackingService uses the fused provider so a live trip can combine GNSS, Wi-Fi, and
    // cellular fixes instead of silently stalling whenever the raw GPS provider has no fix.
    implementation("com.google.android.gms:play-services-location:21.4.0")
    // Day 101 — event-driven background call sync. WorkManager runs the CallSyncWorker a few
    // seconds after a call ends (PhoneStateReceiver enqueues it), even when the app is closed.
    implementation("androidx.work:work-runtime-ktx:2.11.2")
    // Read-only migration support for tokens written by the former EncryptedSharedPreferences
    // implementation. New credentials/outbox payloads use direct Android-Keystore AES-GCM.
    implementation("androidx.security:security-crypto:1.1.0-alpha06")
    testImplementation("junit:junit:4.13.2")
    testImplementation("androidx.work:work-testing:2.11.2")
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
    androidTestImplementation("androidx.test:core-ktx:1.6.1")
    // Core library desugaring backport — required by flutter_local_notifications.
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

val validateReleaseSigning =
    tasks.register("validateReleaseSigning") {
        group = "verification"
        description = "Fails unless owner-managed Android release signing is configured."
        doLast {
            if (releaseSigningProblems.isNotEmpty()) {
                throw GradleException(releaseSigningErrorMessage())
            }
        }
    }

fun isReleaseArtifactTask(taskName: String): Boolean {
    val normalized = taskName.lowercase()
    val assemblesReleaseArtifact =
        normalized.endsWith("release") &&
            (normalized.startsWith("assemble") ||
                normalized.startsWith("bundle") ||
                normalized.startsWith("package"))
    val signsReleaseBundle = normalized.startsWith("sign") && normalized.endsWith("releasebundle")
    return assemblesReleaseArtifact || signsReleaseBundle
}

// Flutter invokes assembleRelease/bundleRelease directly. Reject an explicitly
// requested release artifact during configuration so the owner gets the signing
// guidance before any expensive compilation begins. The task dependency below
// remains the fail-closed backstop for aggregate/custom task graphs.
if (
    releaseSigningProblems.isNotEmpty() &&
    gradle.startParameter.taskNames.any {
        isReleaseArtifactTask(it.substringAfterLast(':'))
    }
) {
    throw GradleException(releaseSigningErrorMessage())
}

// Unit tests, lint, and debug builds do not depend on signing. Only tasks that can
// emit a release APK/AAB are gated, including future flavor names such as
// assembleProductionRelease.
tasks.configureEach {
    if (isReleaseArtifactTask(name)) {
        dependsOn(validateReleaseSigning)
    }
    if (name.contains("release", ignoreCase = true) && name != "validateReleaseSigning") {
        // The artifact task and validator are both dependencies of assemble/bundle.
        // This ordering constraint makes the validator run before compilation or
        // packaging instead of merely guaranteeing that it runs eventually.
        mustRunAfter(validateReleaseSigning)
    }
}
