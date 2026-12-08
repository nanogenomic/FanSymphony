package com.nanogenomic.fansymphony.dsp

import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.ln
import kotlin.math.log10
import kotlin.math.log2
import kotlin.math.max
import kotlin.math.min
import kotlin.math.round
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Pure-Kotlin acoustic analysis engine (portable 1:1 with the macOS Swift
 * `AcousticEngine` and the Python `fansymphony_ingest` reference):
 *
 *  - Radix-2 FFT + periodic Hann window spectrum (A-weighted dBA).
 *  - Walk-based prominence peak detection with quadratic interpolation.
 *  - Sliding-RMS modulation envelope + 0.3..28 Hz beat spectrum.
 *  - Plomp-Levelt perceptual dissonance with audibility weighting and
 *    60/120/180/240 Hz mains-hum tagging (non-saturating).
 *  - 5-Band Warble Radar (slow 0.3..12 Hz warble per rack frequency range).
 *  - Musical note mapping + harmonic-target solver.
 *
 * No `android.*` imports: fully JVM unit-testable.
 */

data class TonalPeak(
    val freqHz: Double,
    val levelDb: Double,
    val levelDba: Double,
    val snrDb: Double,
    val inferredBladeCount: Int?,
    val inferredRpm: Double?,
    val sourceHint: String
)

data class BeatPeak(
    val freqHz: Double,
    val periodSec: Double,
    val modDepthPct: Double,
    val prominenceDb: Double,
    val bandLabel: String
)

data class WarbleBandMetric(
    val label: String,
    val lowHz: Double,
    val highHz: Double,
    val warbleHz: Double,
    val modDepthPct: Double,
    val swingDb: Double,
    val carrierHz: Double,
    val peakDba: Double
)

data class HarmonicTarget(
    val ratioLabel: String,
    val ratio: Double,
    val targetHz: Double,
    val predictedCost: Double
)

data class AcousticSnapshot(
    val timestamp: Double,
    val sampleRate: Double,
    val durationSec: Double,
    val splDba: Double,
    val rmsLinear: Double,
    val dominantBeatHz: Double,
    val dominantBeatPeriodSec: Double,
    val dominantBeatDepthPct: Double,
    val beatSwingDb: Double,
    val narrowbandBeatHz: Double,
    val narrowbandSwingDb: Double,
    val dissonanceScore: Double,
    val intervalLabel: String,
    val compositeCost: Double,
    val topPeaks: List<TonalPeak>,
    val warbleBands: List<WarbleBandMetric>,
    val spectrumBinsHz: List<Double>,
    val spectrumBinsDba: List<Double>
)

private data class BeatResult(
    val beatHz: Double,
    val depthPct: Double,
    val swingDb: Double,
    val peaks: List<BeatPeak>
)

private data class RawPeak(val dba: Double, val db: Double, val snr: Double, val f: Double)

private data class ModPeak(val hz: Double, val pct: Double)

object AcousticEngine {

    // ------------------------------------------------------------------
    // Perceptual primitives (identical constants to Swift/Python)
    // ------------------------------------------------------------------

    /** IEC 61672 A-weighting offset in dB. */
    fun aWeightDb(f: Double): Double {
        val freq = max(f, 1.0)
        val f2 = freq * freq
        val c1 = 12194.0 * 12194.0
        val c2 = 20.6 * 20.6
        val c3 = 107.7 * 107.7
        val c4 = 737.9 * 737.9
        val num = c1 * f2 * f2
        val den = (f2 + c2) * sqrt((f2 + c3) * (f2 + c4)) * (f2 + c1)
        val ra = num / max(den, 1e-30)
        return 20.0 * log10(max(ra, 1e-15)) + 2.0
    }

    /** US mains hum tagging: 60/120/180/240 Hz within +/-1.8 Hz. */
    fun isMainsHum(freqHz: Double): Boolean =
        listOf(60.0, 120.0, 180.0, 240.0).any { abs(freqHz - it) <= 1.8 }

    /** Audibility gate so quiet tones never saturate the dissonance score. */
    fun audibilityWeight(levelDba: Double): Double {
        val x = max(0.08, min(1.0, (levelDba + 84.0) / 36.0))
        return Math.pow(x, 1.35)
    }

