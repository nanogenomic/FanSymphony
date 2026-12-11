import Accelerate
import Foundation

public struct TonalPeak: Codable, Hashable, Identifiable {
    public var id: String { String(format: "%.2f", freqHz) }
    public let freqHz: Double
    public let levelDb: Double
    public let levelDba: Double
    public let snrDb: Double
    public let inferredBladeCount: Int?
    public let inferredRpm: Double?
    public let sourceHint: String
}

public struct BeatPeak: Codable, Hashable, Identifiable {
    public var id: String { String(format: "%.3f-%@", freqHz, bandLabel) }
    public let freqHz: Double
    public let periodSec: Double
    public let modDepthPct: Double
    public let prominenceDb: Double
    public let bandLabel: String
}

public struct InterferenceBeat: Codable, Hashable {
    public let beatHz: Double
    public let swingDb: Double
    public let modDepthPct: Double
    public let carrierHz: Double
    public let f1Hz: Double?
    public let f2Hz: Double?
    public let source1: String
    public let source2: String
    public let bandLabel: String
}

public struct WarbleBandMetric: Codable, Hashable, Identifiable {
    public var id: String { label }
    public let label: String
    public let lowHz: Double
    public let highHz: Double
    public let warbleHz: Double
    public let modDepthPct: Double
    public let swingDb: Double
    public let carrierHz: Double
    public let peakDba: Double
}

public struct AcousticSnapshot: Codable {
    public let timestamp: Double
    public let sampleRate: Double
    public let durationSec: Double
    public let splDba: Double
    public let rmsLinear: Double
    public let dominantBeatHz: Double
    public let dominantBeatPeriodSec: Double
    public let dominantBeatDepthPct: Double
    public let beatSwingDb: Double
    public let narrowbandBeatHz: Double
    public let narrowbandSwingDb: Double
    public let dissonanceScore: Double
    public let intervalLabel: String
    public let compositeCost: Double
    public let dominantInterference: InterferenceBeat?
    public let topPeaks: [TonalPeak]
    public let beatSpectrum: [BeatPeak]
    public let warbleBands: [WarbleBandMetric]
    public let spectrumBinsHz: [Double]
    public let spectrumBinsDba: [Double]
    public let beatBinsHz: [Double]
    public let beatBinsDepthPct: [Double]
    public let hfWhineScore: Double
    public let hfPeakHz: Double?
    public let hfPeakSnrDb: Double
    public let spectralFlatness: Double
    public let spectrumFullBinsHz: [Double]
    public let spectrumFullBinsDba: [Double]
}

public enum WarbleHuntMode: String, Codable, CaseIterable {
    case lowMid
    case fullSpectrum
    case alphaBetaHF
}

public struct RoomClashDiagnosis: Codable, Hashable {
    public let severity: String
    public let headline: String
    public let detail: String
    public let recommendedTarget: String
    public let worstBand: String
    public let worstSwingDb: Double
    public let hfWhineScore: Double
}

public struct ChordHarmonySummary: Codable, Hashable {
    public let score: Double
    public let label: String
    public let isMajorConsonant: Bool
}

public struct ZoneAcousticAssessment: Codable, Hashable {
    public let zoneName: String
    public let isQuietMaxCool: Bool
    public let recommendedMinDuty: Int
    public let recommendedTargetDuty: Int
    public let deltaDbaAcrossSweep: Double
    public let zonePeakMaxDba: Double?
    public let referenceLoudZoneDeltaDba: Double?
    public let reason: String
}

public struct CalibrationStep: Codable, Hashable, Identifiable {
    public var id: String { "\(host)-\(pwm)" }
    public let host: String
    public let pwm: Int
    public let rpm: Double?
    public let psu0Rpm: Double?
    public let psu1Rpm: Double?
    public let tctlC: Double?
    public let splDba: Double
    public let dissonance: Double
    public let dominantBpfHz: Double?
    public let bpfLevelDba: Double?
    public let resonanceExcessDb: Double
}

public struct AcousticFingerprint: Codable {
    public let host: String
    public let inferredBladeCount: Int
    public let pwmToRpm: [[Double]]      // [[pwm, rpm], ...]
    public let pwmToDba: [[Double]]      // [[pwm, dba], ...]
    public let pwmToBpfHz: [[Double]]    // [[pwm, bpfHz], ...]
    public let resonantPwms: [Int]
    public let staticBackgroundPeaksHz: [Double]
    public let steps: [CalibrationStep]
}

public struct ChordCandidate: Codable, Hashable, Identifiable {
    public var id: String { "\(alphaPwm)-\(betaPwm)" }
    public let alphaPwm: Int
    public let betaPwm: Int
    public let alphaEstRpm: Double
    public let betaEstRpm: Double
    public let ratioLabel: String
    public let predictedCost: Double
    public let predictedDissonance: Double
    public let predictedBeatHz: Double
    public var measuredDba: Double?
    public var measuredDissonance: Double?
    public var measuredBeatHz: Double?
    public var measuredSwingDb: Double?
    public var measuredCost: Double?
    public let note: String

    public var effectiveCost: Double { measuredCost ?? predictedCost }
}

public struct CurveRungPlan: Codable, Hashable, Identifiable {
    public var id: Int { tempC }
    public let tempC: Int
    public let alphaTempC: Int
    public let alphaPwm: Int
    public let betaPwm: Int
    public let alphaEstRpm: Double
    public let betaEstRpm: Double
    public let ratioLabel: String
    public let controllableCost: Double
    public let note: String
}

public struct SynthesizedCurves: Codable {
    public let alphaCurve: String
    public let betaCurve: String
    public let harmonicRatios: String
    public let avoidRpmBandsAlpha: String
    public let avoidRpmBandsBeta: String
    public let caseCurve: String
    public let alphaEmergencyC: Int
    public let avoidedStaticHz: [Double]
    public let avoidedResonantAlpha: [Int]
    public let avoidedResonantBeta: [Int]
    public let rungs: [CurveRungPlan]
}

public struct DeltaTTCandidate: Identifiable, Codable {
    public var id: String { "\(z0)_\(z1)" }
    public let z0: Int
    public let z1: Int
    public let predictedFans: [String: Double]
    public let ttRpms: [Double]
    public let ttDissonance: Double
    public let internalDissonance: Double
    public let intervalSummary: String
    public let predictedCost: Double
    public var measuredDba: Double?
    public var measuredBeatHz: Double?
    public var measuredSwingDb: Double?
    public var measuredTTDiss: Double?
    public var measuredCost: Double?
    public let note: String

    public var effectiveCost: Double { measuredCost ?? predictedCost }
}

public struct ZetaChordCandidate: Identifiable, Codable {
    public var id: String { duties.map(String.init).joined(separator: "_") }
    public let duties: [Int]
    public let baseDuties: [Int]
    public let predictedRpms: [Double]
    public let predictedBpfsHz: [Double]
    public let chordSummary: String
    public let harmonyScore: Double
    public let predictedCost: Double
    public var measuredScore: Double?
    public var measuredSwingDb: Double?
    public var measuredDba: Double?
    public let note: String

    public var effectiveCost: Double { measuredScore ?? predictedCost }
}

public struct FanRpmHint: Codable, Hashable {
    public let label: String
    public let rpm: Double
    public let blades: [Int]
    public let toleranceHz: Double?
    public let toleranceRatio: Double?
    public let priority: Int
    public init(
        label: String,
        rpm: Double,
        blades: [Int] = [7, 5, 9, 11, 4],
        toleranceHz: Double? = nil,
        toleranceRatio: Double? = nil,
        priority: Int = 0
    ) {
        self.label = label
        self.rpm = rpm
        self.blades = blades
        self.toleranceHz = toleranceHz
        self.toleranceRatio = toleranceRatio
        self.priority = priority
    }
}

public final class AcousticEngine {
    public init() {}

    // IEC 61672 A-weighting offset in dB
    public static func aWeightDb(_ f: Double) -> Double {
        let freq = max(f, 1.0)
        let f2 = freq * freq
        let c1 = 12194.0 * 12194.0
        let c2 = 20.6 * 20.6
        let c3 = 107.7 * 107.7
        let c4 = 737.9 * 737.9
        let num = c1 * f2 * f2
        let den = (f2 + c2) * sqrt((f2 + c3) * (f2 + c4)) * (f2 + c1)
        let ra = num / max(den, 1e-30)
        return 20.0 * log10(max(ra, 1e-15)) + 2.0
    }

    public func analyze(
        samples rawSamples: [Float],
        sampleRate: Double = 48_000.0,
        alphaRpmHint: Double? = nil,
        betaRpmHint: Double? = nil,
        psuRpms: [Double] = [],
        extraFanHints: [FanRpmHint] = []
    ) -> AcousticSnapshot {
        let nRaw = rawSamples.count
        let dur = Double(nRaw) / max(sampleRate, 1.0)
        guard nRaw >= 4096 else {
            return AcousticSnapshot(
                timestamp: Date().timeIntervalSince1970,
                sampleRate: sampleRate,
                durationSec: dur,
                splDba: -120,
                rmsLinear: 0,
                dominantBeatHz: 0,
                dominantBeatPeriodSec: 0,
                dominantBeatDepthPct: 0,
                beatSwingDb: 0,
                narrowbandBeatHz: 0,
                narrowbandSwingDb: 0,
                dissonanceScore: 0,
                intervalLabel: "Silent",
                compositeCost: 0,
                dominantInterference: nil,
                topPeaks: [],
                beatSpectrum: [],
                warbleBands: [],
                spectrumBinsHz: [],
                spectrumBinsDba: [],
                beatBinsHz: [],
                beatBinsDepthPct: [],
                hfWhineScore: 0,
                hfPeakHz: nil,
                hfPeakSnrDb: 0,
                spectralFlatness: 0,
                spectrumFullBinsHz: [],
                spectrumFullBinsDba: []
            )
        }

        // Trim edges up to 0.25s if long clip, remove DC
        let trim = nRaw > Int(sampleRate * 4.0) ? Int(sampleRate * 0.25) : 0
        let count = nRaw - 2 * trim
        var x = [Float](repeating: 0, count: count)
        var meanVal: Float = 0
        rawSamples.withUnsafeBufferPointer { buf in
            let ptr = buf.baseAddress!.advanced(by: trim)
            vDSP_meanv(ptr, 1, &meanVal, vDSP_Length(count))
            var negMean = -meanVal
            vDSP_vsadd(ptr, 1, &negMean, &x, 1, vDSP_Length(count))
        }

        var rmsSq: Float = 0
        vDSP_measqv(x, 1, &rmsSq, vDSP_Length(count))
        let rmsLin = sqrt(Double(rmsSq))

        // Choose radix-2 FFT size >= count (capped at 524288)
        let log2n = max(12, min(19, Int(ceil(log2(Double(count))))))
        let fftN = 1 << log2n
        let halfN = fftN / 2
        let df = sampleRate / Double(fftN)

        var window = [Float](repeating: 0, count: count)
        vDSP_hann_window(&window, vDSP_Length(count), Int32(vDSP_HANN_NORM))
        var sumW: Float = 0
        vDSP_sve(window, 1, &sumW, vDSP_Length(count))
        let normDiv = max(Double(sumW), 1.0)

        var padded = [Float](repeating: 0, count: fftN)
        vDSP_vmul(x, 1, window, 1, &padded, 1, vDSP_Length(count))

        var re = [Float](repeating: 0, count: halfN)
        var im = [Float](repeating: 0, count: halfN)
        let setup = vDSP_create_fftsetup(vDSP_Length(log2n), FFTRadix(kFFTRadix2))!
        defer { vDSP_destroy_fftsetup(setup) }

        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                padded.withUnsafeBufferPointer { pp in
                    pp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { cptr in
                        vDSP_ctoz(cptr, 2, &split, 1, vDSP_Length(halfN))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, vDSP_Length(log2n), FFTDirection(FFT_FORWARD))
            }
        }

