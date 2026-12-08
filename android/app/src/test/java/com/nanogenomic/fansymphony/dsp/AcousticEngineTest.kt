package com.nanogenomic.fansymphony.dsp

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Random
import kotlin.math.sin

/**
 * JVM unit tests for the pure-Kotlin [AcousticEngine]. Thresholds mirror the
 * macOS Swift suite (Tests/FanSymphonyTests.swift) and the Python reference
 * suite (tests/test_fansymphony_ingest.py).
 */
class AcousticEngineTest {

    private val sr = 48000

    private fun toneWave(seconds: Double): FloatArray {
        val n = (seconds * sr).toInt()
        return FloatArray(n)
    }

    private fun tones(seconds: Double, vararg pairs: Pair<Double, Double>): FloatArray {
        val n = (seconds * sr).toInt()
        val out = FloatArray(n)
        for (i in 0 until n) {
            val t = i.toDouble() / sr
            var v = 0.0
            for ((f, a) in pairs) v += a * sin(2.0 * Math.PI * f * t)
            out[i] = v.toFloat()
        }
        return out
    }

    // 1. Quiet room with mains hum + single clean tone must not saturate.
    @Test
    fun quietMainsStaysBelow30() {
        val n = sr * 4
        val rng = Random(42)
        val quiet = FloatArray(n)
        for (i in 0 until n) {
            val t = i.toDouble() / sr
            quiet[i] = (0.0008 * sin(2.0 * Math.PI * 120.0 * t) +
                0.0006 * sin(2.0 * Math.PI * 210.0 * t) +
                0.00008 * rng.nextGaussian()).toFloat()
        }
        val r = AcousticEngine.analyze(quiet, sr)
        assertTrue("Quiet room saturated: ${r.dissonanceScore}", r.dissonanceScore < 30.0)
        val mains = r.topPeaks.filter { kotlin.math.abs(it.freqHz - 120.0) < 2.0 }
        assertTrue("Expected a 120 Hz mains peak", mains.isNotEmpty())
        assertTrue("Mains peak not tagged: ${mains[0].sourceHint}", "Mains" in mains[0].sourceHint)

        // Noise-free variant: deterministic interval classification.
        val clean = tones(4.0, 120.0 to 0.0008, 210.0 to 0.0006)
        val rc = AcousticEngine.analyze(clean, sr)
        assertTrue("Quiet room saturated: ${rc.dissonanceScore}", rc.dissonanceScore < 30.0)
        assertEquals("Clean Single Tone", rc.intervalLabel)
        assertFalse("Quiet interval must not be a unison beat: ${rc.intervalLabel}", "Unison Beat" in rc.intervalLabel)
    }

    // 2. Loud 6.4 Hz unison warble (595 + 601.4 Hz) must score > 65.
    @Test
    fun loudWarbleScoresAbove65() {
        val warble = tones(4.0, 595.0 to 0.20, 601.4 to 0.20)
        val r = AcousticEngine.analyze(warble, sr)
        assertTrue("Loud warble too low: ${r.dissonanceScore}", r.dissonanceScore > 65.0)
        assertTrue("Warble interval must be a unison beat: ${r.intervalLabel}", "Unison Beat" in r.intervalLabel)
        assertTrue(
            "Dominant beat should sit near 6.4 Hz, got ${r.dominantBeatHz}",
            kotlin.math.abs(r.dominantBeatHz - 6.4) < 0.8
        )
    }

    // 3. Consonant perfect 4th (647 + 863 Hz) must stay below 15.
    @Test
    fun perfectFourthStaysBelow15() {
        val p4 = tones(4.0, 647.0 to 0.20, 863.0 to 0.20)
        val r = AcousticEngine.analyze(p4, sr)
        assertTrue("Perfect 4th too dissonant: ${r.dissonanceScore}", r.dissonanceScore < 15.0)
        assertTrue("Expected Perfect 4th label: ${r.intervalLabel}", "Perfect 4th" in r.intervalLabel)
    }

    // 4. Musical note mapping (matches Swift test 11).
    @Test
    fun musicalNoteMapping() {
        assertTrue(AcousticEngine.musicalNote(130.81).startsWith("C3"))
        assertTrue(AcousticEngine.musicalNote(261.63).startsWith("C4"))
        assertTrue(AcousticEngine.musicalNote(440.0).startsWith("A4"))
        assertEquals("--", AcousticEngine.musicalNote(5.0))
    }