    /** Log-Gaussian kernel weighting audible beat rates (0.3..25 Hz). */
    fun beatFreqKernel(df: Double): Double {
        if (df < 0.3 || df > 25.0) return 0.0
        val z = ln(max(df, 0.5) / 5.0)
        return exp(-(z * z) / 1.4)
    }

    /** Plomp-Levelt roughness for a tone pair, amplitude-weighted. */
    fun plompLevelt(f1: Double, f2: Double, a1: Double = 1.0, a2: Double = 1.0): Double {
        val fMin = min(f1, f2)
        if (fMin <= 20.0) return 0.0
        val df = abs(f2 - f1)
        val s = 0.24 / (0.021 * fMin + 19.0)
        return max(0.0, min(a1, a2) * (exp(-3.5 * s * df) - exp(-5.75 * s * df)))
    }

    /** Musical interval classifier used for the interval badge. */
    fun classifyInterval(f0: Double, f1: Double): String {
        val fLo = min(f0, f1)
        val fHi = max(f0, f1)
        val df = fHi - fLo
        val r = fHi / max(fLo, 1.0)
        return when {
            df <= 25.0 || r < 1.03 -> String.format("Unison Beat (%.1f Hz @ %.0f/%.0fHz)", df, fLo, fHi)
            r < 1.09 -> "Minor 2nd (dissonant)"
            r < 1.16 -> "Major 2nd (9:8)"
            r < 1.225 -> "Minor 3rd (6:5)"
            r < 1.295 -> "Major 3rd (4:5)"
            r < 1.38 -> "Perfect 4th (3:4)"
            r < 1.46 -> "Tritone"
            r < 1.56 -> "Perfect 5th (2:3)"
            r < 1.72 -> "6th"
            r < 1.92 -> "7th"
            r <= 2.08 -> "Octave (1:2)"
            else -> String.format("Wide (%.2fx)", r)
        }
    }

    private val NOTE_NAMES = arrayOf("C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B")

    /** Musical note mapper, e.g. 130.81 Hz -> "C3 +4c". */
    fun musicalNote(forHz: Double): String {
        if (forHz <= 15.0 || forHz.isInfinite() || forHz.isNaN()) return "--"
        val midi = 69.0 + 12.0 * log2(forHz / 440.0)
        val mRound = Math.round(midi).toInt()
        val cents = Math.round((midi - mRound) * 100.0).toInt()
        val idx = ((mRound % 12) + 12) % 12
        val oct = (mRound / 12) - 1
        return String.format("%s%d %+dc", NOTE_NAMES[idx], oct, cents)
    }

    // ------------------------------------------------------------------
    // Harmonic-target solver
    // ------------------------------------------------------------------

    private data class RatioCandidate(val label: String, val ratio: Double, val unisonRisk: Double)

    private val HARMONIC_CANDIDATES = listOf(
        RatioCandidate("Octave (1:2)", 0.5, 0.0),
        RatioCandidate("Perfect 5th (2:3)", 2.0 / 3.0, 0.0),
        RatioCandidate("Perfect 4th (3:4)", 0.75, 0.0),
        RatioCandidate("Major 3rd (4:5)", 0.8, 0.0),
        RatioCandidate("Unison (1:1)", 1.0, 0.15), // slow-warble risk when two fans nearly merge
        RatioCandidate("Major 2nd (9:8)", 8.0 / 9.0, 0.0),
        RatioCandidate("Minor 2nd", 16.0 / 15.0, 0.0)
    )

    /**
     * Suggests consonant retarget frequencies for a second fan relative to a
     * reference tone: Plomp-Levelt roughness + audible beat-rate penalty +
     * unison warble risk. Sorted best-first.
     */
    fun suggestHarmonicTargets(referenceHz: Double, maxTargets: Int = HARMONIC_CANDIDATES.size): List<HarmonicTarget> {
        require(referenceHz > 20.0) { "referenceHz must be > 20" }
        val out = HARMONIC_CANDIDATES.map { c ->
            val targetHz = referenceHz * c.ratio
            val df = abs(targetHz - referenceHz)
            val rough = plompLevelt(referenceHz, targetHz)
            val beat = 0.28 * beatFreqKernel(df)
            HarmonicTarget(c.label, c.ratio, targetHz, rough + beat + c.unisonRisk)
        }
        return out.sortedBy { it.predictedCost }.take(maxTargets)
    }