        // Convert to magnitude dB and A-weighted dBA for 0..<halfN
        // Note: vDSP_fft_zrip scales DFT by 2x, so 2*|S_dft|/sumW = |S_vdsp|/sumW.
        var magSq = [Float](repeating: 0, count: halfN)
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                vDSP_zvmags(&split, 1, &magSq, 1, vDSP_Length(halfN))
            }
        }
        magSq[0] = 0 // ignore DC

        var dbArr = [Double](repeating: -140.0, count: halfN)
        var dbaArr = [Double](repeating: -140.0, count: halfN)
        var aLinSqSum = 0.0
        for k in 1..<halfN {
            let f = Double(k) * df
            let amp = sqrt(Double(magSq[k])) / normDiv
            let db = 20.0 * log10(max(amp, 1e-12))
            let dba = db + Self.aWeightDb(f)
            dbArr[k] = db
            dbaArr[k] = dba
            if f >= 30.0 && f <= 16_000.0 {
                // Parseval A-weighted total SPL proxy
                let aLin = pow(10.0, dba / 20.0)
                aLinSqSum += 0.5 * aLin * aLin
            }
        }
        // Calibrate SPL proxy relative to 0 dBFS (~94 dB pseudo-SPL floor shifted to readable dBA)
        let splDba = 20.0 * log10(max(sqrt(aLinSqSum), 1e-12))

        // Local median floor (+/- 10 Hz window) for crisp tonal SNR detection in 40..8500 Hz
        let maxBin = min(halfN - 2, Int(8500.0 / df))
        let minBin = max(2, Int(40.0 / df))
        let medRadius = max(3, Int(round(10.0 / df)))
        var snrArr = [Double](repeating: 0.0, count: maxBin + 2)
        // Downsample median estimate by stride 2 for speed while preserving accuracy
        for k in minBin...maxBin {
            let lo = max(1, k - medRadius)
            let hi = min(halfN - 1, k + medRadius)
            var slice: [Double] = []
            slice.reserveCapacity((hi - lo) / 2 + 1)
            var j = lo
            while j <= hi {
                slice.append(dbArr[j])
                j += 2
            }
            slice.sort()
            let med = slice[slice.count / 2]
            snrArr[k] = dbArr[k] - med
        }

        // Sharp peak extraction (min spacing 1.0 Hz, SNR >= 7.0 dB)
        let minSepBins = max(2, Int(round(1.0 / df)))
        var rawPeaks: [(dba: Double, db: Double, snr: Double, freq: Double)] = []
        var k = minBin + 1
        while k < maxBin {
            if snrArr[k] >= 7.0 && dbArr[k] >= dbArr[k - 1] && dbArr[k] >= dbArr[k + 1] {
                // Local maximum check within +/- minSepBins on dbaArr
                let winLo = max(minBin, k - minSepBins)
                let winHi = min(maxBin, k + minSepBins)
                var isLocalMax = true
                for j in winLo...winHi where dbArr[j] > dbArr[k] {
                    isLocalMax = false
                    break
                }
                if isLocalMax {
                    let a = dbArr[k - 1], b = dbArr[k], c = dbArr[k + 1]
                    let denom = a - 2.0 * b + c
                    let delta = abs(denom) > 1e-12 ? max(-0.5, min(0.5, 0.5 * (a - c) / denom)) : 0.0
                    let fExact = (Double(k) + delta) * df
                    rawPeaks.append((dbaArr[k], dbArr[k], snrArr[k], fExact))
                    k += minSepBins
                    continue
                }
            }
            k += 1
        }
        rawPeaks.sort { $0.dba > $1.dba }

        let topPeaks: [TonalPeak] = rawPeaks.prefix(24).map { p in
            let (blades, rpm, hint) = Self.classifyPeak(
                freqHz: p.freq,
                alphaRpm: alphaRpmHint,
                betaRpm: betaRpmHint,
                psuRpms: psuRpms,
                extraFanHints: extraFanHints,
                dbArr: dbArr,
                snrArr: snrArr,
                df: df
            )
            return TonalPeak(
                freqHz: p.freq,
                levelDb: p.db,
                levelDba: p.dba,
                snrDb: p.snr,
                inferredBladeCount: blades,
                inferredRpm: rpm,
                sourceHint: hint
            )
        }

        // 2. Multi-band Hilbert analytic-envelope beat analysis:
        //    (a) Broadband A-weighted (50..8000 Hz)
        //    (b) Narrowband around loudest peak + strongest beating doublet (0.3..26 Hz apart)
        //    (c) Sub-bands across case/HDD, Mid-Low/TT, Mid BPF, Upper BPF, High Harmonics, and HF Whine
        let broadBeat = computeBeatEnvelope(
            samples: x,
            sampleRate: sampleRate,
            bandLowHz: 50.0,
            bandHighHz: 8000.0,
            aWeight: true,
            label: "Broadband"
        )

        var bestDoublet: (p1: TonalPeak, p2: TonalPeak, score: Double)? = nil
        let maxDbaRef = topPeaks.first?.levelDba ?? -50.0
        for i in 0..<topPeaks.count {
            for j in (i + 1)..<topPeaks.count {
                let dfPair = abs(topPeaks[i].freqHz - topPeaks[j].freqHz)
                if dfPair >= 0.3 && dfPair <= 26.0 {
                    let a1 = pow(10.0, (topPeaks[i].levelDba - maxDbaRef) / 20.0)
                    let a2 = pow(10.0, (topPeaks[j].levelDba - maxDbaRef) / 20.0)
                    let sc = min(a1, a2)
                    if bestDoublet == nil || sc > bestDoublet!.score {
                        bestDoublet = (topPeaks[i], topPeaks[j], sc)
                    }
                }
            }
        }

        typealias BandResult = (lo: Double, hi: Double, label: String, beat: (dominantHz: Double, depthPct: Double, swingDb: Double, peaks: [BeatPeak], binsHz: [Double], binsPct: [Double]))
        var narrowBands: [BandResult] = []
        if let loudest = topPeaks.first {
            let lo = max(30.0, loudest.freqHz - 25.0)
            let hi = min(sampleRate * 0.45, loudest.freqHz + 25.0)
            let lbl = String(format: "%.0fHz", loudest.freqHz)
            let res = computeBeatEnvelope(samples: x, sampleRate: sampleRate, bandLowHz: lo, bandHighHz: hi, aWeight: false, label: lbl)
            narrowBands.append((lo, hi, lbl, res))
        }
        if let dbl = bestDoublet {
            let mid = 0.5 * (dbl.p1.freqHz + dbl.p2.freqHz)
            let topFreq = topPeaks.first?.freqHz ?? -999.0
            if abs(mid - topFreq) > 25.0 {
                let lo = max(30.0, mid - 28.0)
                let hi = min(sampleRate * 0.45, mid + 28.0)
                let lbl = String(format: "%.0f/%.0fHz", min(dbl.p1.freqHz, dbl.p2.freqHz), max(dbl.p1.freqHz, dbl.p2.freqHz))
                let res = computeBeatEnvelope(samples: x, sampleRate: sampleRate, bandLowHz: lo, bandHighHz: hi, aWeight: false, label: lbl)
                narrowBands.append((lo, hi, lbl, res))
            }
        }
        let rackBands: [(Double, Double, String)] = [
            (100.0, 320.0, "Case/HDD (100-320)"),
            (320.0, 650.0, "Mid-Low/TT (320-650)"),
            (650.0, 1050.0, "Mid BPF (650-1050)"),
            (1050.0, 2000.0, "Upper BPF (1050-2000)"),
            (2000.0, 3800.0, "High Harmonics (2.0-3.8k)"),
            (3800.0, 8000.0, "HF Whine (3.8-8.0k)")
        ]
        for (lo, hi, lbl) in rackBands {
            let res = computeBeatEnvelope(samples: x, sampleRate: sampleRate, bandLowHz: lo, bandHighHz: hi, aWeight: false, label: lbl)
            narrowBands.append((lo, hi, lbl, res))
        }

        var winBand: BandResult? = nil
        var winScore = -1.0
        for b in narrowBands {
            let effDepth = b.beat.dominantHz >= 0.4 ? min(40.0, b.beat.depthPct) : 0.0
            let sc = b.beat.swingDb * effDepth
            if sc > winScore {
                winScore = sc
                winBand = b
            }
        }
        let emptyBeat: (dominantHz: Double, depthPct: Double, swingDb: Double, peaks: [BeatPeak], binsHz: [Double], binsPct: [Double]) = (0, 0, 0, [], [], [])
        let narrowBeat = winBand?.beat ?? emptyBeat

        // Pick dominant perceived beat from winning narrowband if strong (>= 8% mod), else broadband
        let useNarrow = narrowBeat.depthPct >= max(8.0, broadBeat.depthPct * 1.4)
        let domBeatHz = useNarrow ? narrowBeat.dominantHz : broadBeat.dominantHz
        let domBeatDepth = useNarrow ? narrowBeat.depthPct : broadBeat.depthPct
        let domSwing = max(broadBeat.swingDb, narrowBeat.swingDb)
        let domPeriod = domBeatHz > 0.05 ? 1.0 / domBeatHz : 0.0

        var combinedBeats = broadBeat.peaks
        for b in narrowBands {
            combinedBeats.append(contentsOf: b.beat.peaks)
        }
        combinedBeats.sort { $0.modDepthPct > $1.modDepthPct }

        var dominantInterference: InterferenceBeat? = nil
        if let wb = winBand, wb.beat.dominantHz >= 0.35 && wb.beat.swingDb >= 5.0 && wb.beat.depthPct >= 6.0 {
            let bandPeaks = topPeaks.filter { $0.freqHz >= wb.lo && $0.freqHz <= wb.hi }
            var matchedPair: (TonalPeak, TonalPeak)? = nil
            for i in 0..<bandPeaks.count {
                for j in (i + 1)..<bandPeaks.count {
                    let dfPair = abs(bandPeaks[i].freqHz - bandPeaks[j].freqHz)
                    if abs(dfPair - wb.beat.dominantHz) <= 2.5 || wb.label.contains("/") {
                        matchedPair = (bandPeaks[i], bandPeaks[j])
                        break
                    }
                }
                if matchedPair != nil { break }
            }
            if let pair = matchedPair {
                dominantInterference = InterferenceBeat(
                    beatHz: wb.beat.dominantHz,
                    swingDb: wb.beat.swingDb,
                    modDepthPct: wb.beat.depthPct,
                    carrierHz: 0.5 * (pair.0.freqHz + pair.1.freqHz),
                    f1Hz: min(pair.0.freqHz, pair.1.freqHz),
                    f2Hz: max(pair.0.freqHz, pair.1.freqHz),
                    source1: pair.0.sourceHint,
                    source2: pair.1.sourceHint,
                    bandLabel: wb.label
                )
            } else {
                let p0 = bandPeaks.first
                let p1 = bandPeaks.count > 1 ? bandPeaks[1] : nil
                dominantInterference = InterferenceBeat(
                    beatHz: wb.beat.dominantHz,
                    swingDb: wb.beat.swingDb,
                    modDepthPct: wb.beat.depthPct,
                    carrierHz: p0?.freqHz ?? 0.5 * (wb.lo + wb.hi),
                    f1Hz: p0?.freqHz,
                    f2Hz: p1?.freqHz,
                    source1: p0?.sourceHint ?? wb.label,
                    source2: p1?.sourceHint ?? "",
                    bandLabel: wb.label
                )
            }
        } else if let dbl = bestDoublet, let dblBand = narrowBands.first(where: { $0.lo <= dbl.p1.freqHz && dbl.p1.freqHz <= $0.hi }), dblBand.beat.swingDb >= 5.0 {
            dominantInterference = InterferenceBeat(
                beatHz: max(dblBand.beat.dominantHz, abs(dbl.p1.freqHz - dbl.p2.freqHz)),
                swingDb: dblBand.beat.swingDb,
                modDepthPct: dblBand.beat.depthPct,
                carrierHz: 0.5 * (dbl.p1.freqHz + dbl.p2.freqHz),
                f1Hz: min(dbl.p1.freqHz, dbl.p2.freqHz),
                f2Hz: max(dbl.p1.freqHz, dbl.p2.freqHz),
                source1: dbl.p1.sourceHint,
                source2: dbl.p2.sourceHint,
                bandLabel: dblBand.label
            )
        }

        // 3. Dedicated 7-Band Warble Radar (0.3..12 Hz slow warble across full 90..8000 Hz spectrum)
        let warbleDefs: [(Double, Double, String)] = [
            (90.0, 180.0, "Low Case (90-180)"),
            (180.0, 320.0, "Mid Case (180-320)"),
            (320.0, 520.0, "TT / Upper (320-520)"),
            (520.0, 900.0, "Harmonics (520-900)"),
            (900.0, 1800.0, "CPU / PSU (900-1800)"),
            (1800.0, 3600.0, "2x-3x BPF / GPU (1.8-3.6k)"),
            (3600.0, 8000.0, "HF Whine / 4x+ (3.6-8.0k)")
        ]
        var warbleBands: [WarbleBandMetric] = []
        for (wLo, wHi, wLbl) in warbleDefs {
            let bRes = computeBeatEnvelope(samples: x, sampleRate: sampleRate, bandLowHz: wLo, bandHighHz: wHi, aWeight: false, label: wLbl)
            let kStart = max(1, Int(ceil(wLo / df)))
            let kEnd = min(halfN - 1, Int(floor(wHi / df)))
            var bestK = kStart
            var bestDba = -140.0
            if kEnd >= kStart {
                for kk in kStart...kEnd where dbaArr[kk] > bestDba {
                    bestDba = dbaArr[kk]
                    bestK = kk
                }
            }
            let carrier = Double(bestK) * df
            var slowHz = bRes.dominantHz
            var slowMod = bRes.depthPct
            if let slowPk = bRes.peaks.first(where: { $0.freqHz >= 0.3 && $0.freqHz <= 12.0 }) {
                slowHz = slowPk.freqHz
                slowMod = slowPk.modDepthPct
            }
            warbleBands.append(WarbleBandMetric(
                label: wLbl,
                lowHz: wLo,
                highHz: wHi,
                warbleHz: slowHz,
                modDepthPct: slowMod,
                swingDb: bRes.swingDb,
                carrierHz: carrier,
                peakDba: bestDba
            ))
        }

        // 4. Perceptual Plomp-Levelt + audibility-weighted beat roughness (non-saturating, mains-aware)
        let (dissonance, intervalLbl) = Self.computeDissonanceAndInterval(
            peaks: topPeaks,
            beatDepthPct: domBeatDepth,
            beatHz: domBeatHz,
            splDba: splDba
        )

        // Downsampled UI spectrum bins: 50..2500 Hz (~420 pts) + full 50..8000 Hz (~520 pts)
        let (specHz, specDba) = Self.downsampleSpectrum(dbaArr: dbaArr, df: df, fMin: 50.0, fMax: 2500.0, targetBins: 420)
        let (specFullHz, specFullDba) = Self.downsampleSpectrum(dbaArr: dbaArr, df: df, fMin: 50.0, fMax: 8000.0, targetBins: 520)

        // 5. High-frequency tonal whine (1800..8500 Hz) & broadband spectral flatness (150..8000 Hz)
        let hfPeaks = topPeaks.filter { $0.freqHz >= 1800.0 && $0.freqHz <= 8500.0 }
        let loudestHf = hfPeaks.max { $0.levelDba < $1.levelDba }
        let maxHfWarbleSwing = warbleBands
            .filter { $0.lowHz >= 1800.0 && $0.modDepthPct >= 6.0 }
            .map { $0.swingDb }
            .max() ?? 0.0
        var hfRaw = 0.0
        for pk in hfPeaks where pk.snrDb >= 10.5 {
            let prom = max(0.0, pk.snrDb - 10.0)
            let aud = Self.audibilityWeight(levelDba: pk.levelDba)
            hfRaw += prom * aud
        }
        hfRaw += 0.9 * maxHfWarbleSwing
        let hfWhineScore = 100.0 * (1.0 - exp(-max(0.0, hfRaw) / 14.0))

        let flatK0 = max(1, Int(ceil(150.0 / df)))
        let flatK1 = min(halfN - 1, Int(floor(8000.0 / df)))
        let spectralFlatness: Double
        if flatK1 > flatK0 + 8 {
            var sumLog = 0.0
            var sumLin = 0.0
            var nBins = 0
            for k in flatK0...flatK1 {
                let p = max(1e-14, pow(10.0, dbaArr[k] / 10.0))
                sumLog += log(p)
                sumLin += p
                nBins += 1
            }
            let geom = exp(sumLog / Double(nBins))
            let arith = sumLin / Double(nBins)
            spectralFlatness = max(0.0, min(1.0, geom / max(arith, 1e-14)))
        } else {
            spectralFlatness = 0.0
        }

        let cost = 0.40 * max(0.0, splDba + 90.0) + 0.35 * dissonance + 0.25 * min(100.0, domSwing * 4.0)

        return AcousticSnapshot(
            timestamp: Date().timeIntervalSince1970,
            sampleRate: sampleRate,
            durationSec: dur,
            splDba: splDba,
            rmsLinear: rmsLin,
            dominantBeatHz: domBeatHz,
            dominantBeatPeriodSec: domPeriod,
            dominantBeatDepthPct: domBeatDepth,
            beatSwingDb: broadBeat.swingDb,
            narrowbandBeatHz: narrowBeat.dominantHz,
            narrowbandSwingDb: narrowBeat.swingDb,
            dissonanceScore: dissonance,
            intervalLabel: intervalLbl,
            compositeCost: cost,
            dominantInterference: dominantInterference,
            topPeaks: topPeaks,
            beatSpectrum: Array(combinedBeats.prefix(8)),
            warbleBands: warbleBands,
            spectrumBinsHz: specHz,
            spectrumBinsDba: specDba,
            beatBinsHz: (useNarrow ? narrowBeat.binsHz : broadBeat.binsHz),
            beatBinsDepthPct: (useNarrow ? narrowBeat.binsPct : broadBeat.binsPct),
            hfWhineScore: hfWhineScore,
            hfPeakHz: loudestHf?.freqHz,
            hfPeakSnrDb: loudestHf?.snrDb ?? 0.0,
            spectralFlatness: spectralFlatness,
            spectrumFullBinsHz: specFullHz,
            spectrumFullBinsDba: specFullDba
        )
    }

    private func computeBeatEnvelope(
        samples x: [Float],
        sampleRate: Double,
        bandLowHz: Double,
        bandHighHz: Double,
        aWeight: Bool,
        label: String
    ) -> (dominantHz: Double, depthPct: Double, swingDb: Double, peaks: [BeatPeak], binsHz: [Double], binsPct: [Double]) {
        let n = x.count
        guard n >= 2048 else { return (0, 0, 0, [], [], []) }
        let log2m = max(12, min(19, Int(ceil(log2(Double(n))))))
        let m = 1 << log2m
        let halfM = m / 2
        let df = sampleRate / Double(m)

        var padded = [Float](repeating: 0, count: m)
        for i in 0..<n { padded[i] = x[i] }

        var re = [Float](repeating: 0, count: halfM)
        var im = [Float](repeating: 0, count: halfM)
        let setup = vDSP_create_fftsetup(vDSP_Length(log2m), FFTRadix(kFFTRadix2))!
        defer { vDSP_destroy_fftsetup(setup) }

        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                padded.withUnsafeBufferPointer { pp in
                    pp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfM) { cptr in
                        vDSP_ctoz(cptr, 2, &split, 1, vDSP_Length(halfM))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, vDSP_Length(log2m), FFTDirection(FFT_FORWARD))
            }
        }

        // Bandpass mask (+ optional A-weighting) with 4 Hz cosine taper
        let taper = min(4.0, (bandHighHz - bandLowHz) * 0.15)
        var hRe = [Float](repeating: 0, count: halfM)
        var hIm = [Float](repeating: 0, count: halfM)
        re[0] = 0; im[0] = 0
        for k in 1..<halfM {
            let f = Double(k) * df
            var g = 0.0
            if f >= bandLowHz && f <= bandHighHz {
                g = 1.0
                if taper > 0.1 {
                    if f < bandLowHz + taper {
                        g = 0.5 * (1.0 - cos(.pi * (f - bandLowHz) / taper))
                    } else if f > bandHighHz - taper {
                        g = 0.5 * (1.0 - cos(.pi * (bandHighHz - f) / taper))
                    }
                }
                if aWeight {
                    g *= pow(10.0, Self.aWeightDb(f) / 20.0)
                }
            }
            let gf = Float(g)
            let rk = re[k] * gf
            let ik = im[k] * gf
            re[k] = rk
            im[k] = ik
            // Hilbert pair: -i * (rk + i*ik) = ik - i*rk
            hRe[k] = ik
            hIm[k] = -rk
        }

        var bpPacked = [Float](repeating: 0, count: m)
        var hbPacked = [Float](repeating: 0, count: m)
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                vDSP_fft_zrip(setup, &split, 1, vDSP_Length(log2m), FFTDirection(FFT_INVERSE))
                bpPacked.withUnsafeMutableBufferPointer { outp in
                    outp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfM) { cptr in
                        vDSP_ztoc(&split, 1, cptr, 2, vDSP_Length(halfM))
                    }
                }
            }
        }
        hRe.withUnsafeMutableBufferPointer { rp in
            hIm.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                vDSP_fft_zrip(setup, &split, 1, vDSP_Length(log2m), FFTDirection(FFT_INVERSE))
                hbPacked.withUnsafeMutableBufferPointer { outp in
                    outp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfM) { cptr in
                        vDSP_ztoc(&split, 1, cptr, 2, vDSP_Length(halfM))
                    }
                }
            }
        }

        // Trim 0.1s from ends of x to remove circular wraparound edge artifact
        let edge = min(n / 10, Int(sampleRate * 0.1))
        let envLen = n - 2 * edge
        guard envLen > 480 else { return (0, 0, 0, [], [], []) }

        var env = [Double](repeating: 0, count: envLen)
        let inv2M = 1.0 / Double(2 * m)
        for i in 0..<envLen {
            let idx = i + edge
            let yr = Double(bpPacked[idx]) * inv2M
            let yi = Double(hbPacked[idx]) * inv2M
            env[i] = hypot(yr, yi)
        }

        // Boxcar downsample to ~200 Hz for 0.4..28 Hz beat spectrum & smooth ~25 Hz dB swing
        let decim = max(1, Int(round(sampleRate / 200.0)))
        let srEnv = sampleRate / Double(decim)
        let nDec = envLen / decim
        guard nDec >= 32 else { return (0, 0, 0, [], [], []) }

        var envDec = [Double](repeating: 0, count: nDec)
        var envDb: [Double] = []
        envDb.reserveCapacity(nDec)
        var sumEnv = 0.0
        for b in 0..<nDec {
            var s = 0.0
            let base = b * decim
            for j in 0..<decim { s += env[base + j] }
            let v = s / Double(decim)
            envDec[b] = v
            sumEnv += v
            envDb.append(20.0 * log10(max(v, 1e-12)))
        }
        let meanEnv = max(sumEnv / Double(nDec), 1e-12)
        envDb.sort()
        let p05 = envDb[max(0, Int(Double(envDb.count) * 0.05))]
        let p95 = envDb[min(envDb.count - 1, Int(Double(envDb.count) * 0.95))]
        let swingDb = max(0.0, p95 - p05)

        // Envelope FFT over Hann-windowed AC component
        let log2e = max(8, min(12, Int(ceil(log2(Double(nDec))))))
        let eN = 1 << log2e
        let halfE = eN / 2
        let dfe = srEnv / Double(eN)

        var wE = [Float](repeating: 0, count: nDec)
        vDSP_hann_window(&wE, vDSP_Length(nDec), Int32(vDSP_HANN_NORM))
        var sumWE = 0.0
        var padE = [Float](repeating: 0, count: eN)
        for i in 0..<nDec {
            sumWE += Double(wE[i])
            padE[i] = Float(envDec[i] - meanEnv) * wE[i]
        }
        let normE = max(sumWE * meanEnv, 1e-12)

        var eRe = [Float](repeating: 0, count: halfE)
        var eIm = [Float](repeating: 0, count: halfE)
        let setupE = vDSP_create_fftsetup(vDSP_Length(log2e), FFTRadix(kFFTRadix2))!
        defer { vDSP_destroy_fftsetup(setupE) }
        eRe.withUnsafeMutableBufferPointer { rp in
            eIm.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                padE.withUnsafeBufferPointer { pp in
                    pp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfE) { cptr in
                        vDSP_ctoz(cptr, 2, &split, 1, vDSP_Length(halfE))
                    }
                }
                vDSP_fft_zrip(setupE, &split, 1, vDSP_Length(log2e), FFTDirection(FFT_FORWARD))
            }
        }

        var modPct = [Double](repeating: 0, count: halfE)
        var binsHz: [Double] = []
        var binsPct: [Double] = []
        for k in 1..<halfE {
            let f = Double(k) * dfe
            let amp = hypot(Double(eRe[k]), Double(eIm[k])) / normE
            let pct = amp * 100.0
            modPct[k] = pct
            if f >= 0.4 && f <= 28.0 {
                binsHz.append(f)
                binsPct.append(pct)
            }
        }

        let minK = max(1, Int(ceil(0.4 / dfe)))
        let maxK = min(halfE - 2, Int(floor(28.0 / dfe)))
        let sepE = max(1, Int(round(0.3 / dfe)))
        var peaks: [BeatPeak] = []
        if maxK > minK + 1 {
            // Compute median floor
            let sortedMod = Array(modPct[minK...maxK]).sorted()
            let floorPct = max(sortedMod[sortedMod.count / 2], 0.05)
            var idx = minK + 1
            while idx < maxK {
                if modPct[idx] >= modPct[idx - 1] && modPct[idx] >= modPct[idx + 1] && modPct[idx] > floorPct * 1.4 {
                    let a = modPct[idx - 1], b = modPct[idx], c = modPct[idx + 1]
                    let denom = a - 2.0 * b + c
                    let delta = abs(denom) > 1e-12 ? max(-0.5, min(0.5, 0.5 * (a - c) / denom)) : 0.0
                    let fExact = (Double(idx) + delta) * dfe
                    let promDb = 20.0 * log10(max(modPct[idx] / floorPct, 1.0))
                    peaks.append(BeatPeak(
                        freqHz: fExact,
                        periodSec: 1.0 / max(fExact, 0.05),
                        modDepthPct: modPct[idx],
                        prominenceDb: promDb,
                        bandLabel: label
                    ))
                    idx += sepE
                    continue
                }
                idx += 1
            }
        }
        peaks.sort { $0.modDepthPct > $1.modDepthPct }
        let dom = peaks.first
        return (dom?.freqHz ?? 0.0, dom?.modDepthPct ?? 0.0, swingDb, Array(peaks.prefix(5)), binsHz, binsPct)
    }

    private static func classifyPeak(
        freqHz: Double,
        alphaRpm: Double?,
        betaRpm: Double?,
        psuRpms: [Double],
        extraFanHints: [FanRpmHint] = [],
        dbArr: [Double],
        snrArr: [Double],
        df: Double
    ) -> (Int?, Double?, String) {
        let mainsHarmonics = [60.0, 120.0, 180.0, 240.0]
        for (idxM, mHz) in mainsHarmonics.enumerated() where abs(freqHz - mHz) <= 1.8 {
            return (nil, nil, "Mains Hum (60Hz×\(idxM + 1))")
        }
        let candidates = [7, 5, 9, 4, 11]

        // 1a. Check explicit multi-host hints ordered by priority tier (0 = axial/case fans, >0 = GPU radial blowers)
        let tiers = Array(Set(extraFanHints.map { $0.priority })).sorted()
        for tier in tiers {
            var bestTierMatch: (err: Double, blades: Int, rpm: Double, hint: String)? = nil
            for h in extraFanHints where h.priority == tier && h.rpm > 400.0 {
                let f0 = h.rpm / 60.0
                let bladesList = h.blades.isEmpty ? candidates : h.blades
                let isDeltaCase = h.label.hasPrefix("Delta FAN")
                let baseMin = h.toleranceHz ?? (isDeltaCase ? 14.0 : 12.0)
                let baseRatio = h.toleranceRatio ?? (isDeltaCase ? 0.04 : 0.028)
                for n in bladesList {
                    let maxHarm = (tier == 0) ? 4 : 2
                    for m in 1...maxHarm {
                        let mf = Double(m)
                        let err = abs(freqHz - f0 * Double(n) * mf)
                        let baseTol = max(baseMin, freqHz * baseRatio)
                        let tol = m == 1 ? baseTol : max(h.toleranceHz != nil ? (h.toleranceHz! * (1.0 + 0.2 * mf)) : (16.0 + 2.0 * mf), baseTol * (1.05 + 0.1 * mf))
                        if err <= tol, bestTierMatch == nil || err < bestTierMatch!.err {
                            let multPrefix = m == 1 ? "" : "\(m)×"
                            bestTierMatch = (err, n, freqHz / (Double(n) * mf) * 60.0, "\(h.label) \(multPrefix)(\(n)b)")
                        }
                    }
                }
            }
            if let m = bestTierMatch {
                return (m.blades, m.rpm, m.hint)
            }
        }

        // 1b. Legacy Alpha/Beta/PSU hint match across common blade counts (1x..4x harmonics)
        for (label, rpmOpt) in [("Alpha CPU?", alphaRpm), ("Beta CPU?", betaRpm)] {
            if let rpm = rpmOpt, rpm > 500 {
                let f0 = rpm / 60.0
                for n in candidates {
                    for m in 1...4 {
                        let mf = Double(m)
                        let tol = max(m == 1 ? 18.0 : 25.0, freqHz * 0.035)
                        if abs(freqHz - f0 * Double(n) * mf) <= tol {
                            let multPrefix = m == 1 ? "" : "\(m)×"
                            return (n, freqHz / (Double(n) * mf) * 60.0, "\(label) \(multPrefix)(\(n)b)")
                        }
                    }
                }
            }
        }
        for (idx, prpm) in psuRpms.enumerated() where prpm > 3000 {
            let f0 = prpm / 60.0
            for n in [4, 5, 6, 7] {
                if abs(freqHz - f0 * Double(n)) <= max(20.0, freqHz * 0.035) {
                    return (n, freqHz / Double(n) * 60.0, "PSU\(idx) (\(n)b)")
                }
            }
        }
        // 2. Acoustic harmonic-comb fallback: check if 0.5*freq or 2*freq or subharmonics confirm N blades
        var bestN: Int? = nil
        var bestScore = 0.0
        for n in candidates {
            let f0 = freqHz / Double(n)
            if f0 < 25.0 || f0 > 350.0 { continue }
            var hitScore = 0.0
            for mult in [1, 2, n - 1, n + 1, 2 * n] {
                let target = f0 * Double(mult)
                let kLo = max(1, Int(floor((target - 1.5) / df)))
                let kHi = min(snrArr.count - 1, Int(ceil((target + 1.5) / df)))
                if kHi >= kLo {
                    var mx = 0.0
                    for k in kLo...kHi { mx = max(mx, snrArr[k]) }
                    if mx >= 6.0 { hitScore += mx }
                }
            }
            if hitScore > bestScore {
                bestScore = hitScore
                bestN = n
            }
        }
        let chosenN = bestScore >= 14.0 ? bestN : nil
        let rpm = chosenN.map { freqHz / Double($0) * 60.0 }
        let hint = chosenN.map { "Fan (\($0)b)" } ?? (freqHz >= 2200.0 ? "HF Whine" : "Tone")
        return (chosenN, rpm, hint)
    }

    public static func plompLeveltDissonance(f1: Double, f2: Double, a1: Double = 1.0, a2: Double = 1.0) -> Double {
        let fMin = min(f1, f2)
        guard fMin > 20.0 else { return 0.0 }
        let df = abs(f2 - f1)
        let s = 0.24 / (0.021 * fMin + 19.0)
        let d = min(a1, a2) * (exp(-3.5 * s * df) - exp(-5.75 * s * df))
        return max(0.0, d)
    }

    public static func isMainsHum(_ freqHz: Double) -> Bool {
        for m in [60.0, 120.0, 180.0, 240.0] where abs(freqHz - m) <= 1.8 {
            return true
        }
        return false
    }

    public static func audibilityWeight(levelDba: Double) -> Double {
        let x = max(0.08, min(1.0, (levelDba + 84.0) / 36.0))
        return pow(x, 1.35)
    }

    public static func beatFreqKernel(df: Double) -> Double {
        guard df >= 0.3 && df <= 25.0 else { return 0.0 }
        let u = log(max(df, 0.5) / 5.0)
        return exp(-(u * u) / 1.4)
    }

    public static func computeDissonanceAndInterval(
        peaks: [TonalPeak],
        beatDepthPct: Double = 0.0,
        beatHz: Double = 0.0,
        splDba: Double = -50.0
    ) -> (Double, String) {
        guard !peaks.isEmpty else { return (0.0, "Quiet") }
        let maxDba = peaks[0].levelDba
        let rels = peaks.map { pow(10.0, ($0.levelDba - maxDba) / 20.0) }
        let auds = peaks.map { audibilityWeight(levelDba: $0.levelDba) }
        let mains = peaks.map { isMainsHum($0.freqHz) }
        var sumDiss = 0.0
        var worstPair: (i: Int, j: Int, cost: Double) = (0, -1, 0.0)
        for i in 0..<peaks.count {
            for j in (i + 1)..<peaks.count {
                if mains[i] && mains[j] { continue }
                let ai = rels[i] * auds[i]
                let aj = rels[j] * auds[j]
                let d = plompLeveltDissonance(f1: peaks[i].freqHz, f2: peaks[j].freqHz, a1: ai, a2: aj)
                let df = abs(peaks[i].freqHz - peaks[j].freqHz)
                let beatBonus = 0.28 * min(ai, aj) * beatFreqKernel(df: df)
                var pairCost = d + beatBonus
                if mains[i] || mains[j] { pairCost *= 0.15 }
                sumDiss += pairCost

                let fLo = min(peaks[i].freqHz, peaks[j].freqHz)
                let fHi = max(peaks[i].freqHz, peaks[j].freqHz)
                let ratio = fHi / max(fLo, 1.0)
                let isExactHarmonic = (abs(ratio - 2.0) < 0.015 || abs(ratio - 3.0) < 0.015) && df > 25.0
                if !isExactHarmonic && !(mains[i] || mains[j]) && pairCost > worstPair.cost {
                    worstPair = (i, j, pairCost)
                }
            }
        }
        let audRoom = max(0.15, min(1.0, (splDba + 72.0) / 28.0))
        if beatHz >= 0.4 && beatHz <= 20.0 && beatDepthPct >= 12.0 {
            sumDiss += 0.0035 * beatDepthPct * audRoom
        }
        let score = 100.0 * (1.0 - exp(-max(0.0, sumDiss) / 0.42))

        // Prefer the worst non-mains dissonance pair when significant; otherwise loudest non-mains pair
        let nonMains = peaks.filter { !isMainsHum($0.freqHz) }
        var fA = nonMains.first?.freqHz ?? peaks[0].freqHz
        var fB: Double? = nil
        if worstPair.j > 0 && worstPair.cost >= 0.045 {
            fA = peaks[worstPair.i].freqHz
            fB = peaks[worstPair.j].freqHz
        } else if nonMains.count >= 2 {
            for p in nonMains.dropFirst() {
                let ratio = max(p.freqHz, fA) / max(min(p.freqHz, fA), 1.0)
                if abs(ratio - 2.0) < 0.015 || abs(ratio - 3.0) < 0.015 { continue }
                fB = p.freqHz
                break
            }
        }
        guard let f2 = fB else {
            return (score, nonMains.isEmpty ? "Mains Hum Only" : "Clean Single Tone")
        }
        let fMin = min(fA, f2)
        let fMax = max(fA, f2)
        let df = fMax - fMin
        let r = fMax / max(fMin, 1.0)
        let label: String
        if df <= 25.0 || r < 1.03 {
            label = String(format: "Unison Beat (%.1f Hz @ %.0f/%.0fHz)", df, fMin, fMax)
        } else if r < 1.09 {
            label = "Minor 2nd (dissonant)"
        } else if r < 1.16 {
            label = "Major 2nd (9:8)"
        } else if r < 1.225 {
            label = "Minor 3rd (6:5)"
        } else if r < 1.295 {
            label = "Major 3rd (4:5)"
        } else if r < 1.38 {
            label = "Perfect 4th (3:4)"
        } else if r < 1.46 {
            label = "Tritone"
        } else if r < 1.56 {
            label = "Perfect 5th (2:3)"
        } else if r < 1.72 {
            label = "6th"
        } else if r < 1.92 {
            label = "7th"
        } else if r <= 2.08 {
            label = "Octave (1:2)"
        } else {
            label = String(format: "Wide (%.2f×)", r)
        }
        return (score, label)
    }

    /// Just-Intonation Major Harmony evaluator: rewards Octave (2:1), Major 3rd (5:4), Perfect 4th (4:3),
    /// Perfect 5th (3:2), Major 6th (5:3); penalizes Unison beats, Minor/Major 2nds, Tritones, Major 7ths.
    public static func majorIntervalCost(f1: Double, f2: Double) -> (cost: Double, label: String) {
        let fLo = min(f1, f2)
        let fHi = max(f1, f2)
        guard fLo > 20.0 else { return (0.0, "--") }
        let df = fHi - fLo
        if df < 35.0 {
            return (36.0 * (1.0 - df / 35.0), "Unison Beat")
        }
        let rawRatio = fHi / fLo
        if abs(rawRatio - 2.0) <= 0.035 || abs(rawRatio - 4.0) <= 0.06 {
            return (-9.0, "Octave (2:1)")
        }
        var r = rawRatio
        while r >= 2.0 { r /= 2.0 }
        if abs(r - 1.0) <= 0.025 || abs(r - 2.0) <= 0.025 {
            return (-8.0, "Octave (2:1)")
        }
        if abs(r - 1.25) <= 0.025 {
            return (-10.0, "Major 3rd (5:4)")
        }
        if abs(r - (4.0 / 3.0)) <= 0.025 {
            return (-8.0, "Perfect 4th (4:3)")
        }
        if abs(r - 1.50) <= 0.028 {
            return (-12.0, "Perfect 5th (3:2)")
        }
        if abs(r - (5.0 / 3.0)) <= 0.030 {
            return (-8.0, "Major 6th (5:3)")
        }
        if r < 1.095 {
            return (28.0, "Minor 2nd (dissonant)")
        }
        if r < 1.165 {
            return (16.0, "Major 2nd")
        }
        if r < 1.225 {
            return (4.0, "Minor 3rd")
        }
        if r >= 1.385 && r <= 1.455 {
            return (20.0, "Tritone (dissonant)")
        }
        if r >= 1.83 {
            return (18.0, "Major 7th (dissonant)")
        }
        return (0.0, String(format: "%.2f×", r))
    }

    public static func evaluateRoomChordHarmony(peaks: [TonalPeak]) -> ChordHarmonySummary {
        let nonMains = Array(peaks.filter { !isMainsHum($0.freqHz) }.prefix(6))
        guard nonMains.count >= 2 else {
            return ChordHarmonySummary(score: 82.0, label: "Single Tone", isMajorConsonant: true)
        }
        var weightedCost = 0.0
        var weightSum = 0.0
        var hasMinor2nd = false
        var bestConsLbl = ""
        var bestConsWeight = 0.0
        let maxDba = nonMains[0].levelDba
        for i in 0..<nonMains.count {
            for j in (i + 1)..<nonMains.count {
                let w1 = max(0.2, pow(10.0, (nonMains[i].levelDba - maxDba) / 20.0))
                let w2 = max(0.2, pow(10.0, (nonMains[j].levelDba - maxDba) / 20.0))
                let w = min(w1, w2)
                let (c, lbl) = majorIntervalCost(f1: nonMains[i].freqHz, f2: nonMains[j].freqHz)
                weightedCost += c * w
                weightSum += w
                let df = abs(nonMains[i].freqHz - nonMains[j].freqHz)
                if lbl.contains("Minor 2nd") && df >= 12.0 {
                    hasMinor2nd = true
                }
                if c < 0.0 && w > bestConsWeight {
                    bestConsWeight = w
                    bestConsLbl = lbl
                }
            }
        }

        // Check for octave-folded Major Triad (1 : 5/4 : 3/2) across top peaks
        var hasMajorTriad = false
        for i in 0..<nonMains.count {
            let fRoot = nonMains[i].freqHz
            var hasM3 = false
            var hasP5 = false
            for j in 0..<nonMains.count where j != i {
                var r = nonMains[j].freqHz / max(fRoot, 1.0)
                while r < 1.0 { r *= 2.0 }
                while r >= 2.0 { r /= 2.0 }
                if abs(r - 1.25) <= 0.03 { hasM3 = true }
                if abs(r - 1.50) <= 0.035 { hasP5 = true }
            }
            if hasM3 && hasP5 {
                hasMajorTriad = true
                break
            }
        }
        if hasMajorTriad {
            weightedCost -= 10.0 * max(1.0, weightSum * 0.35)
        }

        let avgCost = weightedCost / max(weightSum, 1e-6)
        let score = max(0.0, min(100.0, 68.0 - avgCost * 2.2))
        let label: String
        if hasMajorTriad && !hasMinor2nd {
            label = "Major Triad (4:5:6)"
        } else if hasMinor2nd {
            label = "Chromatic Cluster (m2)"
        } else if !bestConsLbl.isEmpty && score >= 62.0 {
            label = bestConsLbl
        } else {
            label = score >= 65.0 ? "Major Consonant" : "Clashing Cluster"
        }
        return ChordHarmonySummary(score: score, label: label, isMajorConsonant: score >= 65.0)
    }

    /// Strict upward-only thermal safety floor matching Zeta's GPU blower curve.
    /// Never commands below live automatic duty or the temperature curve (100% >= 87C).
    public static func zetaThermalFloor(tempC: Double, livePct: Int) -> Int {
        if tempC >= 87.0 { return 100 }
        let curve: [[Double]] = [[80.0, 65.0], [84.0, 85.0], [87.0, 100.0], [100.0, 100.0]]
        let curveFloor = tempC >= 80.0 ? Int(round(interpolateTable(curve, x: tempC))) : 0
        return max(0, min(100, max(livePct, curveFloor)))
    }

    /// Autodetects whether a cooling zone (e.g. Delta's Noctua CPU zone1) is acoustically negligible
    /// compared to loud case fans and therefore should be pinned at 100% for maximum thermal headroom.
    public static func classifyCoolingZoneAcousticImpact(
        zoneName: String,
        sweepPoints: [(duty: Int, splDba: Double, swingDb: Double, score: Double, zonePeakDba: Double?)],
        referenceLoudZoneDeltaDba: Double? = nil
    ) -> ZoneAcousticAssessment {
        let sorted = sweepPoints.sorted { $0.duty < $1.duty }
        guard let lo = sorted.first, let hi = sorted.last, !sorted.isEmpty else {
            return ZoneAcousticAssessment(
                zoneName: zoneName,
                isQuietMaxCool: true,
                recommendedMinDuty: 100,
                recommendedTargetDuty: 100,
                deltaDbaAcrossSweep: 0.0,
                zonePeakMaxDba: nil,
                referenceLoudZoneDeltaDba: referenceLoudZoneDeltaDba,
                reason: "\(zoneName): insufficient sweep data — defaulting to 100% max cooling"
            )
        }
        let splRise = hi.splDba - lo.splDba
        let deltaDba = (sorted.map(\.splDba).max() ?? hi.splDba) - (sorted.map(\.splDba).min() ?? lo.splDba)
        let swingRise = hi.swingDb - lo.swingDb
        let maxPeak = sorted.compactMap(\.zonePeakDba).max()
        let quietVsRef: Bool
        if let refDba = referenceLoudZoneDeltaDba, refDba >= 1.5 {
            quietVsRef = deltaDba <= 0.35 * refDba
        } else {
            quietVsRef = deltaDba <= 1.2
        }
        let isQuietMaxCool = (splRise <= 0.8) && ((maxPeak ?? -95.0) <= -58.0) && (swingRise <= 2.0) && quietVsRef
        if isQuietMaxCool {
            let peakTxt = maxPeak.map { String(format: ", peak %.1f dBA", $0) } ?? ""
            let refTxt = referenceLoudZoneDeltaDba.map { String(format: " vs ref Δ%.1f dBA", $0) } ?? ""
            return ZoneAcousticAssessment(
                zoneName: zoneName,
                isQuietMaxCool: true,
                recommendedMinDuty: 100,
                recommendedTargetDuty: 100,
                deltaDbaAcrossSweep: deltaDba,
                zonePeakMaxDba: maxPeak,
                referenceLoudZoneDeltaDba: referenceLoudZoneDeltaDba,
                reason: String(format: "%@ silent across %d→%d%% (Δ%.2f dBA%@%@) — pin 100%% max cool",
                               zoneName, lo.duty, hi.duty, deltaDba, peakTxt, refTxt)
            )
        } else {
            let best = sorted.min(by: { $0.score < $1.score }) ?? hi
            let peakTxt = maxPeak.map { String(format: ", peak %.1f dBA", $0) } ?? ""
            return ZoneAcousticAssessment(
                zoneName: zoneName,
                isQuietMaxCool: false,
                recommendedMinDuty: max(75, best.duty - 5),
                recommendedTargetDuty: best.duty,
                deltaDbaAcrossSweep: deltaDba,
                zonePeakMaxDba: maxPeak,
                referenceLoudZoneDeltaDba: referenceLoudZoneDeltaDba,
                reason: String(format: "%@ audible (+%.1f dBA across %d→%d%%%@) — tune to %d%%",
                               zoneName, splRise, lo.duty, hi.duty, peakTxt, best.duty)
            )
        }
    }

    /// Isolates acoustic roughness, beating, HF harmonic clashes (1x..4x BPF), and band loudness
    /// attributable to controllable alpha + beta fans (and their cross-terms against static room tones).
    public static func computeControllableScore(
        snapshot: AcousticSnapshot,
        alphaBpfHz: Double,
        betaBpfHz: Double,
        staticBgHz: [Double],
        majorHarmony: Bool = false
    ) -> (cost: Double, diss: Double, bandDba: Double, nbSwingDb: Double) {
        let harmonics: [(Double, Double)] = [(1.0, 1.0), (2.0, 0.45), (3.0, 0.25), (4.0, 0.15)]
        var dissRaw = 0.0
        for (ha, wa) in harmonics {
            for (hb, wb) in harmonics {
                let f1 = alphaBpfHz * ha
                let f2 = betaBpfHz * hb
                if f1 > 7500.0 || f2 > 7500.0 { continue }
                let w = min(wa, wb)
                dissRaw += plompLeveltDissonance(f1: f1, f2: f2, a1: w, a2: w)
            }
        }
        let dfPair = abs(alphaBpfHz - betaBpfHz)
        let ratioPair = max(alphaBpfHz, betaBpfHz) / max(min(alphaBpfHz, betaBpfHz), 1.0)
        var beatPenalty = 0.0
        if dfPair < 40.0 {
            beatPenalty += 38.0 * (1.0 - dfPair / 40.0)
        }
        if ratioPair >= 1.03 && ratioPair <= 1.165 {
            beatPenalty += 18.0
        }
        // Penalize 2x..4x harmonic beat clashes (< 24 Hz)
        for (ha, wa) in harmonics where ha > 1.0 {
            for (hb, wb) in harmonics {
                let dfH = abs(alphaBpfHz * ha - betaBpfHz * hb)
                if dfH < 24.0 && alphaBpfHz * ha <= 7200.0 && betaBpfHz * hb <= 7200.0 {
                    beatPenalty += min(wa, wb) * 26.0 * (1.0 - dfH / 24.0)
                }
            }
        }

        // Cross-terms: controllable alpha/beta 1x..4x harmonics interacting with static/Zeta/Delta room peaks
        let cleanBg = Array(Set(staticBgHz.filter { $0 > 100.0 && $0 <= 7200.0 }.map { round($0) })).sorted()
        var staticPenalty = 0.0
        for fBg in cleanBg {
            for (h, wh) in harmonics {
                let fh = alphaBpfHz * h
                if fh <= 7200.0 {
                    dissRaw += 0.55 * wh * plompLeveltDissonance(f1: fh, f2: fBg, a1: 1.0, a2: 0.75)
                }
                let bh = betaBpfHz * h
                if bh <= 7200.0 {
                    dissRaw += 0.55 * wh * plompLeveltDissonance(f1: bh, f2: fBg, a1: 1.0, a2: 0.75)
                }
            }
            for bpf in [alphaBpfHz, betaBpfHz] {
                for (h, wh) in harmonics {
                    let fh = bpf * h
                    if fh > 7200.0 { continue }
                    let dfBg = abs(fh - fBg)
                    let rBg = max(fh, fBg) / max(min(fh, fBg), 1.0)
                    if dfBg <= 25.0 {
                        staticPenalty += wh * 14.0 * (1.0 - dfBg / 25.0)
                    } else if h <= 2.0 && rBg >= 1.03 && rBg <= 1.15 {
                        staticPenalty += wh * 7.0
                    }
                }
            }
        }

        // Extract band-limited dBA specifically around alpha & beta BPFs (1x..4x) when present in live peaks
        var bandLevels: [Double] = []
        for pk in snapshot.topPeaks {
            let matched = [1.0, 2.0, 3.0, 4.0].contains { m in
                let tol = m <= 1.0 ? 28.0 : 38.0
                return abs(pk.freqHz - alphaBpfHz * m) <= tol || abs(pk.freqHz - betaBpfHz * m) <= tol
            }
            if matched {
                bandLevels.append(pk.levelDba)
            }
        }
        let bandDba: Double
        if !bandLevels.isEmpty {
            let pSum = bandLevels.map { pow(10.0, $0 / 10.0) }.reduce(0.0, +)
            bandDba = 10.0 * log10(max(pSum, 1e-12))
        } else {
            bandDba = snapshot.splDba - 12.0
        }

        // Match live envelope beat swing (1x..4x and cross-static beats) plus upper-band HF warble
        var targetBeats: [Double] = []
        for (ha, _) in harmonics {
            for (hb, _) in harmonics {
                let db = abs(alphaBpfHz * ha - betaBpfHz * hb)
                if db >= 0.4 && db <= 26.0 { targetBeats.append(db) }
            }
        }
        for fBg in cleanBg {
            for bpf in [alphaBpfHz, betaBpfHz] {
                for (h, _) in harmonics {
                    let db = abs(bpf * h - fBg)
                    if db >= 0.4 && db <= 26.0 { targetBeats.append(db) }
                }
            }
        }
        var matchedMod = 0.0
        for bp in snapshot.beatSpectrum where targetBeats.contains(where: { abs($0 - bp.freqHz) <= 3.0 }) {
            matchedMod = max(matchedMod, bp.modDepthPct)
        }
        let hfWarbleSwing = snapshot.warbleBands
            .filter { $0.lowHz >= 900.0 && $0.modDepthPct >= 6.0 }
            .map { $0.swingDb }
            .max() ?? 0.0
        let nearLoudest = snapshot.topPeaks.first.map { pk in
            [1.0, 2.0, 3.0, 4.0].contains { m in
                abs(pk.freqHz - alphaBpfHz * m) <= 32.0 || abs(pk.freqHz - betaBpfHz * m) <= 32.0
            }
        } ?? false
        let nbSwing = max(nearLoudest ? snapshot.narrowbandSwingDb : min(snapshot.narrowbandSwingDb, matchedMod * 0.45), hfWarbleSwing * 0.75)

        var harmonyAdj = 0.0
        if majorHarmony {
            harmonyAdj += 0.45 * majorIntervalCost(f1: alphaBpfHz, f2: betaBpfHz).cost
            for fBg in cleanBg {
                harmonyAdj += 0.22 * (majorIntervalCost(f1: alphaBpfHz, f2: fBg).cost + majorIntervalCost(f1: betaBpfHz, f2: fBg).cost)
            }
            harmonyAdj = max(-18.0, min(32.0, harmonyAdj))
        }

        let dissScore = min(100.0, max(0.0, dissRaw * 95.0 + beatPenalty + staticPenalty + matchedMod * 0.35))
        let cost = 0.40 * dissScore
                 + 0.30 * max(0.0, bandDba + 90.0)
                 + 0.16 * min(100.0, nbSwing * 3.5)
                 + 0.18 * snapshot.hfWhineScore
                 - 4.0 * snapshot.spectralFlatness
                 + harmonyAdj
        return (cost, dissScore, bandDba, nbSwing)
    }

    public static func estimateDeltaFans(z0: Int, z1: Int, liveFanaRpm: Double? = nil) -> [String: Double] {
        // Measured FULL-mode 0x01 calibration on delta (2026-12-07)
        let f1: [[Double]] = [[8, 980], [10, 980], [12, 980], [14, 980], [16, 980], [18, 980], [20, 1120], [22, 1260], [25, 1400], [33, 2100], [45, 2940], [65, 4200]]
        let f2: [[Double]] = [[8, 1820], [9, 1960], [10, 2100], [11, 2100], [12, 2100], [13, 2240], [14, 2240], [15, 2380], [16, 2380], [18, 2520], [20, 2660], [22, 2800], [25, 2940], [33, 3360], [45, 4060], [65, 5040]]
        let f3: [[Double]] = [[8, 1960], [9, 1960], [10, 1960], [11, 2100], [12, 2100], [13, 2240], [14, 2240], [15, 2380], [16, 2380], [18, 2520], [20, 2660], [22, 2800], [25, 2940], [33, 3360], [45, 4060], [65, 5040]]
        let f4: [[Double]] = [[8, 980], [10, 980], [12, 980], [14, 980], [16, 980], [18, 980], [20, 1120], [22, 1120], [25, 1400], [33, 2100], [45, 2940], [65, 4200]]
        let f5: [[Double]] = [[8, 1820], [9, 1820], [10, 1820], [11, 1960], [12, 1960], [13, 1960], [14, 2100], [15, 2100], [16, 2100], [18, 2240], [20, 2240], [22, 2240], [25, 2380], [33, 2800], [45, 3500], [65, 4480]]
        let fb: [[Double]] = [[35, 840], [45, 980], [55, 1120], [60, 1260], [65, 1260], [70, 1400], [75, 1400], [78, 1540], [82, 1540], [85, 1680], [92, 1680], [94, 1820], [100, 1820]]
        let z0d = Double(z0)
        let z1d = Double(z1)
        return [
            "FAN1": interpolateTable(f1, x: z0d),
            "FAN2": interpolateTable(f2, x: z0d),
            "FAN3": interpolateTable(f3, x: z0d),
            "FAN4": interpolateTable(f4, x: z0d),
            "FAN5": interpolateTable(f5, x: z0d),
            "FANA": liveFanaRpm ?? 1260.0,
            "FANB": interpolateTable(fb, x: z1d)
        ]
    }

    public static func computeDeltaTTScore(
        fans: [String: Double],
        ttRpms: [Double],
        z0: Int,
        z1: Int,
        snapshot: AcousticSnapshot? = nil,
        roomObstacleHz: [Double] = [],
        majorHarmony: Bool = false
    ) -> (cost: Double, ttDiss: Double, internalDiss: Double, bandDba: Double, matchedSwingDb: Double, intervalSummary: String) {
        let weights: [String: Double] = [
            "FAN2": 1.0, "FAN3": 1.0, "FAN5": 1.0,
            "FAN1": 0.85, "FAN4": 0.85, "FANA": 0.85
        ]
        let fanOrder = ["FAN1", "FAN2", "FAN3", "FAN4", "FAN5", "FANA"]
        let consonantTargets = [0.5, 2.0 / 3.0, 0.75, 0.8]

        var ttRaw = 0.0
        var worstClash: (cost: Double, label: String) = (0.0, "")
        var targetBeats: [Double] = []
        var targetBpfs: [Double] = []

        for (i, rpmTT) in ttRpms.enumerated() where rpmTT > 400.0 {
            let fTT = rpmTT * 11.0 / 60.0
            targetBpfs.append(fTT)
            targetBpfs.append(fTT * 2.0)
            for name in fanOrder {
                guard let rpmF = fans[name], rpmF > 400.0 else { continue }
                let w = weights[name] ?? 0.85
                let dRpm = abs(rpmF - rpmTT)
                let ratio = max(rpmF, rpmTT) / max(min(rpmF, rpmTT), 1.0)
                let rLow = min(rpmF, rpmTT) / max(rpmF, rpmTT)

                var pairPen = 0.0
                if dRpm < 190.0 {
                    let c = w * 34.0 * (1.0 - dRpm / 190.0)
                    pairPen += c
                    if c > worstClash.cost {
                        worstClash = (c, "CLASH: \(name)≈BH\(i) (\(Int(round(dRpm))) RPM)")
                    }
                } else if ratio >= 1.03 && ratio <= 1.085 {
                    let c = w * 14.0
                    pairPen += c
                    if c > worstClash.cost {
                        worstClash = (c, "M2: \(name)/BH\(i)")
                    }
                }
                let sub2a = abs(2.0 * rpmF - rpmTT)
                let sub2b = abs(rpmF - 2.0 * rpmTT)
                let minSub = min(sub2a, sub2b)
                if minSub < 100.0 {
                    let c = w * 11.0 * (1.0 - minSub / 100.0)
                    pairPen += c
                    if c > worstClash.cost {
                        worstClash = (c, "2:1 Beat: \(name)/BH\(i)")
                    }
                }
                if consonantTargets.contains(where: { abs(rLow - $0) <= 0.03 }) {
                    pairPen -= 2.5 * w
                }
                for (blades, bw) in [(7.0, 1.0), (9.0, 0.45)] {
                    let fF = rpmF * blades / 60.0
                    targetBpfs.append(fF)
                    for mTT in [1.0, 2.0] {
                        let df = abs(fTT * mTT - fF)
                        let ampTT = (mTT == 1.0) ? 1.0 : 0.45
                        pairPen += w * bw * 18.0 * plompLeveltDissonance(f1: fTT * mTT, f2: fF, a1: ampTT, a2: 0.9)
                        if df >= 0.3 && df <= 22.0 {
                            let bc = w * bw * 22.0 * (1.0 - df / 22.0)
                            pairPen += bc
                            if df >= 0.4 && df <= 20.0 {
                                targetBeats.append(df)
                            }
                            if mTT == 1.0 && blades == 7.0 && bc > worstClash.cost {
                                worstClash = (bc, "BPF: \(name)≈BH\(i)")
                            }
                        }
                    }
                }
                ttRaw += max(0.0, pairPen)
            }
        }

        // Internal loud case/rear fan + HDD/PSU + C3/C4 resonance clashes
        var intRaw = 0.0
        let fana = fans["FANA"] ?? 1400.0
        let fan1 = fans["FAN1"] ?? 0.0
        let fan2 = fans["FAN2"] ?? 0.0
        let fan3 = fans["FAN3"] ?? 0.0
        let fan4 = fans["FAN4"] ?? 0.0
        let fan5 = fans["FAN5"] ?? 0.0

        for name in ["FAN1", "FAN2", "FAN3", "FAN4", "FAN5"] {
            guard let rpm = fans[name], rpm > 400.0, fana > 400.0 else { continue }
            let d = abs(rpm - fana)
            let r = max(rpm, fana) / max(min(rpm, fana), 1.0)
            if d < 140.0 {
                let c = 22.0 * (1.0 - d / 140.0)
                intRaw += c
                if c > worstClash.cost {
                    worstClash = (c, "CLASH: \(name)≈FANA")
                }
            } else if r >= 1.03 && r <= 1.14 {
                intRaw += 10.0
            }
        }
        let chassisPairs: [(String, Double, String, Double)] = [
            ("FAN2", fan2, "FAN3", fan3),
            ("FAN2", fan2, "FAN5", fan5),
            ("FAN3", fan3, "FAN5", fan5),
        ]
        for (nA, rA, nB, rB) in chassisPairs where rA > 400.0 && rB > 400.0 {
            let d = abs(rA - rB)
            let r = max(rA, rB) / max(min(rA, rB), 1.0)
            if d < 120.0 {
                let c = 14.0 * (1.0 - d / 120.0)
                intRaw += c
                if c > worstClash.cost {
                    worstClash = (c, "UNISON:\(nA)≈\(nB)")
                }
            } else if r >= 1.03 && r <= 1.14 {
                intRaw += 8.0
            }
        }
        if fan1 > 400.0 && abs(fan1 * 7.0 / 60.0 - 120.0) <= 4.0 {
            intRaw += 6.0
        }
        if fan5 > 400.0 && abs(fan5 * 7.0 / 60.0 - 250.0) <= 8.0 {
            intRaw += 8.0
        }
        var cPen = 0.0
        if fan4 > 400.0 && abs(fan4 * 7.0 / 60.0 - 130.81) <= 5.5 {
            cPen += 12.0
        }
        if fan5 > 400.0 && abs(fan5 * 7.0 / 60.0 - 261.63) <= 12.0 {
            cPen += 14.0
        }
        if cPen > 0.0 {
            intRaw += cPen
            if cPen > worstClash.cost {
                worstClash = (cPen, "RES:C3/C4(FAN4+FAN5)")
            }
        }
        for name in ["FAN2", "FAN3"] {
            let rf = fans[name] ?? 0.0
            if rf >= 2240.0 {
                let c = 8.0 + 10.0 * min(2.0, (rf - 2240.0) / 300.0)
                intRaw += c
                if c >= 12.0 && c > worstClash.cost {
                    worstClash = (c, "LOUD:\(name)>=\(Int(rf))")
                }
            }
        }

        // Cross-machine obstacle clash check (Alpha, Beta, Zeta harmonics colliding with Delta z0 case/rear fans)
        var crossRoomPen = 0.0
        if !roomObstacleHz.isEmpty {
            let cleanRoom = Array(Set(roomObstacleHz.filter { $0 >= 100.0 && $0 <= 3600.0 }.map { round($0) })).sorted()
            for name in fanOrder {
                guard let rpmF = fans[name], rpmF > 400.0 else { continue }
                let w = weights[name] ?? 0.85
                for blades in [7.0, 9.0] {
                    let f1 = rpmF * blades / 60.0
                    for mult in [1.0, 2.0] {
                        let fCheck = f1 * mult
                        let mhWeight = (mult == 1.0 && blades == 7.0) ? 1.0 : 0.45
                        for fObs in cleanRoom {
                            let dfObs = abs(fCheck - fObs)
                            if dfObs <= 18.0 {
                                crossRoomPen += w * mhWeight * 16.0 * (1.0 - dfObs / 18.0)
                            }
                        }
                    }
                }
            }
        }

        var majorAdj = 0.0
        if majorHarmony {
            let f2 = (fans["FAN2"] ?? 0.0) * 7.0 / 60.0
            let f5 = (fans["FAN5"] ?? 0.0) * 7.0 / 60.0
            for fCase in [f2, f5] where fCase > 60.0 {
                for rpmTT in ttRpms where rpmTT > 400.0 {
                    majorAdj += 0.20 * majorIntervalCost(f1: fCase, f2: rpmTT * 11.0 / 60.0).cost
                }
                for fObs in roomObstacleHz where fObs > 100.0 && fObs <= 2200.0 {
                    majorAdj += 0.15 * majorIntervalCost(f1: fCase, f2: fObs).cost
                }
            }
            majorAdj = max(-12.0, min(20.0, majorAdj))
        }

        let ttDiss = min(100.0, max(0.0, ttRaw))
        let internalDiss = min(100.0, max(0.0, intRaw + crossRoomPen))
        let dutyCost = 0.70 * Double(z0) + 0.16 * pow(max(0.0, Double(z0) - 12.0), 2.0)

        let bandDba: Double
        let matchedSwingDb: Double
        let totalCost: Double
        if let snap = snapshot {
            var levels: [Double] = []
            for pk in snap.topPeaks {
                if targetBpfs.contains(where: { abs($0 - pk.freqHz) <= 22.0 }) {
                    levels.append(pk.levelDba)
                }
            }
            if !levels.isEmpty {
                let pSum = levels.map { pow(10.0, $0 / 10.0) }.reduce(0.0, +)
                bandDba = 10.0 * log10(max(pSum, 1e-12))
            } else {
                bandDba = snap.splDba - 10.0
            }
            var maxMod = 0.0
            for bp in snap.beatSpectrum where targetBeats.contains(where: { abs($0 - bp.freqHz) <= 3.0 }) {
                maxMod = max(maxMod, bp.modDepthPct)
            }
            var interSwing = 0.0
            if let inter = snap.dominantInterference, inter.carrierHz >= 80.0 && inter.carrierHz <= 3600.0 {
                interSwing = inter.swingDb
            }
            let baseSwing = maxMod > 0.0 ? min(snap.narrowbandSwingDb, max(3.0, maxMod * 0.55)) : snap.narrowbandSwingDb * 0.5
            matchedSwingDb = max(baseSwing, interSwing)
            let smoothAdj = (0.12 * snap.hfWhineScore) - (4.0 * snap.spectralFlatness)
            totalCost = 0.38 * ttDiss + 0.20 * internalDiss + 0.24 * max(0.0, bandDba + 90.0) + 0.18 * min(100.0, matchedSwingDb * 3.5) + 0.5 * dutyCost + smoothAdj + majorAdj
        } else {
            bandDba = -55.0
            matchedSwingDb = 0.0
            totalCost = 0.58 * ttDiss + 0.27 * internalDiss + dutyCost + majorAdj
        }

        let summary: String
        if worstClash.cost >= 10.0 {
            summary = worstClash.label
        } else if ttRpms.allSatisfy({ $0 <= 400.0 }) {
            summary = "Case quiet"
        } else {
            summary = "Case/Rear clear of BH0/1"
        }
        return (totalCost, ttDiss, internalDiss, bandDba, matchedSwingDb, summary)
    }

    private static func downsampleSpectrum(dbaArr: [Double], df: Double, fMin: Double, fMax: Double, targetBins: Int) -> ([Double], [Double]) {
        let k0 = max(1, Int(floor(fMin / df)))
        let k1 = min(dbaArr.count - 1, Int(ceil(fMax / df)))
        guard k1 > k0 else { return ([], []) }
        let total = k1 - k0 + 1
        let step = max(1, total / targetBins)
        var hz: [Double] = []
        var db: [Double] = []
        var k = k0
        while k <= k1 {
            let hi = min(k1, k + step - 1)
            var bestK = k
            var bestVal = dbaArr[k]
            if hi > k {
                for j in (k + 1)...hi where dbaArr[j] > bestVal {
                    bestVal = dbaArr[j]
                    bestK = j
                }
            }
            hz.append(Double(bestK) * df)
            db.append(bestVal)
            k += step
        }
        return (hz, db)
    }

    public static func musicalNote(forHz f: Double) -> String {
        guard f > 15.0 && f.isFinite else { return "--" }
        let midi = 69.0 + 12.0 * log2(f / 440.0)
        let notes = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
        let mRound = Int(round(midi))
        let cents = Int(round((midi - Double(mRound)) * 100.0))
        let idx = ((mRound % 12) + 12) % 12
        let oct = (mRound / 12) - 1
        return String(format: "%@%d %+dc", notes[idx], oct, cents)
    }

    public static func bandpassFilter(
        samples x: [Float],
        sampleRate: Double = 48_000.0,
        lowHz: Double,
        highHz: Double,
        gainBoost: Float = 4.0
    ) -> [Float] {
        let n = x.count
        guard n >= 1024 else { return [] }
        let log2m = max(11, min(19, Int(ceil(log2(Double(n))))))
        let m = 1 << log2m
        let halfM = m / 2
        let df = sampleRate / Double(m)

        var padded = [Float](repeating: 0, count: m)
        for i in 0..<n { padded[i] = x[i] }
        var re = [Float](repeating: 0, count: halfM)
        var im = [Float](repeating: 0, count: halfM)
        let setup = vDSP_create_fftsetup(vDSP_Length(log2m), FFTRadix(kFFTRadix2))!
        defer { vDSP_destroy_fftsetup(setup) }

        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                padded.withUnsafeBufferPointer { pp in
                    pp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfM) { cptr in
                        vDSP_ctoz(cptr, 2, &split, 1, vDSP_Length(halfM))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, vDSP_Length(log2m), FFTDirection(FFT_FORWARD))
            }
        }

        let taper = max(4.0, min(20.0, (highHz - lowHz) * 0.15))
        re[0] = 0; im[0] = 0
        for k in 1..<halfM {
            let f = Double(k) * df
            var g = 0.0
            if f >= lowHz && f <= highHz {
                g = 1.0
                if f < lowHz + taper {
                    g = 0.5 * (1.0 - cos(.pi * (f - lowHz) / taper))
                } else if f > highHz - taper {
                    g = 0.5 * (1.0 - cos(.pi * (highHz - f) / taper))
                }
            }
            let gf = Float(g)
            re[k] *= gf
            im[k] *= gf
        }

        var outPacked = [Float](repeating: 0, count: m)
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                vDSP_fft_zrip(setup, &split, 1, vDSP_Length(log2m), FFTDirection(FFT_INVERSE))
                outPacked.withUnsafeMutableBufferPointer { outp in
                    outp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfM) { cptr in
                        vDSP_ztoc(&split, 1, cptr, 2, vDSP_Length(halfM))
                    }
                }
            }
        }

        let inv2M = Float(1.0 / Double(2 * m))
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n { out[i] = outPacked[i] * inv2M }
        var rmsSq: Float = 0
        vDSP_measqv(out, 1, &rmsSq, vDSP_Length(n))
        let rms = max(sqrt(rmsSq), 1e-6)
        let normGain = min(gainBoost * 4.0, 0.14 / rms)
        let fade = min(n / 6, Int(sampleRate * 0.04))
        for i in 0..<n {
            var s = Float(tanh(Double(out[i] * normGain)))
            if fade > 0 {
                if i < fade { s *= Float(i) / Float(fade) }
                else if i >= n - fade { s *= Float(n - 1 - i) / Float(fade) }
            }
            out[i] = s * 0.75
        }
        return out
    }

    public static func computeWarbleHunterScore(
        snapshot: AcousticSnapshot,
        mode: WarbleHuntMode = .lowMid
    ) -> (score: Double, maxWarbleSwing: Double, maxWarbleHz: Double, maxWarbleBand: String, bassPeakDb: Double) {
        let filteredBands: [WarbleBandMetric]
        switch mode {
        case .lowMid:
            filteredBands = snapshot.warbleBands.filter { $0.lowHz < 520.0 }
        case .fullSpectrum:
            filteredBands = snapshot.warbleBands
        case .alphaBetaHF:
            filteredBands = snapshot.warbleBands.filter { $0.lowHz >= 520.0 }
        }
        let targetBands = filteredBands.isEmpty ? snapshot.warbleBands : filteredBands
        let worstBand = targetBands.max { ($0.swingDb + 0.35 * $0.modDepthPct) < ($1.swingDb + 0.35 * $1.modDepthPct) }
        let maxSwing = worstBand?.swingDb ?? snapshot.narrowbandSwingDb
        let maxWarbleHz = worstBand?.warbleHz ?? snapshot.dominantBeatHz
        let maxBandLbl = worstBand?.label ?? "Broadband"
        let modDepth = worstBand?.modDepthPct ?? snapshot.dominantBeatDepthPct
        let bassPeakDb = snapshot.topPeaks.filter { $0.freqHz >= 90.0 && $0.freqHz <= 270.0 }.map { $0.levelDb }.max() ?? -72.0
        let warbleTerm = 2.6 * maxSwing + 0.45 * min(60.0, modDepth)
        let splTerm = 0.75 * max(0.0, snapshot.splDba + 90.0)
        let bassTerm = 0.30 * max(0.0, bassPeakDb + 80.0)
        let extraTerm: Double
        switch mode {
        case .lowMid:
            extraTerm = 0.0
        case .fullSpectrum:
            extraTerm = 0.38 * snapshot.hfWhineScore + 10.0 * (1.0 - snapshot.spectralFlatness)
        case .alphaBetaHF:
            extraTerm = 0.55 * snapshot.hfWhineScore + 0.16 * snapshot.dissonanceScore + 12.0 * (1.0 - snapshot.spectralFlatness)
        }
        let total = warbleTerm + splTerm + bassTerm + 0.12 * snapshot.dissonanceScore + extraTerm
        return (total, maxSwing, maxWarbleHz, maxBandLbl, bassPeakDb)
    }

    public static func diagnoseRoomClashes(snapshot: AcousticSnapshot) -> RoomClashDiagnosis {
        let lowMidBands = snapshot.warbleBands.filter { $0.lowHz < 520.0 }
        let highBands = snapshot.warbleBands.filter { $0.lowHz >= 520.0 }
        let worstLow = lowMidBands.max { ($0.swingDb + 0.3 * $0.modDepthPct) < ($1.swingDb + 0.3 * $1.modDepthPct) }
        let worstHigh = highBands.max { ($0.swingDb + 0.3 * $0.modDepthPct) < ($1.swingDb + 0.3 * $1.modDepthPct) }
        let worstOverall = snapshot.warbleBands.max { ($0.swingDb + 0.3 * $0.modDepthPct) < ($1.swingDb + 0.3 * $1.modDepthPct) }

        if snapshot.spectralFlatness >= 0.40 && snapshot.hfWhineScore < 20.0 {
            let wBand = worstOverall?.label ?? "Broadband"
            let wSwing = worstOverall?.swingDb ?? snapshot.narrowbandSwingDb
            return RoomClashDiagnosis(
                severity: "ok",
                headline: String(format: "Room Smooth (flatness %.0f%%, HF whine %.0f/100)", snapshot.spectralFlatness * 100.0, snapshot.hfWhineScore),
                detail: String(format: "Smooth broadband air • HF whine %.0f/100 • Flatness %.0f%%", snapshot.hfWhineScore, snapshot.spectralFlatness * 100.0),
                recommendedTarget: "none",
                worstBand: wBand,
                worstSwingDb: wSwing,
                hfWhineScore: snapshot.hfWhineScore
            )
        }

        let lowHot = (worstLow?.swingDb ?? 0.0) >= 7.5 && (worstLow?.modDepthPct ?? 0.0) >= 15.0
        let highHot = (worstHigh?.swingDb ?? 0.0) >= 7.5 && (worstHigh?.modDepthPct ?? 0.0) >= 15.0
        let hfHot = snapshot.hfWhineScore >= 42.0

        var interIsDelta = false
        var interIsAlphaBeta = false
        if let inter = snapshot.dominantInterference, inter.modDepthPct >= 14.0 || inter.f2Hz != nil {
            let sAll = "\(inter.source1) \(inter.source2) \(inter.bandLabel)".lowercased()
            if sAll.contains("delta") || sAll.contains("bh") || inter.carrierHz < 520.0 {
                interIsDelta = true
            }
            if sAll.contains("alpha") || sAll.contains("beta") || sAll.contains("psu") || inter.carrierHz >= 520.0 {
                interIsAlphaBeta = true
            }
        }

        let lowAlert = lowHot || interIsDelta
        let highAlert = highHot || hfHot || interIsAlphaBeta

        if lowAlert && highAlert {
            let wBand = worstOverall?.label ?? "Multi-Band"
            let wSwing = worstOverall?.swingDb ?? snapshot.narrowbandSwingDb
            let hfTxt = snapshot.hfPeakHz.map { String(format: " + HF %.0f Hz", $0) } ?? ""
            return RoomClashDiagnosis(
                severity: "alert",
                headline: String(format: "Fleet Warble (%@ %.1f Hz, %.1f dB%@)", wBand, worstOverall?.warbleHz ?? snapshot.dominantBeatHz, wSwing, hfTxt),
                detail: String(format: "Both Delta low/mid and α+β high bands active • HF %.0f/100 • Flat %.0f%%", snapshot.hfWhineScore, snapshot.spectralFlatness * 100.0),
                recommendedTarget: "fleet",
                worstBand: wBand,
                worstSwingDb: wSwing,
                hfWhineScore: snapshot.hfWhineScore
            )
        } else if highAlert {
            let wBand = worstHigh?.label ?? "HF / Upper"
            let wSwing = max(worstHigh?.swingDb ?? 0.0, snapshot.dominantInterference?.swingDb ?? 0.0)
            let carrier = worstHigh?.carrierHz ?? snapshot.hfPeakHz ?? 0.0
            let wHz = worstHigh?.warbleHz ?? snapshot.dominantBeatHz
            let headline = (highHot || interIsAlphaBeta)
                ? String(format: "α+β HF Warble (%.1f Hz @ %.0f Hz, %.1f dB swing)", wHz, carrier, wSwing)
                : String(format: "HF Whine @ %.0f Hz (%.0f/100)", snapshot.hfPeakHz ?? carrier, snapshot.hfWhineScore)
            return RoomClashDiagnosis(
                severity: "alert",
                headline: headline,
                detail: String(format: "%@ • HF %.0f/100 • Flatness %.0f%% — recommend α+β Warble & HF Hunt", wBand, snapshot.hfWhineScore, snapshot.spectralFlatness * 100.0),
                recommendedTarget: "alphaBeta",
                worstBand: wBand,
                worstSwingDb: wSwing,
                hfWhineScore: snapshot.hfWhineScore
            )
        } else if lowAlert {
            let wBand = worstLow?.label ?? "Case / TT"
            let wSwing = max(worstLow?.swingDb ?? 0.0, snapshot.dominantInterference?.swingDb ?? 0.0)
            let wHz = worstLow?.warbleHz ?? snapshot.dominantBeatHz
            return RoomClashDiagnosis(
                severity: "alert",
                headline: String(format: "Delta/TT Warble (%.1f Hz in %@, %.1f dB swing)", wHz, wBand, wSwing),
                detail: String(format: "Low/mid clash detected • Flatness %.0f%% — recommend Delta Warble Hunt", snapshot.spectralFlatness * 100.0),
                recommendedTarget: "delta",
                worstBand: wBand,
                worstSwingDb: wSwing,
                hfWhineScore: snapshot.hfWhineScore
            )
        }

        let wBand = worstOverall?.label ?? "Broadband"
        let wSwing = worstOverall?.swingDb ?? snapshot.narrowbandSwingDb
        let warn = wSwing >= 5.0 || snapshot.hfWhineScore >= 28.0
        return RoomClashDiagnosis(
            severity: warn ? "watch" : "ok",
            headline: String(format: warn ? "Mild %@ (%.1f dB swing)" : "Room Smooth (flatness %.0f%%, HF whine %.0f/100)",
                             warn ? wBand : snapshot.spectralFlatness * 100.0,
                             warn ? wSwing : snapshot.hfWhineScore),
            detail: String(format: "Worst swing %.1f dB (%@) • HF whine %.0f/100 • Flatness %.0f%%", wSwing, wBand, snapshot.hfWhineScore, snapshot.spectralFlatness * 100.0),
            recommendedTarget: "none",
            worstBand: wBand,
            worstSwingDb: wSwing,
            hfWhineScore: snapshot.hfWhineScore
        )
    }

    // Build AcousticFingerprint from calibration sweep steps
    public static func buildFingerprint(host: String, steps: [CalibrationStep], staticBackgroundHz: [Double]) -> AcousticFingerprint {
        let sorted = steps.sorted { $0.pwm < $1.pwm }
        let pwmToRpm = sorted.compactMap { s in s.rpm.map { [Double(s.pwm), $0] } }
        let pwmToDba = sorted.map { [Double($0.pwm), $0.splDba] }
        let pwmToBpf = sorted.compactMap { s in s.dominantBpfHz.map { [Double(s.pwm), $0] } }

        // Infer blade count from slope d(BPF)/d(RPM) across step pairs
        var bladeEstimates: [Int] = []
        for i in 0..<sorted.count {
            for j in (i + 1)..<sorted.count {
                if let r1 = sorted[i].rpm, let r2 = sorted[j].rpm,
                   let b1 = sorted[i].dominantBpfHz, let b2 = sorted[j].dominantBpfHz,
                   abs(r2 - r1) >= 400.0 && b2 > b1 {
                    let est = Int(round(60.0 * (b2 - b1) / (r2 - r1)))
                    if [4, 5, 6, 7, 8, 9, 10, 11, 13].contains(est) {
                        bladeEstimates.append(est)
                    }
                }
            }
        }
        let blades: Int
        if let mostCommon = Dictionary(grouping: bladeEstimates, by: { $0 }).max(by: { $0.value.count < $1.value.count })?.key {
            blades = mostCommon
        } else {
            blades = 7
        }

        let resonant = sorted.filter { $0.resonanceExcessDb >= 3.0 }.map { $0.pwm }
        return AcousticFingerprint(
            host: host,
            inferredBladeCount: blades,
            pwmToRpm: pwmToRpm,
            pwmToDba: pwmToDba,
            pwmToBpfHz: pwmToBpf,
            resonantPwms: resonant,
            staticBackgroundPeaksHz: staticBackgroundHz,
            steps: sorted
        )
    }

    public static func interpolateTable(_ pts: [[Double]], x: Double) -> Double {
        guard !pts.isEmpty else { return 0.0 }
        let s = pts.sorted { $0[0] < $1[0] }
        if s.count == 1 { return s[0][1] }
        if x <= s[0][0] {
            let (x0, y0) = (s[0][0], s[0][1])
            let (x1, y1) = (s[1][0], s[1][1])
            return y0 + (y1 - y0) * (x - x0) / max(x1 - x0, 1e-6)
        }
        if x >= s[s.count - 1][0] {
            let (x0, y0) = (s[s.count - 2][0], s[s.count - 2][1])
            let (x1, y1) = (s[s.count - 1][0], s[s.count - 1][1])
            return y0 + (y1 - y0) * (x - x0) / max(x1 - x0, 1e-6)
        }
        for i in 0..<(s.count - 1) {
            let (x0, y0) = (s[i][0], s[i][1])
            let (x1, y1) = (s[i + 1][0], s[i + 1][1])
            if x >= x0 && x <= x1 {
                return y0 + (y1 - y0) * (x - x0) / max(x1 - x0, 1e-6)
            }
        }
        return s.last![1]
    }
}

