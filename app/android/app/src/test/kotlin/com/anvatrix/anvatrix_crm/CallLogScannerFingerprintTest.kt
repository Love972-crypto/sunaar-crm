package com.anvatrix.anvatrix_crm

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * LOCK-STEP CONTRACT with the Dart side (`nativeHashedFingerprint` in
 * app/lib/services/office_sim_pref.dart, pinned by the same vectors in
 * app/test/office_sim_test.dart). The agent's office-SIM pick is stored Dart-side and
 * re-matched against these native fingerprints; if either implementation drifts, every
 * existing pick silently resolves to selectedAbsent and call sync pauses fleet-wide.
 * Change BOTH tests together, never one.
 */
class CallLogScannerFingerprintTest {
    @Test
    fun `icc fingerprint matches the shared cross-layer vector`() {
        assertEquals(
            "icc:7d5fc739950a5d61b758c1a5fb44f1215939e6f82cd566aba5a8901843723343",
            CallLogScanner.simFingerprint("8991 0000-0000 0000 000F"),
        )
    }

    @Test
    fun `icc fingerprint refuses short or missing identifiers`() {
        assertNull(CallLogScanner.simFingerprint(null))
        assertNull(CallLogScanner.simFingerprint("   "))
        assertNull(CallLogScanner.simFingerprint("8991-00")) // fewer than 8 alphanumerics
    }

    @Test
    fun `composite fingerprint matches the shared cross-layer vector`() {
        // Contract note: Dart hashes its stored `last4` field verbatim; Kotlin derives the last
        // four digits from the subscription's phone number. The shared vector pins both sides to
        // the same "6655" — Dart must only ever persist a true last-4.
        assertEquals(
            "composite:afd2f2bb7616dce4f532e7640bf8181aa20bba588f397e71c3ca65761cb2d2d1",
            CallLogScanner.compositeSimFingerprint(
                carrierName = " Airtel  India ",
                slotIndex = 1,
                phoneNumber = "+91 99887 76655",
                displayName = "Work SIM",
            ),
        )
    }

    @Test
    fun `composite fingerprint is null only when every attribute is empty`() {
        assertNull(CallLogScanner.compositeSimFingerprint(null, 0, null, null))
        assertNull(CallLogScanner.compositeSimFingerprint("   ", 3, "", " "))
    }

    /**
     * Audit 26-Aug-2026 (P0-1). Declaring READ_PHONE_NUMBERS makes the SIM's number readable on
     * Android 11+, which CHANGES the composite hash of a SIM whose number was previously
     * withheld. The number-less spelling must therefore remain an accepted alternative, or every
     * office-SIM pick saved before the upgrade resolves to selectedAbsent and sync pauses
     * fleet-wide. These vectors pin both spellings of ONE SIM.
     */
    @Test
    fun `a numbered SIM keeps its pre-permission number-less spelling matchable`() {
        val withNumber = CallLogScanner.compositeSimFingerprint(
            carrierName = " Airtel  India ",
            slotIndex = 1,
            phoneNumber = "+91 99887 76655",
            displayName = "Work SIM",
        )
        val withoutNumber = CallLogScanner.compositeSimFingerprint(
            carrierName = " Airtel  India ",
            slotIndex = 1,
            phoneNumber = null,
            displayName = "Work SIM",
        )
        // Proves the upgrade hazard is real: the same physical SIM hashes differently once its
        // number becomes readable. simFingerprintCandidates MUST emit both.
        assertNotEquals(withNumber, withoutNumber)
        assertEquals(
            "composite:afd2f2bb7616dce4f532e7640bf8181aa20bba588f397e71c3ca65761cb2d2d1",
            withNumber,
        )
        // The number-less form is exactly what a pre-permission install persisted — pinned so a
        // later refactor cannot quietly re-spell it and strand every stored pick.
        assertEquals(
            "composite:${sha256Of("composite:airtel india|1||work sim")}",
            withoutNumber,
        )
    }

    @Test
    fun `an empty number is treated exactly like a withheld one`() {
        // The pre-permission platform returns "" rather than null; both must hash identically or
        // the same device would drift between two "legacy" spellings.
        assertEquals(
            CallLogScanner.compositeSimFingerprint("Jio", 0, null, "Personal"),
            CallLogScanner.compositeSimFingerprint("Jio", 0, "", "Personal"),
        )
    }

    private fun sha256Of(value: String): String =
        java.security.MessageDigest.getInstance("SHA-256")
            .digest(value.toByteArray(Charsets.UTF_8))
            .joinToString("") { byte -> "%02x".format(byte.toInt() and 0xff) }
}