    // ------------------------------------------------------------------
    // Radix-2 FFT (iterative, in-place, power-of-two length)
    // ------------------------------------------------------------------

    internal fun fft(re: DoubleArray, im: DoubleArray) {
        val n = re.size
        require(im.size == n && n > 0 && n and (n - 1) == 0) { "FFT length must be a power of two" }
        var j = 0
        for (i in 1 until n) {
            var bit = n shr 1
            while (j and bit != 0) {
                j = j xor bit
                bit = bit shr 1
            }
            j = j or bit
            if (i < j) {
                var t = re[i]; re[i] = re[j]; re[j] = t
                t = im[i]; im[i] = im[j]; im[j] = t
            }
        }
        var len = 2
        while (len <= n) {
            val ang = -2.0 * Math.PI / len
            val wr = cos(ang)
            val wi = sin(ang)
            val half = len / 2
            var i = 0
            while (i < n) {
                var curR = 1.0
                var curI = 0.0
                for (k in 0 until half) {
                    val ur = re[i + k]; val ui = im[i + k]
                    val vr = re[i + k + half]; val vi = im[i + k + half]
                    val tr = curR * vr - curI * vi
                    val ti = curR * vi + curI * vr
                    re[i + k] = ur + tr; im[i + k] = ui + ti
                    re[i + k + half] = ur - tr; im[i + k + half] = ui - ti
                    val nR = curR * wr - curI * wi
                    curI = curR * wi + curI * wr
                    curR = nR
                }
                i += len
            }
            len = len shl 1
        }
    }

    internal fun ifft(re: DoubleArray, im: DoubleArray) {
        for (i in im.indices) im[i] = -im[i]
        fft(re, im)
        val scale = 1.0 / re.size
        for (i in re.indices) {
            re[i] *= scale
            im[i] = -im[i] * scale
        }
    }

    internal fun nextPow2(n: Int): Int {
        var p = 1
        while (p < n) p = p shl 1
        return p
    }

    // ------------------------------------------------------------------
    // Main analysis entry point (pure JVM)
    // ------------------------------------------------------------------