public enum AcousticOptimizer {
    public static func suggestTopChords(
        alpha: AcousticFingerprint,
        beta: AcousticFingerprint,
        alphaMinPwm: Int = 66,
        alphaMaxPwm: Int = 86,
        betaMinPwm: Int = 52,
        betaMaxPwm: Int = 78,
        maxCandidates: Int = 6,
        majorHarmony: Bool = false
    ) -> [ChordCandidate] {
        var all: [ChordCandidate] = []
        let bg = Array(Set((alpha.staticBackgroundPeaksHz + beta.staticBackgroundPeaksHz).map { round($0) }))

        for pa in alphaMinPwm...alphaMaxPwm {
            let rpmA = AcousticEngine.interpolateTable(alpha.pwmToRpm, x: Double(pa))
            let dbaA = alpha.pwmToDba.isEmpty ? -50.0 : AcousticEngine.interpolateTable(alpha.pwmToDba, x: Double(pa))
            let bpfA = rpmA / 60.0 * Double(alpha.inferredBladeCount)
            let resPenA = alpha.resonantPwms.contains(pa) ? 12.0 : 0.0

            for pb in betaMinPwm...betaMaxPwm {
                let rpmB = AcousticEngine.interpolateTable(beta.pwmToRpm, x: Double(pb))
                let dbaB = beta.pwmToDba.isEmpty ? -50.0 : AcousticEngine.interpolateTable(beta.pwmToDba, x: Double(pb))
                let bpfB = rpmB / 60.0 * Double(beta.inferredBladeCount)
                let resPenB = beta.resonantPwms.contains(pb) ? 12.0 : 0.0

                // Multi-harmonic (1x..4x) Plomp-Levelt interaction between alpha, beta, and static/room background tones
                let harmonics: [(Double, Double)] = [(1.0, 1.0), (2.0, 0.45), (3.0, 0.25), (4.0, 0.15)]
                var diss = 0.0
                for (ha, wa) in harmonics {
                    for (hb, wb) in harmonics {
                        let f1 = bpfA * ha
                        let f2 = bpfB * hb
                        if f1 > 7500.0 || f2 > 7500.0 { continue }
                        let w = min(wa, wb)
                        diss += AcousticEngine.plompLeveltDissonance(f1: f1, f2: f2, a1: w, a2: w)
                    }
                }
                for fBg in bg where fBg > 100.0 && fBg <= 7200.0 {
                    for (h, wh) in harmonics {
                        if bpfA * h <= 7200.0 {
                            diss += 0.55 * wh * AcousticEngine.plompLeveltDissonance(f1: bpfA * h, f2: fBg, a1: 1.0, a2: 0.8)
                        }
                        if bpfB * h <= 7200.0 {
                            diss += 0.55 * wh * AcousticEngine.plompLeveltDissonance(f1: bpfB * h, f2: fBg, a1: 1.0, a2: 0.8)
                        }
                    }
                }

                // Explicit penalty against unison beat (<40 Hz), harmonic beats (<24 Hz at 2x..4x), or second-interval clashes
                let df = abs(bpfA - bpfB)
                let ratio = max(bpfA, bpfB) / max(min(bpfA, bpfB), 1.0)
                var beatPenalty = 0.0
                if df < 40.0 {
                    beatPenalty += 35.0 * (1.0 - df / 40.0)
                }
                if ratio >= 1.03 && ratio <= 1.165 {
                    beatPenalty += 18.0
                }
                for (ha, wa) in harmonics where ha > 1.0 {
                    for (hb, wb) in harmonics {
                        let dfH = abs(bpfA * ha - bpfB * hb)
                        if dfH < 24.0 && bpfA * ha <= 7200.0 && bpfB * hb <= 7200.0 {
                            beatPenalty += min(wa, wb) * 24.0 * (1.0 - dfH / 24.0)
                        }
                    }
                }
                let predDissScore = min(100.0, diss * 105.0 + beatPenalty)

                // Consonant bonus: pure Major intervals (1:2, 3:5, 2:3 P5, 3:4 P4, 4:5 M3)
                let rLow = min(rpmA, rpmB) / max(rpmA, rpmB)
                let knownConsonant: [(Double, String)] = majorHarmony
                    ? [(0.5, "1:2 Oct"), (0.6, "3:5 M6"), (2.0 / 3.0, "2:3 P5"), (0.75, "3:4 P4"), (0.8, "4:5 M3")]
                    : [(0.5, "1:2"), (2.0 / 3.0, "2:3"), (0.75, "3:4"), (0.8, "4:5"), (5.0 / 6.0, "5:6")]
                var bestConsDist = 9.9
                var rLabel = String(format: "%.2f", rLow)
                for (tgt, lbl) in knownConsonant {
                    let dist = abs(rLow - tgt)
                    if dist < bestConsDist {
                        bestConsDist = dist
                        if dist < 0.025 { rLabel = lbl }
                    }
                }
                let consWeight = majorHarmony ? 10.0 : 6.0
                let consBonus = bestConsDist < 0.022 ? -consWeight * (1.0 - bestConsDist / 0.022) : 0.0
                let splCost = 0.30 * max(0.0, 0.5 * (dbaA + dbaB) + 85.0)
                let dutyBias = 0.08 * Double(pa + pb)
                let totalCost = predDissScore + resPenA + resPenB + splCost + dutyBias + consBonus

                all.append(ChordCandidate(
                    alphaPwm: pa,
                    betaPwm: pb,
                    alphaEstRpm: rpmA,
                    betaEstRpm: rpmB,
                    ratioLabel: rLabel,
                    predictedCost: totalCost,
                    predictedDissonance: predDissScore,
                    predictedBeatHz: df < 40.0 ? df : 0.0,
                    measuredDba: nil,
                    measuredDissonance: nil,
                    measuredBeatHz: nil,
                    measuredSwingDb: nil,
                    measuredCost: nil,
                    note: bestConsDist < 0.02 ? "Consonant \(rLabel)" : "Quiet offset"
                ))
            }
        }

        all.sort { $0.predictedCost < $1.predictedCost }
        var picked: [ChordCandidate] = []
        for c in all {
            let tooClose = picked.contains { abs($0.alphaPwm - c.alphaPwm) <= 2 && abs($0.betaPwm - c.betaPwm) <= 2 }
            if !tooClose {
                picked.append(c)
                if picked.count >= maxCandidates { break }
            }
        }
        return picked
    }