    // 5. Five-band Warble Radar on the Swift 2.5 Hz warble signal.
    @Test
    fun warbleRadarFiveBands() {
        val n = sr * 4
        val warbleWave = FloatArray(n)
        for (i in 0 until n) {
            val t = i.toDouble() / sr
            val sW = (0.25 * sin(2.0 * Math.PI * 220.0 * t) +
                0.25 * sin(2.0 * Math.PI * 222.5 * t) +
                0.30 * sin(2.0 * Math.PI * 1200.0 * t))
            warbleWave[i] = (sW * 0.5).toFloat()
        }
        val r = AcousticEngine.analyze(warbleWave, sr)
        assertEquals("Expected 5 warble bands", 5, r.warbleBands.size)
        val expectedLabels = listOf("90-180", "180-320", "320-520", "520-900", "900-1800")
        for ((idx, wb) in r.warbleBands.withIndex()) {
            assertTrue("Band ${idx} label '${wb.label}' missing range", expectedLabels[idx] in wb.label)
            assertTrue("Carrier of ${wb.label} out of band", wb.carrierHz >= wb.lowHz - 2.0 && wb.carrierHz <= wb.highHz + 2.0)
        }
        val midBand = r.warbleBands.first { "180-320" in it.label }
        assertNotNull(midBand)
        assertTrue(
            "Expected ~2.5 Hz warble in 180-320 band, got ${midBand.warbleHz}",
            kotlin.math.abs(midBand.warbleHz - 2.5) < 0.45
        )
        assertTrue("Expected >8 dB swing in 180-320 band, got ${midBand.swingDb}", midBand.swingDb > 8.0)
    }

    // 6. Harmonic solver prefers consonant ratios and flags unison risk.
    @Test
    fun harmonicSolverSuggestsConsonantTargets() {
        val base = 220.0
        val targets = AcousticEngine.suggestHarmonicTargets(base)
        assertTrue("Solver returned no targets", targets.isNotEmpty())
        // Sorted best-first.
        for (i in 1 until targets.size) {
            assertTrue("Targets not sorted by cost", targets[i - 1].predictedCost <= targets[i].predictedCost)
        }
        val consonant = setOf("Octave (1:2)", "Perfect 5th (2:3)", "Perfect 4th (3:4)", "Major 3rd (4:5)")
        assertTrue("Best target must be consonant: ${targets[0].ratioLabel}", targets[0].ratioLabel in consonant)
        val p5 = targets.first { it.ratioLabel == "Perfect 5th (2:3)" }
        val unison = targets.first { it.ratioLabel == "Unison (1:1)" }
        val m2 = targets.first { it.ratioLabel == "Minor 2nd" }
        assertEquals(base * 2.0 / 3.0, p5.targetHz, 0.01)
        assertTrue("Consonant 5th must beat minor 2nd", p5.predictedCost < m2.predictedCost)
        assertTrue("Unison must carry warble-risk penalty above the 5th", unison.predictedCost > p5.predictedCost)
        // Scales linearly with the reference tone.
        val scaled = AcousticEngine.suggestHarmonicTargets(440.0)
        val scaledP5 = scaled.first { it.ratioLabel == "Perfect 5th (2:3)" }
        assertEquals(440.0 * 2.0 / 3.0, scaledP5.targetHz, 0.01)
    }

    // 7. Sanity: silent/short input returns the silent snapshot.
    @Test
    fun shortInputIsSilent() {
        val r = AcousticEngine.analyze(toneWave(0.01), sr)
        assertEquals("Silent", r.intervalLabel)
        assertEquals(0.0, r.dissonanceScore, 1e-9)
    }

    // 8. A-weighting and Plomp-Levelt spot checks (reference constants).
    @Test
    fun perceptualPrimitives() {
        // A-weighting is ~0 dB near 1 kHz and negative elsewhere.
        assertTrue(kotlin.math.abs(AcousticEngine.aWeightDb(1000.0)) < 0.2)
        assertTrue(AcousticEngine.aWeightDb(60.0) < -20.0)
        // Plomp-Levelt: major 2nd roughness > perfect 4th roughness at equal amplitudes.
        val m2 = AcousticEngine.plompLevelt(440.0, 495.0)
        val p4 = AcousticEngine.plompLevelt(440.0, 586.67)
        assertTrue("Major 2nd ($m2) must exceed Perfect 4th ($p4)", m2 > p4)
        assertTrue(AcousticEngine.isMainsHum(120.4))
        assertFalse(AcousticEngine.isMainsHum(123.0))
    }
}