    fun analyze(samples: FloatArray, sampleRate: Int = 48000): AcousticSnapshot {
        val sr = max(sampleRate, 8000).toDouble()
        val nRaw = samples.size
        val dur = nRaw / sr
        if (nRaw < 4096) {
            return AcousticSnapshot(
                timestamp = System.currentTimeMillis() / 1000.0,
                sampleRate = sr, durationSec = dur, splDba = -120.0, rmsLinear = 0.0,
                dominantBeatHz = 0.0, dominantBeatPeriodSec = 0.0, dominantBeatDepthPct = 0.0,
                beatSwingDb = 0.0, narrowbandBeatHz = 0.0, narrowbandSwingDb = 0.0,
                dissonanceScore = 0.0, intervalLabel = "Silent", compositeCost = 0.0,
                topPeaks = emptyList(), warbleBands = emptyList(),
                spectrumBinsHz = emptyList(), spectrumBinsDba = emptyList()
            )
        }

        // Trim 0.25 s edges on long clips, remove DC.
        val trim = if (nRaw > sr * 4.0) (sr * 0.25).toInt() else 0
        val count = nRaw - 2 * trim
        val x = DoubleArray(count)
        var meanVal = 0.0
        for (i in 0 until count) meanVal += samples[trim + i]
        meanVal /= count
        var rmsSq = 0.0
        for (i in 0 until count) {
            x[i] = samples[trim + i] - meanVal
            rmsSq += x[i] * x[i]
        }
        val rmsLin = sqrt(rmsSq / count)

        // Hann window + zero-padded radix-2 FFT (capped at 2^19).
        val win = DoubleArray(count)
        for (i in 0 until count) {
            win[i] = if (count <= 1) 1.0 else 0.5 - 0.5 * cos(2.0 * Math.PI * i / (count - 1))
        }
        var sumW = 0.0
        for (w in win) sumW += w
        val normDiv = max(sumW, 1.0)

        var log2n = ceil(log2(count.toDouble())).toInt()
        log2n = max(12, min(19, log2n))
        val fftN = 1 shl log2n
        val halfN = fftN / 2
        val df = sr / fftN

        val re = DoubleArray(fftN)
        val im = DoubleArray(fftN)
        for (i in 0 until count) re[i] = x[i] * win[i]
        fft(re, im)

        val dbArr = DoubleArray(halfN) { -140.0 }
        val dbaArr = DoubleArray(halfN) { -140.0 }
        for (k in 1 until halfN) {
            val f = k * df
            val mag = sqrt(re[k] * re[k] + im[k] * im[k])
            val amp = mag / normDiv
            val db = 20.0 * log10(max(amp, 1e-12))
            dbArr[k] = db
            dbaArr[k] = db + aWeightDb(f)
        }

        // A-weighted SPL across 30..16000 Hz.
        var aLinSqSum = 0.0
        for (k in 1 until halfN) {
            val f = k * df
            if (f in 30.0..16000.0) {
                val lin = Math.pow(10.0, dbaArr[k] / 20.0)
                aLinSqSum += lin * lin
            }
        }
        val splDba = 20.0 * log10(max(sqrt(0.5 * aLinSqSum), 1e-12))

        // 40..3600 Hz sub-band with median SNR floor + prominence peak detection.
        var kStart = 1
        var kEnd = halfN - 1
        for (k in 1 until halfN) {
            val f = k * df
            if (f >= 40.0) { kStart = k; break }
        }
        for (k in halfN - 1 downTo 1) {
            val f = k * df
            if (f <= 3600.0) { kEnd = k; break }
        }
        val subN = kEnd - kStart + 1
        val fSub = DoubleArray(subN)
        val dbSub = DoubleArray(subN)
        val dbaSub = DoubleArray(subN)
        for (i in 0 until subN) {
            val k = kStart + i
            fSub[i] = k * df
            dbSub[i] = dbArr[k]
            dbaSub[i] = dbaArr[k]
        }
        val medBins = max(5, (round(20.0 / df).toInt()) or 1)
        val floorSub = medianFilter(dbSub, medBins)
        val snrSub = DoubleArray(subN) { dbSub[it] - floorSub[it] }

        val dist = max(2, round(1.0 / df).toInt())
        val promSpan = max(dist * 4, round(0.3 / df).toInt())
        val peaksRaw = ArrayList<RawPeak>()
        for (k in 1 until subN - 1) {
            if (snrSub[k] < 7.0) continue
            var locL = -1e9
            for (i in max(0, k - dist) until k) locL = max(locL, dbSub[i])
            var locR = -1e9
            for (i in k + 1 until min(subN, k + 1 + dist)) locR = max(locR, dbSub[i])
            if (dbSub[k] < locL || dbSub[k] <= locR) continue
            if (prominenceAt(dbSub, k, promSpan) < 5.5) continue
            val a = dbSub[k - 1]; val b = dbSub[k]; val c = dbSub[k + 1]
            val denom = a - 2.0 * b + c
            val delta = if (abs(denom) > 1e-12) max(-0.5, min(0.5, 0.5 * (a - c) / denom)) else 0.0
            peaksRaw += RawPeak(dbaSub[k], dbSub[k], snrSub[k], fSub[k] + delta * df)
        }
        peaksRaw.sortByDescending { it.db }
        val topPeaks = peaksRaw.take(16).map { p ->
            val blades = inferBladeCount(p.f, fSub, dbSub, floorSub)
            val rpm = blades?.let { p.f / it * 60.0 }
            val hint = if (isMainsHum(p.f)) {
                "Mains Hum (${round(p.f / 60.0).toInt() * 60}Hz)"
            } else if (blades != null) {
                "Fan Blade ($blades)b"
            } else {
                "Tonal Peak"
            }
            TonalPeak(p.f, p.db, p.dba, p.snr, blades, rpm, hint)
        }

        // Broadband + narrowband beat envelopes.
        val broad = beatAnalysis(x, sr.toInt(), 50.0, 4000.0, "Broadband (50-4000 Hz)", aWeight = true)
        val narrow = if (topPeaks.isNotEmpty()) {
            val fTop = topPeaks[0].freqHz
            beatAnalysis(x, sr.toInt(), max(30.0, fTop - 25.0), min(sr * 0.45, fTop + 25.0), "Narrow", aWeight = false)
        } else {
            broad
        }
        val useNarrow = narrow.depthPct >= max(8.0, broad.depthPct * 1.4)
        val domBeatHz = if (useNarrow) narrow.beatHz else broad.beatHz
        val domDepth = if (useNarrow) narrow.depthPct else broad.depthPct
        val domPeriod = if (domBeatHz > 0.05) 1.0 / domBeatHz else 0.0
        val domSwing = max(broad.swingDb, narrow.swingDb)

        // 5-Band Warble Radar (slow 0.3..12 Hz warble per rack frequency range).
        val warbleDefs = listOf(
            Triple(90.0, 180.0, "Low Case (90-180)"),
            Triple(180.0, 320.0, "Mid Case (180-320)"),
            Triple(320.0, 520.0, "TT / Upper (320-520)"),
            Triple(520.0, 900.0, "Harmonics (520-900)"),
            Triple(900.0, 1800.0, "CPU / PSU (900-1800)")
        )
        val warbleBands = warbleDefs.map { (wLo, wHi, wLbl) ->
            val res = beatAnalysis(x, sr.toInt(), wLo, wHi, wLbl, aWeight = false)
            var slowHz = res.beatHz
            var slowMod = res.depthPct
            val slowPk = res.peaks.firstOrNull { it.freqHz >= 0.3 && it.freqHz <= 12.0 }
            if (slowPk != null) {
                slowHz = slowPk.freqHz
                slowMod = slowPk.modDepthPct
            }
            val kLo = max(1, ceil(wLo / df).toInt())
            val kHi = min(halfN - 1, floor(wHi / df).toInt())
            var bestK = kLo
            var bestDba = -140.0
            for (kk in kLo..kHi) {
                if (dbaArr[kk] > bestDba) {
                    bestDba = dbaArr[kk]
                    bestK = kk
                }
            }
            WarbleBandMetric(
                label = wLbl, lowHz = wLo, highHz = wHi,
                warbleHz = slowHz, modDepthPct = slowMod, swingDb = res.swingDb,
                carrierHz = bestK * df, peakDba = bestDba
            )
        }

        // Perceptual Plomp-Levelt + audibility-weighted beat roughness.
        val (dissonance, intervalLbl) = computeDissonanceAndInterval(topPeaks, domBeatHz, domDepth, splDba)

        // Downsampled UI spectrum bins (50..2500 Hz, ~420 points, bin max).
        val targetBins = 420
        val fMin = 50.0
        val fMax = 2500.0
        val binsPer = max(1.0, (fMax - fMin) / targetBins)
        val specHz = ArrayList<Double>(targetBins)
        val specDba = ArrayList<Double>(targetBins)
        var bin = 0
        var acc = -140.0
        var binEnd = fMin + binsPer
        for (k in 1 until halfN) {
            val f = k * df
            if (f < fMin) continue
            if (f > fMax) break
            while (f > binEnd && bin < targetBins - 1) {
                specHz += fMin + (bin + 0.5) * binsPer
                specDba += acc
                bin++
                acc = -140.0
                binEnd += binsPer
            }
            acc = max(acc, dbaArr[k])
        }
        while (bin < targetBins - 1) {
            specHz += fMin + (bin + 0.5) * binsPer
            specDba += acc
            bin++
            acc = -140.0
        }
        specHz += fMax
        specDba += acc

        val cost = 0.40 * max(0.0, splDba + 90.0) + 0.35 * dissonance + 0.25 * min(100.0, domSwing * 4.0)

        return AcousticSnapshot(
            timestamp = System.currentTimeMillis() / 1000.0,
            sampleRate = sr, durationSec = dur, splDba = splDba, rmsLinear = rmsLin,
            dominantBeatHz = domBeatHz, dominantBeatPeriodSec = domPeriod,
            dominantBeatDepthPct = domDepth, beatSwingDb = broad.swingDb,
            narrowbandBeatHz = narrow.beatHz, narrowbandSwingDb = narrow.swingDb,
            dissonanceScore = dissonance, intervalLabel = intervalLbl, compositeCost = cost,
            topPeaks = topPeaks, warbleBands = warbleBands,
            spectrumBinsHz = specHz, spectrumBinsDba = specDba
        )
    }