    public static func synthesizeScalingCurves(
        alpha: AcousticFingerprint,
        beta: AcousticFingerprint,
        staticBgHz: [Double],
        liveWinner: ChordCandidate? = nil,
        currentAlphaTctl: Double? = nil,
        currentBetaTctl: Double? = nil,
        majorHarmony: Bool = false
    ) -> SynthesizedCurves {
        let cleanBg = Array(Set((staticBgHz + alpha.staticBackgroundPeaksHz + beta.staticBackgroundPeaksHz)
            .filter { $0 > 100.0 }
            .map { round($0) })).sorted()
        let knownConsonant: [(Double, String)] = majorHarmony
            ? [(0.5, "1:2"), (0.6, "3:5"), (2.0 / 3.0, "2:3"), (0.75, "3:4"), (0.8, "4:5")]
            : [(0.5, "1:2"), (2.0 / 3.0, "2:3"), (0.75, "3:4"), (0.8, "4:5"), (5.0 / 6.0, "5:6")]

        // 7-rung thermal operating envelope: cooler Alpha (<85C target, emergency 90C) paired with Beta (55..94C)
        let rungSpecs: [(tempC: Int, alphaTempC: Int, loA: Int, hiA: Int, loB: Int, hiB: Int)] = [
            (55, 55, 42, 48, 34, 42),
            (70, 70, 54, 62, 42, 50),
            (78, 76, 64, 72, 46, 56),
            (84, 80, 74, 82, 52, 62),
            (88, 84, 84, 92, 58, 68),
            (91, 87, 92, 98, 70, 82),
            (94, 90, 100, 100, 100, 100)
        ]

        var prevA = 40
        var prevB = 32
        var rungs: [CurveRungPlan] = []
        var winnerRatioCounts: [String: Int] = [:]

        for spec in rungSpecs {
            if spec.tempC >= 94 {
                let rpmA = max(1200.0, AcousticEngine.interpolateTable(alpha.pwmToRpm, x: 100.0))
                let rpmB = max(1200.0, AcousticEngine.interpolateTable(beta.pwmToRpm, x: 100.0))
                rungs.append(CurveRungPlan(
                    tempC: spec.tempC,
                    alphaTempC: spec.alphaTempC,
                    alphaPwm: 100,
                    betaPwm: 100,
                    alphaEstRpm: rpmA,
                    betaEstRpm: rpmB,
                    ratioLabel: "EMERG",
                    controllableCost: 0.0,
                    note: "Thermal cap"
                ))
                continue
            }

            let minA = min(spec.hiA, max(spec.loA, prevA + 2))
            let maxA = max(minA, spec.hiA)
            let minB = min(spec.hiB, max(spec.loB, prevB + 2))
            let maxB = max(minB, spec.hiB)

            var bestChoice: (pa: Int, pb: Int, rpmA: Double, rpmB: Double, rLabel: String, cost: Double, note: String)? = nil

            for pa in minA...maxA {
                let rpmA = max(1200.0, AcousticEngine.interpolateTable(alpha.pwmToRpm, x: Double(pa)))
                let dbaA = alpha.pwmToDba.isEmpty ? -52.0 : AcousticEngine.interpolateTable(alpha.pwmToDba, x: Double(pa))
                let bpfA = rpmA / 60.0 * Double(alpha.inferredBladeCount)
                let resPenA = alpha.resonantPwms.contains(pa) ? 18.0 : 0.0

                for pb in minB...maxB {
                    let rpmB = max(1200.0, AcousticEngine.interpolateTable(beta.pwmToRpm, x: Double(pb)))
                    let dbaB = beta.pwmToDba.isEmpty ? -53.0 : AcousticEngine.interpolateTable(beta.pwmToDba, x: Double(pb))
                    let bpfB = rpmB / 60.0 * Double(beta.inferredBladeCount)
                    let resPenB = beta.resonantPwms.contains(pb) ? 18.0 : 0.0

                    // Unison rejection across operating rungs
                    let rpmSep = abs(rpmA - rpmB)
                    let unisonPen = rpmSep < 420.0 ? (45.0 * (1.0 - rpmSep / 420.0)) : 0.0

                    let harmonics: [(Double, Double)] = [(1.0, 1.0), (2.0, 0.45), (3.0, 0.25), (4.0, 0.15)]
                    var diss = 0.0
                    for (ha, wa) in harmonics {
                        for (hb, wb) in harmonics {
                            let f1 = bpfA * ha
                            let f2 = bpfB * hb
                            if f1 > 7500.0 || f2 > 7500.0 { continue }
                            let w = min(wa, wb)
                            diss += AcousticEngine.plompLeveltDissonance(f1: f1, f2: f2, a1: w, a2: w)
                        }
                    }
                    let dfPair = abs(bpfA - bpfB)
                    let rPair = max(bpfA, bpfB) / max(min(bpfA, bpfB), 1.0)
                    var beatPen = (dfPair < 40.0) ? (35.0 * (1.0 - dfPair / 40.0)) : 0.0
                    if rPair >= 1.03 && rPair <= 1.165 { beatPen += 18.0 }
                    for (ha, wa) in harmonics where ha > 1.0 {
                        for (hb, wb) in harmonics {
                            let dfH = abs(bpfA * ha - bpfB * hb)
                            if dfH < 24.0 && bpfA * ha <= 7200.0 && bpfB * hb <= 7200.0 {
                                beatPen += min(wa, wb) * 24.0 * (1.0 - dfH / 24.0)
                            }
                        }
                    }

                    // Static delta / zeta / PSU clash avoidance across 1x..4x harmonics
                    var staticPen = 0.0
                    for fBg in cleanBg where fBg <= 7200.0 {
                        for (h, wh) in harmonics {
                            if bpfA * h <= 7200.0 {
                                diss += 0.55 * wh * AcousticEngine.plompLeveltDissonance(f1: bpfA * h, f2: fBg, a1: 1.0, a2: 0.75)
                            }
                            if bpfB * h <= 7200.0 {
                                diss += 0.55 * wh * AcousticEngine.plompLeveltDissonance(f1: bpfB * h, f2: fBg, a1: 1.0, a2: 0.75)
                            }
                        }
                        for bpf in [bpfA, bpfB] {
                            for (h, wh) in harmonics {
                                let fh = bpf * h
                                if fh > 7200.0 { continue }
                                let dfBg = abs(fh - fBg)
                                let rBg = max(fh, fBg) / max(min(fh, fBg), 1.0)
                                if dfBg <= 25.0 {
                                    staticPen += wh * 14.0 * (1.0 - dfBg / 25.0)
                                } else if h <= 2.0 && rBg >= 1.03 && rBg <= 1.15 {
                                    staticPen += wh * 7.0
                                }
                            }
                        }
                    }

                    let rLow = min(rpmA, rpmB) / max(rpmA, rpmB)
                    var bestConsDist = 9.9
                    var rLabel = String(format: "%.2f", rLow)
                    for (tgt, lbl) in knownConsonant {
                        let dist = abs(rLow - tgt)
                        if dist < bestConsDist {
                            bestConsDist = dist
                            if dist < 0.025 { rLabel = lbl }
                        }
                    }
                    let consBonus = bestConsDist < 0.022 ? -(majorHarmony ? 10.0 : 7.0) * (1.0 - bestConsDist / 0.022) : 0.0
                    let splCost = 0.25 * max(0.0, 0.5 * (dbaA + dbaB) + 85.0)
                    let dutyBias = 0.05 * Double(pa + pb)

                    // Live empirical anchor bonus around current/operating rungs
                    var anchorBonus = 0.0
                    if let w = liveWinner, (spec.tempC == 84 || spec.tempC == 88) {
                        let dA = abs(pa - w.alphaPwm)
                        let dB = abs(pb - w.betaPwm)
                        if dA <= 4 && dB <= 4 {
                            anchorBonus = -8.0 * (1.0 - Double(dA + dB) / 10.0)
                        }
                    }
                    // Gentle thermal bias if a node is currently running warm
                    var thermalAdj = 0.0
                    if let ta = currentAlphaTctl, ta >= 86.0 && spec.tempC >= 84 {
                        thermalAdj -= Double(pa - minA) * 0.25
                    }
                    if let tb = currentBetaTctl, tb >= 86.0 && spec.tempC >= 84 {
                        thermalAdj -= Double(pb - minB) * 0.25
                    }

                    let total = min(100.0, diss * 95.0 + beatPen) + staticPen + unisonPen + resPenA + resPenB + splCost + dutyBias + consBonus + anchorBonus + thermalAdj
                    let note = (anchorBonus < -2.0) ? "Live anchor" : (bestConsDist < 0.02 ? "Consonant \(rLabel)" : "Static-safe offset")
                    if bestChoice == nil || total < bestChoice!.cost {
                        bestChoice = (pa, pb, rpmA, rpmB, rLabel, total, note)
                    }
                }
            }

            if let pick = bestChoice {
                prevA = pick.pa
                prevB = pick.pb
                if ["1:2", "2:3", "3:4", "4:5", "5:6"].contains(pick.rLabel) {
                    winnerRatioCounts[pick.rLabel, default: 0] += 1
                }
                rungs.append(CurveRungPlan(
                    tempC: spec.tempC,
                    alphaTempC: spec.alphaTempC,
                    alphaPwm: pick.pa,
                    betaPwm: pick.pb,
                    alphaEstRpm: pick.rpmA,
                    betaEstRpm: pick.rpmB,
                    ratioLabel: pick.rLabel,
                    controllableCost: pick.cost,
                    note: pick.note
                ))
            }
        }

        let alphaCurve = rungs.map { "\($0.alphaTempC):\($0.alphaPwm)" }.joined(separator: ",")
        let betaCurve = rungs.map { "\($0.tempC):\($0.betaPwm)" }.joined(separator: ",")
        // Strict non-unison ratios: NEVER include 1.0; in Major Harmony omit 5:6 Minor 3rd and emphasize 3:5, 2:3, 3:4, 4:5
        let ratioMap: [String: String] = [
            "1:2": "0.5", "3:5": "0.6", "2:3": "0.6667", "3:4": "0.75", "4:5": "0.8", "5:6": "0.8333"
        ]
        var ratios = majorHarmony
            ? ["0.5", "0.6", "0.6667", "0.75", "0.8", "1.25"]
            : ["0.5", "0.6667", "0.75", "0.8", "0.8333", "1.25"]
        if let topSym = winnerRatioCounts.max(by: { $0.value < $1.value })?.key,
           let topVal = ratioMap[topSym] {
            ratios = [topVal] + ratios.filter { $0 != topVal }
        }
        let avoidAlpha = buildAvoidRpmBands(fp: alpha, staticBgHz: cleanBg)
        let avoidBeta = buildAvoidRpmBands(fp: beta, staticBgHz: cleanBg)
        return SynthesizedCurves(
            alphaCurve: alphaCurve,
            betaCurve: betaCurve,
            harmonicRatios: ratios.joined(separator: " "),
            avoidRpmBandsAlpha: avoidAlpha,
            avoidRpmBandsBeta: avoidBeta,
            caseCurve: "58:40,70:60,80:80,86:92,90:100",
            alphaEmergencyC: 90,
            avoidedStaticHz: Array(cleanBg.prefix(8)),
            avoidedResonantAlpha: alpha.resonantPwms,
            avoidedResonantBeta: beta.resonantPwms,
            rungs: rungs
        )
    }

