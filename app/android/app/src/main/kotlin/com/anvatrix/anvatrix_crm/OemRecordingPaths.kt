package com.anvatrix.anvatrix_crm

import android.os.Build
import java.util.Locale

object OemRecordingPaths {
    data class Candidate(
        val label: String,
        val path: String,
        val minSdk: Int? = null,
        val maxSdk: Int? = null,
        /** Broad voice-recorder roots require a number/name marker before time-only matching. */
        val timeOnlyTrusted: Boolean = true,
    ) {
        fun appliesTo(sdkInt: Int): Boolean {
            if (minSdk != null && sdkInt < minSdk) return false
            if (maxSdk != null && sdkInt > maxSdk) return false
            return true
        }
    }

    fun candidatesFor(
        manufacturer: String,
        sdkInt: Int = Build.VERSION.SDK_INT,
    ): List<Candidate> {
        val brand = manufacturer.lowercase(Locale.US)
        val candidates = when {
            brand.contains("xiaomi") ||
                brand.contains("redmi") ||
                brand.contains("poco") -> listOf(
                Candidate("MIUI call recorder", external("MIUI/sound_recorder/call_rec")),
                Candidate("HyperOS recordings", external("Recordings/Call"), minSdk = 33),
            )

            brand.contains("samsung") -> listOf(
                Candidate("One UI recordings", external("Recordings/Call"), minSdk = 33),
                Candidate("Legacy Samsung call folder", external("Call"), maxSdk = 32),
            )

            brand.contains("oneplus") -> listOf(
                Candidate("OxygenOS recordings", external("Recordings/Call"), minSdk = 33),
                Candidate("Legacy OnePlus phone records", external("PhoneRecord"), maxSdk = 32),
            )

            brand.contains("oppo") -> listOf(
                Candidate("ColorOS recordings", external("Recordings/Call"), minSdk = 31),
                Candidate("ColorOS call records", external("CallRecord")),
                // Day 92: blueprint §7.7 also lists the Music/Recordings root on ColorOS.
                Candidate(
                    "ColorOS music recordings",
                    external("Music/Recordings"),
                    timeOnlyTrusted = false,
                ),
            )

            brand.contains("vivo") || brand.contains("iqoo") -> listOf(
                Candidate("Funtouch recordings", external("Music/Recordings/Call")),
                // Day 92: older Funtouch writes to /Record/Call (and /Record) per blueprint
                // §7.7 — without these, Vivo autostart can succeed while recordings never match.
                Candidate("Funtouch call folder", external("Record/Call")),
                Candidate("Funtouch records root", external("Record"), timeOnlyTrusted = false),
            )

            brand.contains("realme") -> listOf(
                Candidate("Realme recordings", external("Recordings"), timeOnlyTrusted = false),
            )

            brand.contains("honor") -> listOf(
                Candidate("MagicOS call records", external("MagicOS/Sound_Recorder/CallRecord"), minSdk = 31),
                Candidate("Honor recordings", external("Recordings/Call")),
            )

            else -> emptyList()
        }
        return candidates
            .filter { it.appliesTo(sdkInt) }
            .distinctBy { it.path }
    }

    fun pathStringsFor(
        manufacturer: String,
        sdkInt: Int = Build.VERSION.SDK_INT,
    ): List<String> = candidatesFor(manufacturer, sdkInt).map { it.path }

    fun timeOnlyTrustedPathStringsFor(
        manufacturer: String,
        sdkInt: Int = Build.VERSION.SDK_INT,
    ): List<String> = candidatesFor(manufacturer, sdkInt)
        .filter { it.timeOnlyTrusted }
        .map { it.path }

    private fun external(relative: String): String {
        val clean = relative.trim().trim('/')
        return "/storage/emulated/0/$clean"
    }
}