    // ------------------------------------------------------------------
    // Internals
    // ------------------------------------------------------------------

    private fun medianFilter(a: DoubleArray, size: Int): DoubleArray {
        val h = size / 2
        val out = DoubleArray(a.size)
        val window = DoubleArray(size)
        for (i in a.indices) {
            var n = 0
            for (j in max(0, i - h) until min(a.size, i + h + 1)) window[n++] = a[j]
            val tmp = window.copyOf(n)
            tmp.sort()
            out[i] = tmp[n / 2]
        }
        return out
    }

    /**
     * Walk-based prominence: distance to the shallowest valley before hitting
     * a higher peak on either side (capped at [maxSpan] bins). Rejects
     * Hann-window leakage sidelobes next to strong tones.
     */
    private fun prominenceAt(db: DoubleArray, k: Int, maxSpan: Int): Double {
        val val_ = db[k]
        var minL = val_
        var i = k - 1
        while (i >= 0 && (k - i) <= maxSpan) {
            if (db[i] >= val_) break
            if (db[i] < minL) minL = db[i]
            i--
        }
        var minR = val_
        var j = k + 1
        while (j < db.size && (j - k) <= maxSpan) {
            if (db[j] >= val_) break
            if (db[j] < minR) minR = db[j]
            j++
        }
        return val_ - max(minL, minR)
    }