    private static func buildAvoidRpmBands(fp: AcousticFingerprint, staticBgHz: [Double]) -> String {
        var intervals: [(Int, Int)] = []
        let blades = max(5, fp.inferredBladeCount)
        for pRes in fp.resonantPwms where pRes >= 40 && pRes <= 90 {
            let rpm = AcousticEngine.interpolateTable(fp.pwmToRpm, x: Double(pRes))
            if rpm >= 3200.0 && rpm <= 9000.0 {
                let rInt = Int(round(rpm))
                intervals.append((max(3200, rInt - 120), min(9000, rInt + 120)))
            }
        }
        for fBg in staticBgHz where fBg >= 250.0 && fBg <= 1200.0 {
            let rpm = fBg * 60.0 / Double(blades)
            if rpm >= 3200.0 && rpm <= 9000.0 {
                let rInt = Int(round(rpm))
                intervals.append((max(3200, rInt - 110), min(9000, rInt + 110)))
            }
        }
        guard !intervals.isEmpty else { return "" }
        intervals.sort { $0.0 < $1.0 }
        var merged: [(Int, Int)] = []
        for iv in intervals {
            if let last = merged.last, iv.0 <= last.1 + 40 {
                merged[merged.count - 1] = (last.0, max(last.1, iv.1))
            } else {
                merged.append(iv)
            }
        }
        return merged.prefix(6).map { "\($0.0):\($0.1)" }.joined(separator: ",")
    }

