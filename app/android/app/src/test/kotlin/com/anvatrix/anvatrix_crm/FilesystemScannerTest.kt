package com.anvatrix.anvatrix_crm

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class FilesystemScannerTest {
    private val now = 2_000_000L

    @Test
    fun `time only recording is rejected when two calls are plausible`() {
        val calls = listOf(
            FilesystemScanner.CallForMatching("a", "+919000000001", 1_000_000L, 60_000L),
            FilesystemScanner.CallForMatching("b", "+919000000002", 1_030_000L, 60_000L),
        )
        val recording = candidate(
            path = "/recordings/one.m4a",
            timestampMs = 1_055_000L,
            counterpart = null,
            fromFilename = false,
        )
        assertTrue(FilesystemScanner.matchAll(calls, listOf(recording), now).isEmpty())
    }

    @Test
    fun `numbered recording selects clearly nearest call globally`() {
        val calls = listOf(
            FilesystemScanner.CallForMatching("old", "+919000000001", 1_000_000L, 60_000L),
            FilesystemScanner.CallForMatching("new", "+919000000001", 1_100_000L, 60_000L),
        )
        val recording = candidate(
            path = "/recordings/new.m4a",
            timestampMs = 1_101_000L,
            counterpart = "+919000000001",
        )
        val matches = FilesystemScanner.matchAll(calls, listOf(recording), now)
        assertEquals(setOf("new"), matches.keys)
    }

    @Test
    fun `filename timestamp may represent call end`() {
        val call = FilesystemScanner.CallForMatching("call", "+919000000001", 1_000_000L, 600_000L)
        val recording = candidate(
            path = "/recordings/end.m4a",
            timestampMs = 1_600_000L,
            counterpart = "+919000000001",
            durationMs = 600_000L,
        )
        assertEquals(setOf("call"), FilesystemScanner.matchAll(listOf(call), listOf(recording), now).keys)
    }

    @Test
    fun `recent or empty recording is never matched`() {
        val call = FilesystemScanner.CallForMatching("call", "+919000000001", 1_000_000L, 60_000L)
        val recent = candidate(
            path = "/recordings/recent.m4a",
            timestampMs = 1_000_000L,
            counterpart = "+919000000001",
            modifiedAtMs = now - 1_000L,
        )
        val empty = recent.copy(path = "/recordings/empty.m4a", sizeBytes = 0L, modifiedAtMs = now - 20_000L)
        assertFalse(recent.isStable(now))
        assertFalse(empty.isStable(now))
        assertTrue(FilesystemScanner.matchAll(listOf(call), listOf(recent, empty), now).isEmpty())
    }

    @Test
    fun `date first filename does not mistake timestamp for counterpart`() {
        assertEquals(
            "+919358402382",
            FilesystemScanner.parseCounterpartForTest("2606201803_+919358402382"),
        )
    }

    @Test
    fun `separated four digit date does not hide the real counterpart`() {
        assertEquals(
            "+919358402382",
            FilesystemScanner.parseCounterpartForTest(
                "call_2026-07-11_15-00-00_+919358402382",
            ),
        )
    }

    @Test
    fun `broad recorder audio cannot use time only matching without provenance`() {
        val call = FilesystemScanner.CallForMatching(
            "call",
            "+919000000001",
            1_000_000L,
            60_000L,
        )
        val voiceMemo = candidate(
            path = "/storage/emulated/0/Recordings/voice-note.m4a",
            timestampMs = 1_060_000L,
            counterpart = null,
            fromFilename = false,
        ).copy(timeOnlyMatchAllowed = false)

        assertTrue(
            FilesystemScanner.matchAll(listOf(call), listOf(voiceMemo), now).isEmpty(),
        )
        assertFalse(
            FilesystemScanner.timeOnlyMatchAllowedForTest(
                voiceMemo.path,
                voiceMemo.fileName,
                emptyList(),
            ),
        )
        assertTrue(
            FilesystemScanner.timeOnlyMatchAllowedForTest(
                "/storage/emulated/0/Recordings/Call/call_20260711.m4a",
                "call_20260711.m4a",
                emptyList(),
            ),
        )
    }

    @Test
    fun `incoming long ring mtime at hangup still matches`() {
        val start = 1_000_000L
        val talkMs = 30_000L
        val hangup = start + 150_000L
        val call = FilesystemScanner.CallForMatching(
            "call",
            "+919000000001",
            start,
            talkMs,
        )
        val recording = candidate(
            path = "/recordings/long-ring.m4a",
            timestampMs = hangup,
            counterpart = "+919000000001",
            fromFilename = false,
            durationMs = 150_000L,
            modifiedAtMs = hangup - 20_000L,
        )
        assertEquals(
            setOf("call"),
            FilesystemScanner.matchAll(listOf(call), listOf(recording), hangup + 20_000L).keys,
        )
    }

    @Test
    fun `hangup DATE window matches file at DATE not DATE plus duration`() {
        val hangup = 2_000_000L
        val talkMs = 600_000L
        val call = FilesystemScanner.CallForMatching(
            "call",
            "+919000000001",
            hangup,
            talkMs,
        )
        val recording = candidate(
            path = "/recordings/hangup.m4a",
            timestampMs = hangup,
            counterpart = "+919000000001",
            durationMs = talkMs,
        )
        val now = hangup + 20_000L
        assertTrue(FilesystemScanner.isFinalizedForTest(call, now))
        assertFalse(FilesystemScanner.isFinalizedForTest(call, hangup + 4_000L))
        assertEquals(
            setOf("call"),
            FilesystemScanner.matchAll(listOf(call), listOf(recording), now).keys,
        )
    }

    @Test
    fun `timeline window wins over DATE windows`() {
        val dateMs = 2_000_000L
        val started = 1_400_000L
        val ended = 2_000_000L
        val call = FilesystemScanner.CallForMatching(
            key = "call",
            number = "+919000000001",
            startMs = dateMs,
            durationMs = 60_000L,
            startedAtMs = started,
            endedAtMs = ended,
        )
        val recording = candidate(
            path = "/recordings/timeline.m4a",
            timestampMs = ended,
            counterpart = "+919000000001",
            durationMs = 60_000L,
        )
        assertEquals(
            setOf("call"),
            FilesystemScanner.matchAll(listOf(call), listOf(recording), ended + 20_000L).keys,
        )
    }

    @Test
    fun `finalization waits 8s after idle not DATE plus duration`() {
        val start = 1_000_000L
        val durationMs = 600_000L
        val ended = start + durationMs
        val withIdle = FilesystemScanner.CallForMatching(
            key = "idle",
            number = "+919000000001",
            startMs = start,
            durationMs = durationMs,
            startedAtMs = start,
            endedAtMs = ended,
        )
        assertFalse(FilesystemScanner.isFinalizedForTest(withIdle, ended + 4_000L))
        assertTrue(FilesystemScanner.isFinalizedForTest(withIdle, ended + 8_000L))
        val hangupDate = FilesystemScanner.CallForMatching(
            "hangup",
            "+919000000001",
            ended,
            durationMs,
        )
        assertTrue(FilesystemScanner.isFinalizedForTest(hangupDate, ended + 8_000L))
        assertFalse(FilesystemScanner.isFinalizedForTest(hangupDate, ended + 4_000L))
    }

    @Test
    fun `time only dual window does not attach one file to two nearby calls`() {
        val calls = listOf(
            FilesystemScanner.CallForMatching("a", "+919000000001", 1_000_000L, 60_000L),
            FilesystemScanner.CallForMatching("b", "+919000000002", 1_050_000L, 60_000L),
        )
        val recording = candidate(
            path = "/recordings/one.m4a",
            timestampMs = 1_055_000L,
            counterpart = null,
            fromFilename = false,
            durationMs = 60_000L,
        )
        assertTrue(FilesystemScanner.matchAll(calls, listOf(recording), now).isEmpty())
    }

    @Test
    fun `personal sim recording is never attached to a nearby office call`() {
        val office = FilesystemScanner.CallForMatching("office", "+919000000001", 1_000_000L, 60_000L)
        val personal = FilesystemScanner.CallForMatching("x", "+919000000009", 1_100_000L, 60_000L)
        val personalAudio = candidate(
            path = "/recordings/Call/personal.m4a",
            timestampMs = 1_160_000L,
            counterpart = null,
            fromFilename = false,
            durationMs = 60_000L,
        )
        // Without the competitor the office call would wrongly take the personal audio.
        assertEquals(
            setOf("office"),
            FilesystemScanner.matchAll(listOf(office), listOf(personalAudio), now).keys,
        )
        assertTrue(
            FilesystemScanner.matchAllDetailed(
                listOf(office),
                listOf(personalAudio),
                now,
                competitorCalls = listOf(personal),
            ).matches.isEmpty(),
        )
    }

    @Test
    fun `numbered personal sim recording stays with the personal call`() {
        val office = FilesystemScanner.CallForMatching("office", "+919000000001", 1_000_000L, 60_000L)
        val personal = FilesystemScanner.CallForMatching("x", "+919000000001", 1_010_000L, 60_000L)
        val audio = candidate(
            path = "/recordings/+919000000001_personal.m4a",
            timestampMs = 1_010_000L,
            counterpart = "+919000000001",
            durationMs = 60_000L,
        )
        assertTrue(
            FilesystemScanner.matchAllDetailed(
                listOf(office),
                listOf(audio),
                now,
                competitorCalls = listOf(personal),
            ).matches.isEmpty(),
        )
    }

    @Test
    fun `time only recording far longer than the call is rejected`() {
        val call = FilesystemScanner.CallForMatching("call", "+919000000001", 1_000_000L, 40_000L)
        val longAudio = candidate(
            path = "/recordings/Call/long.m4a",
            timestampMs = 1_040_000L,
            counterpart = null,
            fromFilename = false,
            durationMs = 240_000L,
        )
        assertTrue(FilesystemScanner.matchAll(listOf(call), listOf(longAudio), now).isEmpty())
    }

    private fun candidate(
        path: String,
        timestampMs: Long,
        counterpart: String?,
        fromFilename: Boolean = true,
        durationMs: Long? = 60_000L,
        modifiedAtMs: Long = now - 20_000L,
    ) = FilesystemScanner.RecordingCandidate(
        path = path,
        fileName = path.substringAfterLast('/'),
        sourceRoot = "/recordings",
        timestampMs = timestampMs,
        fromFilenameTime = fromFilename,
        counterpartNumber = counterpart,
        durationMs = durationMs,
        sizeBytes = 1_024L,
        mimeType = "audio/mp4",
        modifiedAtMs = modifiedAtMs,
    )
}