    /** Harmonic-comb blade inference from harmonic energy in the sub-band. */
    private fun inferBladeCount(freqHz: Double, fSub: DoubleArray, dbSub: DoubleArray, floorSub: DoubleArray): Int? {
        if (isMainsHum(freqHz)) return null
        val dfLocal = if (fSub.size > 1) fSub[1] - fSub[0] else 1.0
        if (dfLocal <= 0.0) return null
        for (blades in intArrayOf(7, 5, 9, 4, 11)) {
            var evidence = 0
            for (mult in intArrayOf(2, 3)) {
                val fH = freqHz * mult
                val k = ((fH - fSub[0]) / dfLocal).roundToInt()
                if (k in 1 until dbSub.size - 1 && dbSub[k] - floorSub[k] >= 5.0) evidence++
            }
            if (evidence >= 2) return blades
        }
        return null
    }

    /**
     * Sliding-RMS modulation envelope -> modulation spectrum -> dominant slow
     * beat. Mirrors the Hilbert+decimate reference with a pure-Kotlin windowed
     * RMS envelope at 200 Hz (480-sample window, 240-sample hop).
     */
    private fun beatAnalysis(x: DoubleArray, sr: Int, fLo: Double, fHi: Double, label: String, aWeight: Boolean = false): BeatResult {
        val empty = BeatResult(0.0, 0.0, 0.0, emptyList())
        val n = x.size
        if (n < sr / 2 || fHi <= fLo + 2.0 || fHi >= sr * 0.48) return empty

        // Ideal bandpass via FFT masking.
        val m = nextPow2(n)
        val re = DoubleArray(m)
        val im = DoubleArray(m)
        System.arraycopy(x, 0, re, 0, n)
        fft(re, im)
        val lo = max(20.0, fLo)
        for (k in 0 until m) {
            val f = abs(if (k <= m / 2) k * sr.toDouble() / m else (k - m) * sr.toDouble() / m)
            val keep = f >= lo && f <= fHi
            if (!keep) {
                re[k] = 0.0; im[k] = 0.0
            } else if (aWeight && f >= 30.0) {
                val g = Math.pow(10.0, aWeightDb(f) / 20.0)
                re[k] *= g; im[k] *= g
            }
        }
        ifft(re, im)

        // Sliding-RMS envelope, edge-trimmed like the reference (min(n/10, sr/10)).
        val win = 480
        val hop = 240
        val edge = min(n / 10, sr / 10)
        val envCount = (n - 2 * edge - win) / hop + 1
        if (envCount < 32) return empty
        val env = DoubleArray(envCount)
        val half = win / 2
        for (i in 0 until envCount) {
            val c = edge + half + i * hop
            var sq = 0.0
            for (j in c - half until c + half) sq += re[j] * re[j]
            env[i] = sqrt(max(sq / win, 1e-24))
        }
        val srE = sr / 240.0
        var em = 0.0
        for (v in env) em += v
        em = max(em / envCount, 1e-12)
        if (em < 1e-8) return empty

        val envDb = DoubleArray(envCount) { 20.0 * log10(max(env[it], 1e-12)) }
        val sortedEnv = envDb.copyOf().also { it.sort() }
        fun pctl(p: Double): Double = sortedEnv[min(sortedEnv.size - 1, round(p / 100.0 * (sortedEnv.size - 1)).toInt())]
        val swingDb = pctl(95.0) - pctl(5.0)

        // Modulation spectrum.
        val eac = DoubleArray(envCount) { env[it] - em }
        val wWin = DoubleArray(envCount) {
            if (envCount <= 1) 1.0 else 0.5 - 0.5 * cos(2.0 * Math.PI * it / (envCount - 1))
        }
        var sumW = 0.0
        for (w in wWin) sumW += w
        val ne = max(1024, nextPow2(envCount))
        val mRe = DoubleArray(ne)
        val mIm = DoubleArray(ne)
        for (i in 0 until envCount) mRe[i] = eac[i] * wWin[i]
        fft(mRe, mIm)
        val halfE = ne / 2
        val dfE = srE / ne
        val modPct = DoubleArray(halfE) { k ->
            val mag = sqrt(mRe[k] * mRe[k] + mIm[k] * mIm[k])
            2.0 * mag / (max(sumW, 1.0) * em) * 100.0
        }

        // 0.4..28 Hz modulation band.
        val kLoE = max(1, ceil(0.4 / dfE).toInt())
        val kHiE = min(halfE - 2, floor(28.0 / dfE).toInt())
        if (kHiE - kLoE < 4) return BeatResult(0.0, 0.0, swingDb, emptyList())
        var floorPct = 0.0
        val band = DoubleArray(kHiE - kLoE + 1) { k -> modPct[kLoE + k] }
        band.sort()
        floorPct = max(band[band.size / 2], 0.05)
        val distE = max(1, round(0.3 / dfE).toInt())
        val modPeaks = ArrayList<ModPeak>()
        for (k in kLoE..kHiE) {
            val v = modPct[k]
            if (v < floorPct * 1.5 || v < floorPct + 0.8) continue
            var locL = -1.0
            for (i in max(kLoE, k - distE) until k) locL = max(locL, modPct[i])
            var locR = -1.0
            for (i in k + 1 until min(halfE, k + 1 + distE)) locR = max(locR, modPct[i])
            if (v < locL || v <= locR) continue
            val a = modPct[k - 1]; val b = modPct[k]; val c = modPct[k + 1]
            val denom = a - 2.0 * b + c
            val delta = if (abs(denom) > 1e-12) max(-0.5, min(0.5, 0.5 * (a - c) / denom)) else 0.0
            modPeaks += ModPeak((k + delta) * dfE, v)
        }
        modPeaks.sortByDescending { it.pct }
        if (modPeaks.isEmpty()) return BeatResult(0.0, 0.0, swingDb, emptyList())
        val best = modPeaks[0]
        val beatPeaks = modPeaks.take(6).map {
            BeatPeak(
                freqHz = it.hz,
                periodSec = if (it.hz > 0.05) 1.0 / it.hz else 0.0,
                modDepthPct = it.pct,
                prominenceDb = 20.0 * log10(max(it.pct / floorPct, 1.0)),
                bandLabel = label
            )
        }
        return BeatResult(best.hz, best.pct, swingDb, beatPeaks)
    }