    public static func suggestDeltaTTChords(
        ttRpms: [Double],
        liveFanaRpm: Double? = nil,
        fixedZ1: Int = 70,
        maxCandidates: Int = 8,
        roomObstacleHz: [Double] = [],
        majorHarmony: Bool = false
    ) -> [DeltaTTCandidate] {
        let z0Grid = [8, 10, 12, 14, 16, 18, 20, 22, 24]
        var all: [DeltaTTCandidate] = []
        for z0 in z0Grid {
            let fans = AcousticEngine.estimateDeltaFans(z0: z0, z1: fixedZ1, liveFanaRpm: liveFanaRpm)
            let sc = AcousticEngine.computeDeltaTTScore(fans: fans, ttRpms: ttRpms, z0: z0, z1: fixedZ1, snapshot: nil, roomObstacleHz: roomObstacleHz, majorHarmony: majorHarmony)
            let note = sc.ttDiss < 12.0 ? "Harmonic off BH0/1" : sc.intervalSummary
            all.append(DeltaTTCandidate(
                z0: z0,
                z1: fixedZ1,
                predictedFans: fans,
                ttRpms: ttRpms,
                ttDissonance: sc.ttDiss,
                internalDissonance: sc.internalDiss,
                intervalSummary: sc.intervalSummary,
                predictedCost: sc.cost,
                measuredDba: nil,
                measuredBeatHz: nil,
                measuredSwingDb: nil,
                measuredTTDiss: nil,
                measuredCost: nil,
                note: note
            ))
        }
        all.sort { $0.predictedCost < $1.predictedCost }
        var picked: [DeltaTTCandidate] = []
        for c in all {
            let tooClose = picked.contains { abs($0.z0 - c.z0) <= 1 }
            if !tooClose {
                picked.append(c)
                if picked.count >= maxCandidates { break }
            }
        }
        return picked
    }

    /// Searches upward-only duty adjustments on multi-GPU 35-blade blowers (e.g. Zeta)
    /// to separate unison/minor-2nd semitone clusters into consonant Major intervals
    /// while strictly respecting `zetaThermalFloor(tempC:livePct:)` on every card.
    public static func suggestZetaMajorChords(
        tempsC: [Double],
        livePcts: [Int],
        liveRpms: [Double],
        roomObstacleHz: [Double] = [],
        majorHarmony: Bool = true,
        maxCandidates: Int = 8
    ) -> [ZetaChordCandidate] {
        let n = min(tempsC.count, min(livePcts.count, 4))
        guard n >= 2 else { return [] }

        var floors: [Int] = []
        var rpmPerPct: [Double] = []
        for i in 0..<n {
            floors.append(AcousticEngine.zetaThermalFloor(tempC: tempsC[i], livePct: livePcts[i]))
            if i < liveRpms.count && liveRpms[i] > 400.0 && livePcts[i] > 15 {
                rpmPerPct.append(liveRpms[i] / Double(livePcts[i]))
            } else {
                rpmPerPct.append(33.6)
            }
        }

        var optionsPerGpu: [[Int]] = []
        for i in 0..<n {
            if floors[i] >= 98 {
                optionsPerGpu.append([100])
            } else {
                var set = Set<Int>()
                for s in [0, 4, 8, 12, 16] {
                    set.insert(min(100, floors[i] + s))
                }
                optionsPerGpu.append(set.sorted())
            }
        }

        var combos: [[Int]] = [[]]
        for opts in optionsPerGpu {
            var next: [[Int]] = []
            for prefix in combos {
                for opt in opts {
                    next.append(prefix + [opt])
                }
            }
            combos = next
        }

        let obsFiltered = roomObstacleHz.filter { $0 > 120.0 && $0 <= 6500.0 }
        var scored: [ZetaChordCandidate] = []
        var seenIds = Set<String>()

        for duties in combos {
            let key = duties.map(String.init).joined(separator: "_")
            if seenIds.contains(key) { continue }
            seenIds.insert(key)

            var rpms: [Double] = []
            var bpfs: [Double] = []
            for i in 0..<n {
                let r = (duties[i] == floors[i] && i < liveRpms.count && liveRpms[i] > 400.0 && floors[i] == livePcts[i])
                    ? liveRpms[i]
                    : max(300.0, Double(duties[i]) * rpmPerPct[i])
                rpms.append(r)
                bpfs.append(r * 35.0 / 60.0)
            }

            var cost = 0.0
            for i in 0..<n {
                for j in (i + 1)..<n {
                    if majorHarmony {
                        cost += AcousticEngine.majorIntervalCost(f1: bpfs[i], f2: bpfs[j]).cost
                    } else {
                        let df = abs(bpfs[i] - bpfs[j])
                        let unison = df < 35.0 ? 36.0 * (1.0 - df / 35.0) : 0.0
                        cost += unison + AcousticEngine.plompLeveltDissonance(f1: bpfs[i], f2: bpfs[j], a1: 1.0, a2: 1.0)
                    }
                    let df2 = abs(2.0 * bpfs[i] - 2.0 * bpfs[j])
                    if df2 < 30.0 {
                        cost += 12.0 * (1.0 - df2 / 30.0)
                    }
                }
                for obs in obsFiltered {
                    cost += 0.25 * AcousticEngine.majorIntervalCost(f1: bpfs[i], f2: obs).cost
                }
                cost += 0.22 * Double(max(0, duties[i] - floors[i]))
            }

            let peaks = bpfs.enumerated().map { (idx, f) in
                TonalPeak(
                    freqHz: f,
                    levelDb: -50.0,
                    levelDba: -48.0,
                    snrDb: 20.0,
                    inferredBladeCount: 35,
                    inferredRpm: rpms[idx],
                    sourceHint: "Zeta GPU\(idx) (35b)"
                )
            }
            let harmony = AcousticEngine.evaluateRoomChordHarmony(peaks: peaks)
            let diffs = (0..<n).compactMap { i -> String? in
                let dlt = duties[i] - floors[i]
                return dlt > 0 ? "G\(i) +\(dlt)%" : nil
            }
            let noteStr = diffs.isEmpty ? "Current baseline" : "Upward-only: \(diffs.joined(separator: ", "))"

            scored.append(ZetaChordCandidate(
                duties: duties,
                baseDuties: floors,
                predictedRpms: rpms,
                predictedBpfsHz: bpfs,
                chordSummary: harmony.label,
                harmonyScore: harmony.score,
                predictedCost: cost,
                measuredScore: nil,
                measuredSwingDb: nil,
                measuredDba: nil,
                note: noteStr
            ))
        }

        scored.sort { $0.predictedCost < $1.predictedCost }
        var result = Array(scored.prefix(maxCandidates))
        if let baseCand = scored.first(where: { $0.duties == floors }),
           !result.contains(where: { $0.id == baseCand.id }) {
            result.append(baseCand)
        }
        return result
    }
}