    /**
     * Non-saturating perceptual dissonance: amplitude-weighted Plomp-Levelt +
     * audible beat-rate kernel over all tonal peak pairs, mains-pair damping,
     * plus dominant-warble contribution. Identical math to the Python/Swift
     * references.
     */
    private fun computeDissonanceAndInterval(
        peaks: List<TonalPeak>,
        domBeatHz: Double,
        domDepth: Double,
        splDba: Double
    ): Pair<Double, String> {
        var diss = 0.0
        var intervalLbl = if (peaks.isNotEmpty()) "Clean Single Tone" else "Quiet"
        if (peaks.isNotEmpty()) {
            val maxDba = peaks[0].levelDba
            val rels = peaks.map { Math.pow(10.0, (it.levelDba - maxDba) / 20.0) }
            val auds = peaks.map { audibilityWeight(it.levelDba) }
            val mains = peaks.map { isMainsHum(it.freqHz) }
            var worstI = 0
            var worstJ = -1
            var worstCost = 0.0
            for (i in peaks.indices) {
                for (j in i + 1 until peaks.size) {
                    if (mains[i] && mains[j]) continue
                    val fi = peaks[i].freqHz
                    val fj = peaks[j].freqHz
                    val ai = rels[i] * auds[i]
                    val aj = rels[j] * auds[j]
                    val d = plompLevelt(fi, fj, ai, aj)
                    val dfP = abs(fi - fj)
                    var pairCost = d + 0.28 * min(ai, aj) * beatFreqKernel(dfP)
                    if (mains[i] || mains[j]) pairCost *= 0.15
                    diss += pairCost
                    val ratio = max(fi, fj) / max(min(fi, fj), 1.0)
                    val isExactHarmonic = (abs(ratio - 2.0) < 0.015 || abs(ratio - 3.0) < 0.015) && dfP > 25.0
                    if (!isExactHarmonic && !(mains[i] || mains[j]) && pairCost > worstCost) {
                        worstCost = pairCost
                        worstI = i
                        worstJ = j
                    }
                }
            }
            val audRoom = max(0.15, min(1.0, (splDba + 72.0) / 28.0))
            if (domBeatHz in 0.4..20.0 && domDepth >= 12.0) {
                diss += 0.0035 * domDepth * audRoom
            }
            if (worstJ > 0 && worstCost >= 0.045) {
                intervalLbl = classifyInterval(peaks[worstI].freqHz, peaks[worstJ].freqHz)
            } else {
                val nonMains = peaks.filterNot { isMainsHum(it.freqHz) }
                if (nonMains.size >= 2) {
                    val f0 = nonMains[0].freqHz
                    for (p in nonMains.drop(1)) {
                        val ratio = max(p.freqHz, f0) / max(min(p.freqHz, f0), 1.0)
                        if (abs(ratio - 2.0) < 0.015 || abs(ratio - 3.0) < 0.015) continue
                        intervalLbl = classifyInterval(f0, p.freqHz)
                        break
                    }
                } else if (nonMains.isNotEmpty()) {
                    intervalLbl = "Clean Single Tone"
                } else {
                    intervalLbl = "Mains Hum Only"
                }
            }
        }
        val score = 100.0 * (1.0 - exp(-max(0.0, diss) / 0.42))
        return Pair(score, intervalLbl)
    }

    /**
     * FFT-mask bandpass (click-to-solo listener): keeps [lowHz, highHz],
     * applies [gainBoost], returns time-domain samples.
     */
    fun bandpassFilter(samples: FloatArray, sampleRate: Int = 48000, lowHz: Double, highHz: Double, gainBoost: Double = 4.0): FloatArray {
        val n = samples.size
        if (n < 1024) return FloatArray(0)
        val m = max(1024, nextPow2(n))
        val re = DoubleArray(m)
        val im = DoubleArray(m)
        for (i in 0 until n) re[i] = samples[i].toDouble()
        fft(re, im)
        val sr = sampleRate.toDouble()
        for (k in 0 until m) {
            val f = abs(if (k <= m / 2) k * sr / m else (k - m) * sr / m)
            if (f < lowHz || f > highHz) {
                re[k] = 0.0; im[k] = 0.0
            } else {
                re[k] *= gainBoost; im[k] *= gainBoost
            }
        }
        ifft(re, im)
        val out = FloatArray(n)
        for (i in 0 until n) out[i] = re[i].toFloat()
        return out
    }
}