import Foundation

func check(_ cond: Bool, _ msg: String) {
    if !cond {
        fputs("FAIL: \(msg)\n", stderr)
        exit(1)
    }
}

@main
struct DSPTestRunner {
    static func main() throws {
        let engine = AcousticEngine()
        let sr = 48_000.0

        // 1. Test synthetic beating doublet: 595.0 Hz + 601.4 Hz (6.4 Hz beat) over 5s
        let n1 = Int(sr * 5.0)
        var beatWave = [Float](repeating: 0, count: n1)
        for i in 0..<n1 {
            let t = Double(i) / sr
            beatWave[i] = Float(0.25 * sin(2.0 * .pi * 595.0 * t) + 0.25 * sin(2.0 * .pi * 601.4 * t))
        }
        let s1 = engine.analyze(samples: beatWave, sampleRate: sr)
        print(String(format: "Test1 synthetic beat: domBeat=%.2fHz nbBeat=%.2fHz swing=%.1fdB diss=%.1f interval=%@",
                     s1.dominantBeatHz, s1.narrowbandBeatHz, s1.narrowbandSwingDb, s1.dissonanceScore, s1.intervalLabel))
        check(s1.topPeaks.contains { abs($0.freqHz - 595.0) < 0.8 }, "Expected 595.0 Hz peak")
        check(s1.topPeaks.contains { abs($0.freqHz - 601.4) < 0.8 }, "Expected 601.4 Hz peak")
        check(abs(s1.dominantBeatHz - 6.4) < 0.35, "Expected ~6.4 Hz beat, got \(s1.dominantBeatHz)")
        check(s1.narrowbandSwingDb > 10.0, "Expected >10 dB swing on doublet, got \(s1.narrowbandSwingDb)")

        // 2. Test Plomp-Levelt dissonance: Major 2nd (9:8) & Unison Beat strictly > Perfect 4th (3:4)
        var major2 = [Float](repeating: 0, count: n1)
        var fourth = [Float](repeating: 0, count: n1)
        for i in 0..<n1 {
            let t = Double(i) / sr
            major2[i] = Float(0.25 * sin(2.0 * .pi * 863.0 * t) + 0.25 * sin(2.0 * .pi * 767.0 * t))
            fourth[i] = Float(0.25 * sin(2.0 * .pi * 863.0 * t) + 0.25 * sin(2.0 * .pi * 647.0 * t))
        }
        let sM2 = engine.analyze(samples: major2, sampleRate: sr)
        let s4 = engine.analyze(samples: fourth, sampleRate: sr)
        print(String(format: "Test2 intervals: M2(diss=%.1f, %@) vs P4(diss=%.1f, %@) vs Unison(diss=%.1f)",
                     sM2.dissonanceScore, sM2.intervalLabel, s4.dissonanceScore, s4.intervalLabel, s1.dissonanceScore))
        check(sM2.dissonanceScore > s4.dissonanceScore, "Major 2nd dissonance must exceed Perfect 4th")
        check(s1.dissonanceScore > s4.dissonanceScore, "Unison beat dissonance must exceed Perfect 4th")
        check(s4.intervalLabel.contains("4th"), "Expected Perfect 4th label, got \(s4.intervalLabel)")
        check(sM2.intervalLabel.contains("Major 2nd"), "Expected Major 2nd label, got \(sM2.intervalLabel)")

        // 3. Test differential blade-count inference & optimizer chord ranking
        let alphaSteps: [CalibrationStep] = [55, 60, 70, 80, 90, 100].map { p in
            let rpm = 5800.0 + (Double(p - 55) / 45.0) * 3900.0
            return CalibrationStep(
                host: "alpha", pwm: p, rpm: rpm, psu0Rpm: 14000, psu1Rpm: 15200,
                tctlC: 84.0, splDba: -52.0 + Double(p - 55) * 0.25 + (p == 75 ? 5.0 : 0.0),
                dissonance: 10.0, dominantBpfHz: rpm / 60.0 * 7.0, bpfLevelDba: -48.0,
                resonanceExcessDb: p == 75 ? 5.0 : 0.0
            )
        }
        let betaSteps: [CalibrationStep] = [55, 60, 70, 80, 90, 100].map { p in
            let rpm = 5550.0 + (Double(p - 55) / 45.0) * 3850.0
            return CalibrationStep(
                host: "beta", pwm: p, rpm: rpm, psu0Rpm: 13800, psu1Rpm: 15300,
                tctlC: 80.0, splDba: -53.0 + Double(p - 55) * 0.25,
                dissonance: 10.0, dominantBpfHz: rpm / 60.0 * 7.0, bpfLevelDba: -49.0,
                resonanceExcessDb: 0.0
            )
        }
        let fpA = AcousticEngine.buildFingerprint(host: "alpha", steps: alphaSteps, staticBackgroundHz: [595.0, 945.0])
        let fpB = AcousticEngine.buildFingerprint(host: "beta", steps: betaSteps, staticBackgroundHz: [595.0, 945.0])
        check(fpA.inferredBladeCount == 7 && fpB.inferredBladeCount == 7, "Expected 7 blades inferred, got \(fpA.inferredBladeCount) / \(fpB.inferredBladeCount)")
        let ranked = AcousticOptimizer.suggestTopChords(alpha: fpA, beta: fpB, maxCandidates: 6)
        check(!ranked.isEmpty, "Optimizer must return candidates")
        let top = ranked[0]
        print(String(format: "Test3 optimizer winner: alpha=%d%% (%.0f RPM) beta=%d%% (%.0f RPM) ratio=%@ cost=%.1f",
                     top.alphaPwm, top.alphaEstRpm, top.betaPwm, top.betaEstRpm, top.ratioLabel, top.predictedCost))
        check(abs(top.alphaEstRpm - top.betaEstRpm) > 500.0, "Top chord must not be unison! got \(top.alphaEstRpm) vs \(top.betaEstRpm)")

        // 4. Real-world ht5 clip test (if passed on CLI)
        if CommandLine.arguments.count > 1 {
            let wavUrl = URL(fileURLWithPath: CommandLine.arguments[1])
            let (htSamples, htSr) = try MicCapture.loadWavMono(url: wavUrl)
            // Analyze 5.0..9.0s window where 595 vs 601.4 Hz (~6.4 Hz beat) was prominent!
            let startIdx = Int(5.0 * htSr)
            let winLen = Int(4.0 * htSr)
            let slice = Array(htSamples[startIdx..<min(htSamples.count, startIdx + winLen)])
            let sHt = engine.analyze(samples: slice, sampleRate: htSr, alphaRpmHint: 8100.0, betaRpmHint: 6200.0, psuRpms: [14200.0, 15400.0])
            let pkStr = sHt.topPeaks.prefix(5).map { String(format: "%.1fHz(%.1fdBA)", $0.freqHz, $0.levelDba) }.joined(separator: ", ")
            print(String(format: "Test4 real ht5 (5-9s): domBeat=%.2fHz nbBeat=%.2fHz nbSwing=%.1fdB diss=%.1f interval=%@ peaks=[%@]",
                         sHt.dominantBeatHz, sHt.narrowbandBeatHz, sHt.narrowbandSwingDb, sHt.dissonanceScore, sHt.intervalLabel, pkStr))
            check(sHt.topPeaks.contains { abs($0.freqHz - 595.0) < 1.2 }, "Real ht5 must find ~595 Hz primary peak")
            check(sHt.topPeaks.contains { abs($0.freqHz - 945.4) < 1.5 }, "Real ht5 must find ~945.4 Hz secondary peak")
            check(sHt.narrowbandSwingDb > 10.0, "Real ht5 must detect >10 dB beating swing, got \(sHt.narrowbandSwingDb)")
        }

        // 5. Screenshot Regression + Delta Blackhole attribution (652.5 + 666.6 + 957.6 + 1024.5 Hz)
        let n5 = Int(sr * 4.0)
        var screenWave = [Float](repeating: 0, count: n5)
        for i in 0..<n5 {
            let t = Double(i) / sr
            let s = 0.30 * sin(2.0 * .pi * 652.5 * t)
                  + 0.26 * sin(2.0 * .pi * 666.6 * t)
                  + 0.25 * sin(2.0 * .pi * 957.6 * t)
                  + 0.22 * sin(2.0 * .pi * 1024.5 * t)
            screenWave[i] = Float(s * 0.5)
        }
        let s5 = engine.analyze(
            samples: screenWave,
            sampleRate: sr,
            extraFanHints: [FanRpmHint(label: "Delta BH0", rpm: 3636.0, blades: [11])]
        )
        print(String(format: "Test5 screenshot regression: beat=%.2fHz diss=%.1f interval=%@ topHints=%@",
                     s5.dominantBeatHz, s5.dissonanceScore, s5.intervalLabel,
                     s5.topPeaks.prefix(4).map { "\($0.freqHz.rounded())=\($0.sourceHint)" }.joined(separator: ", ")))
        check(s5.intervalLabel.contains("Unison Beat"), "Expected Unison Beat worst-pair interval, got \(s5.intervalLabel)")
        check(!s5.intervalLabel.contains("Perfect 5th"), "Interval must not mask worst beat as Perfect 5th, got \(s5.intervalLabel)")
        check(s5.dissonanceScore > 50.0, "Expected dissonance > 50, got \(s5.dissonanceScore)")
        check(s5.topPeaks.contains { abs($0.freqHz - 666.6) < 1.2 && $0.sourceHint.contains("Delta BH0") },
              "Expected 666.6 Hz peak attributed to Delta BH0 (11b)")

        // 6. Delta case-fan attribution (226.7 Hz + 1133.5 Hz + 196.0 Hz with 140-RPM quantized Delta FAN3/FAN5)
        var deltaCaseWave = [Float](repeating: 0, count: n5)
        for i in 0..<n5 {
            let t = Double(i) / sr
            let s = 0.30 * sin(2.0 * .pi * 226.7 * t)
                  + 0.14 * sin(2.0 * .pi * 1133.5 * t)
                  + 0.24 * sin(2.0 * .pi * 196.0 * t)
            deltaCaseWave[i] = Float(s * 0.5)
        }
        let s6 = engine.analyze(
            samples: deltaCaseWave,
            sampleRate: sr,
            extraFanHints: [
                FanRpmHint(label: "Delta FAN3", rpm: 1960.0, blades: [7, 9, 5]),
                FanRpmHint(label: "Delta FAN5", rpm: 1680.0, blades: [7, 9, 5]),
            ]
        )
        print(String(format: "Test6 delta case fans: peaks=%@",
                     s6.topPeaks.prefix(4).map { String(format: "%.1fHz=%@", $0.freqHz, $0.sourceHint) }.joined(separator: ", ")))
        check(s6.topPeaks.contains { abs($0.freqHz - 226.7) < 1.5 && $0.sourceHint.contains("Delta FAN3 (7b)") },
              "Expected 226.7 Hz peak attributed to Delta FAN3 (7b)")
        check(s6.topPeaks.contains { abs($0.freqHz - 196.0) < 1.5 && $0.sourceHint.contains("Delta FAN5 (7b)") },
              "Expected 196.0 Hz peak attributed to Delta FAN5 (7b)")

        // 7. Zeta NVML GPU blower attribution (627.5 Hz = 2510 * 15 / 60)
        var zetaWave = [Float](repeating: 0, count: n5)
        for i in 0..<n5 {
            let t = Double(i) / sr
            zetaWave[i] = Float(0.28 * sin(2.0 * .pi * 627.5 * t))
        }
        let s7 = engine.analyze(
            samples: zetaWave,
            sampleRate: sr,
            extraFanHints: [
                FanRpmHint(label: "Zeta GPU1", rpm: 2510.0, blades: [1, 15], toleranceHz: 3.5, toleranceRatio: 0.008, priority: 1)
            ]
        )
        print(String(format: "Test7 zeta NVML blower: peaks=%@",
                     s7.topPeaks.prefix(3).map { String(format: "%.1fHz=%@", $0.freqHz, $0.sourceHint) }.joined(separator: ", ")))
        check(s7.topPeaks.contains { abs($0.freqHz - 627.5) < 1.5 && $0.sourceHint.contains("Zeta GPU1 (15b)") },
              "Expected 627.5 Hz peak attributed to Zeta GPU1 (15b)")

        // 8. Controllable α+β scoring immunity to static clutter + 7-rung scaling curve synthesis
        let fpARes = AcousticEngine.buildFingerprint(
            host: "alpha",
            steps: alphaSteps.map { st in
                CalibrationStep(
                    host: st.host, pwm: st.pwm, rpm: st.rpm, psu0Rpm: st.psu0Rpm, psu1Rpm: st.psu1Rpm,
                    tctlC: st.tctlC, splDba: st.splDba, dissonance: st.dissonance,
                    dominantBpfHz: st.dominantBpfHz, bpfLevelDba: st.bpfLevelDba,
                    resonanceExcessDb: st.pwm == 70 ? 5.0 : 0.0
                )
            },
            staticBackgroundHz: [255.0, 626.0, 641.0, 1194.0]
        )
        let fpBRes = AcousticEngine.buildFingerprint(
            host: "beta",
            steps: betaSteps.map { st in
                CalibrationStep(
                    host: st.host, pwm: st.pwm, rpm: st.rpm, psu0Rpm: st.psu0Rpm, psu1Rpm: st.psu1Rpm,
                    tctlC: st.tctlC, splDba: st.splDba, dissonance: st.dissonance,
                    dominantBpfHz: st.dominantBpfHz, bpfLevelDba: st.bpfLevelDba,
                    resonanceExcessDb: st.pwm == 60 ? 5.0 : 0.0
                )
            },
            staticBackgroundHz: [255.0, 626.0, 641.0, 1194.0]
        )
        let liveWin = ChordCandidate(
            alphaPwm: 76, betaPwm: 57, alphaEstRpm: 7700, betaEstRpm: 5750,
            ratioLabel: "3:4", predictedCost: 20.0, predictedDissonance: 10.0, predictedBeatHz: 0.0,
            measuredDba: -46.0, measuredDissonance: 12.0, measuredBeatHz: 0.0, measuredSwingDb: 3.0, measuredCost: 19.0,
            note: "Live winner"
        )
        let synth = AcousticOptimizer.synthesizeScalingCurves(
            alpha: fpARes,
            beta: fpBRes,
            staticBgHz: [255.0, 626.0, 641.0, 1194.0],
            liveWinner: liveWin
        )
        print("Test8 curves: alpha=[\(synth.alphaCurve)] beta=[\(synth.betaCurve)] ratios=[\(synth.harmonicRatios)] avoidA=[\(synth.avoidRpmBandsAlpha)]")
        check(synth.rungs.count == 7, "Expected 7 scaling curve rungs, got \(synth.rungs.count)")
        check(synth.alphaEmergencyC == 90, "Expected cooler alphaEmergencyC == 90, got \(synth.alphaEmergencyC)")
        check(synth.rungs.last?.tempC == 94 && synth.rungs.last?.alphaTempC == 90 && synth.rungs.last?.alphaPwm == 100 && synth.rungs.last?.betaPwm == 100,
              "Expected alpha 90:100 / beta 94:100 thermal cap rung")
        if let rung84 = synth.rungs.first(where: { $0.alphaTempC == 84 }) {
            check(rung84.alphaPwm >= 84, "Expected cooler alphaPwm >= 84 at 84C, got \(rung84.alphaPwm)")
        } else {
            check(false, "Expected 84C alphaTempC rung")
        }
        check(!synth.harmonicRatios.split(separator: " ").contains("1.0"),
              "Harmonic ratios must never include unison 1.0, got \(synth.harmonicRatios)")
        check(synth.harmonicRatios.split(separator: " ").contains("0.8333"),
              "Harmonic ratios must include 5:6 (0.8333) bridge ratio, got \(synth.harmonicRatios)")
        check(!synth.avoidRpmBandsAlpha.isEmpty && synth.avoidRpmBandsAlpha.contains(":"),
              "Expected non-empty avoidRpmBandsAlpha, got \(synth.avoidRpmBandsAlpha)")
        check(!synth.avoidRpmBandsBeta.isEmpty && synth.avoidRpmBandsBeta.contains(":"),
              "Expected non-empty avoidRpmBandsBeta, got \(synth.avoidRpmBandsBeta)")
        check(synth.caseCurve.contains("58:40") && synth.caseCurve.contains("90:100"),
              "Expected scaling caseCurve 58:40..90:100, got \(synth.caseCurve)")
        for i in 1..<synth.rungs.count {
            check(synth.rungs[i].alphaPwm >= synth.rungs[i - 1].alphaPwm, "Alpha curve must be monotonic")
            check(synth.rungs[i].betaPwm >= synth.rungs[i - 1].betaPwm, "Beta curve must be monotonic")
        }
        for rung in synth.rungs where rung.tempC >= 70 && rung.tempC <= 91 {
            check(abs(rung.alphaEstRpm - rung.betaEstRpm) > 400.0,
                  "Rung \(rung.tempC)C must not land in unison (\(rung.alphaEstRpm) vs \(rung.betaEstRpm))")
        }
        check(!synth.rungs.contains { $0.alphaPwm == 70 }, "Alpha curve should avoid resonant 70% PWM")
        check(!synth.rungs.contains { $0.betaPwm == 60 }, "Beta curve should avoid resonant 60% PWM")

        // Verify controllable score differentiates clean offset (7700/5750 -> 898Hz/671Hz) vs unison (7700/7700) even when snapshot has static saturation
        let unisonSnap = engine.analyze(samples: screenWave, sampleRate: sr)
        let scoreUnison = AcousticEngine.computeControllableScore(snapshot: unisonSnap, alphaBpfHz: 898.0, betaBpfHz: 898.0, staticBgHz: [652.5, 666.6])
        let scoreHarm = AcousticEngine.computeControllableScore(snapshot: unisonSnap, alphaBpfHz: 898.0, betaBpfHz: 671.0, staticBgHz: [652.5, 666.6])
        print(String(format: "Test8 controllable score: unison=%.1f (diss=%.1f) vs harmonic3:4=%.1f (diss=%.1f)",
                     scoreUnison.cost, scoreUnison.diss, scoreHarm.cost, scoreHarm.diss))
        check(scoreHarm.cost < scoreUnison.cost, "Controllable score must prefer 3:4 harmonic over unison despite static room clutter")

        // 9. Delta <-> TT Harmonic Scoring & Candidate Ranking (Case/Rear z0 focus, Noctua FANB chill)
        let liveTT = [1904.0, 2727.0]
        var baseFans = AcousticEngine.estimateDeltaFans(z0: 8, z1: 70, liveFanaRpm: 1400.0)
        let baseDeltaSc = AcousticEngine.computeDeltaTTScore(fans: baseFans, ttRpms: liveTT, z0: 8, z1: 70, snapshot: nil)
        baseFans["FANB"] = 1960.0
        let altFanbSc = AcousticEngine.computeDeltaTTScore(fans: baseFans, ttRpms: liveTT, z0: 8, z1: 100, snapshot: nil)
        check(abs(baseDeltaSc.cost - altFanbSc.cost) < 1e-6 && abs(baseDeltaSc.ttDiss - altFanbSc.ttDiss) < 1e-6,
              "Changing Noctua FANB (z1) must leave Delta<->TT acoustic score completely unchanged")

        let rankedDelta = AcousticOptimizer.suggestDeltaTTChords(ttRpms: liveTT, liveFanaRpm: 1400.0, fixedZ1: 70, maxCandidates: 8)
        check(!rankedDelta.isEmpty, "Delta<->TT ranker must return candidates")
        let topDelta = rankedDelta[0]
        print(String(format: "Test9 Delta<->TT live(1904/2727): base(8/70) cost=%.1f ttDiss=%.1f [%@] vs top(%d/%d) cost=%.1f ttDiss=%.1f [%@]",
                     baseDeltaSc.cost, baseDeltaSc.ttDiss, baseDeltaSc.intervalSummary,
                     topDelta.z0, topDelta.z1, topDelta.predictedCost, topDelta.ttDissonance, topDelta.intervalSummary))
        check(baseDeltaSc.intervalSummary.contains("CLASH") || baseDeltaSc.ttDiss > 15.0,
              "Baseline 8/70 must flag case/rear vs BH0=1904 clash, got \(baseDeltaSc.intervalSummary) ttDiss=\(baseDeltaSc.ttDiss)")
        check(topDelta.z1 == 70, "Top Delta<->TT candidate must preserve fixedZ1=70 (Noctua untouched), got \(topDelta.z1)")
        check(topDelta.ttDissonance < baseDeltaSc.ttDiss,
              "Top Delta<->TT candidate must reduce TT dissonance below baseline (\(topDelta.ttDissonance) vs \(baseDeltaSc.ttDiss))")
        check(topDelta.predictedCost < baseDeltaSc.cost,
              "Top Delta<->TT candidate must beat baseline cost (\(topDelta.predictedCost) vs \(baseDeltaSc.cost))")

        let hotTT = [2526.0, 3582.0]
        let hotFans33 = AcousticEngine.estimateDeltaFans(z0: 33, z1: 70, liveFanaRpm: 1400.0)
        let hotSc33 = AcousticEngine.computeDeltaTTScore(fans: hotFans33, ttRpms: hotTT, z0: 33, z1: 70, snapshot: nil)
        let rankedHot = AcousticOptimizer.suggestDeltaTTChords(ttRpms: hotTT, liveFanaRpm: 1400.0, fixedZ1: 70, maxCandidates: 6)
        check(hotSc33.ttDiss > 25.0, "Hot 33% FAN2/3=3360 vs BH1=3582 must score high TT dissonance, got \(hotSc33.ttDiss)")
        check(rankedHot[0].predictedCost < hotSc33.cost && rankedHot[0].ttDissonance < hotSc33.ttDiss,
              "Harmonic ranker must beat hot 33/70 clash state")
        let stuck18Fans = AcousticEngine.estimateDeltaFans(z0: 18, z1: 70, liveFanaRpm: 1400.0)
        let stuck18Sc = AcousticEngine.computeDeltaTTScore(fans: stuck18Fans, ttRpms: hotTT, z0: 18, z1: 70, snapshot: nil)
        check(rankedHot[0].z0 != 18 && rankedHot[0].ttDissonance < stuck18Sc.ttDiss && rankedHot[0].predictedCost < stuck18Sc.cost,
              "Dynamic TT dodge must beat z0=18 (FAN2/3=2520 vs BH0=2526) when loaded BH0=2526 arrives (got \(rankedHot[0].z0)%)")
        let clashTT = [(topDelta.predictedFans["FAN2"] ?? 2240.0) + 12.0, 3582.0]
        let rankedClash = AcousticOptimizer.suggestDeltaTTChords(ttRpms: clashTT, liveFanaRpm: 1400.0, fixedZ1: 70, maxCandidates: 6)
        let stuckTopFans = AcousticEngine.estimateDeltaFans(z0: topDelta.z0, z1: 70, liveFanaRpm: 1400.0)
        let stuckTopSc = AcousticEngine.computeDeltaTTScore(fans: stuckTopFans, ttRpms: clashTT, z0: topDelta.z0, z1: 70, snapshot: nil)
        check(rankedClash[0].z0 != topDelta.z0 && rankedClash[0].ttDissonance < stuckTopSc.ttDiss && rankedClash[0].predictedCost < stuckTopSc.cost,
              "Dynamic TT dodge must shift off \(topDelta.z0)% when BH0 clashes with FAN2=\(clashTT[0]) (got \(rankedClash[0].z0)% vs \(topDelta.z0)%)")

        // Verify C3/C4 resonance trap [1600, 2242] avoids z0=20/22 and chooses quiet z0<=12
        let liveC3Trap = [1600.0, 2242.0]
        let sc10 = AcousticEngine.computeDeltaTTScore(
            fans: AcousticEngine.estimateDeltaFans(z0: 10, z1: 70, liveFanaRpm: 1400.0),
            ttRpms: liveC3Trap, z0: 10, z1: 70, snapshot: nil
        )
        let sc20 = AcousticEngine.computeDeltaTTScore(
            fans: AcousticEngine.estimateDeltaFans(z0: 20, z1: 70, liveFanaRpm: 1400.0),
            ttRpms: liveC3Trap, z0: 20, z1: 70, snapshot: nil
        )
        let sc22 = AcousticEngine.computeDeltaTTScore(
            fans: AcousticEngine.estimateDeltaFans(z0: 22, z1: 70, liveFanaRpm: 1400.0),
            ttRpms: liveC3Trap, z0: 22, z1: 70, snapshot: nil
        )
        check(sc10.cost < sc20.cost && sc10.cost < sc22.cost,
              "z0=10 cost (\(sc10.cost)) must strictly beat C3/C4 resonance trap z0=20 (\(sc20.cost)) and z0=22 (\(sc22.cost))")
        check(sc10.internalDiss < sc20.internalDiss && sc10.internalDiss < sc22.internalDiss,
              "z0=10 internalDiss (\(sc10.internalDiss)) must strictly beat z0=20 (\(sc20.internalDiss)) and z0=22 (\(sc22.internalDiss))")
        let rankedTrap = AcousticOptimizer.suggestDeltaTTChords(ttRpms: liveC3Trap, liveFanaRpm: 1400.0, fixedZ1: 70, maxCandidates: 6)
        check((rankedTrap.first?.z0 ?? 99) <= 12,
              "Top candidate for liveC3Trap must be quiet z0 <= 12, got \(rankedTrap.first?.z0 ?? -1)")

        // 10. Multi-band constructive/destructive interference detection under loud static masker
        let n10 = Int(sr * 4.0)
        var maskedWave = [Float](repeating: 0, count: n10)
        for i in 0..<n10 {
            let t = Double(i) / sr
            let s = 0.45 * sin(2.0 * .pi * 565.4 * t)
                  + 0.14 * sin(2.0 * .pi * 348.64 * t)
                  + 0.14 * sin(2.0 * .pi * 349.65 * t)
            maskedWave[i] = Float(s * 0.5)
        }
        let s10 = engine.analyze(
            samples: maskedWave,
            sampleRate: sr,
            extraFanHints: [
                FanRpmHint(label: "Delta FAN5", rpm: 2423.0, blades: [7, 9, 5]),
                FanRpmHint(label: "Delta FAN2", rpm: 2990.0, blades: [7]),
                FanRpmHint(label: "Delta FAN3", rpm: 2996.0, blades: [7]),
            ]
        )
        print(String(format: "Test10 multi-band interference: topPeak=%.1fHz (%@) interBeat=%.2fHz swing=%.1fdB carrier=%.1fHz f1=%.2f f2=%.2f band=%@",
                     s10.topPeaks.first?.freqHz ?? 0, s10.topPeaks.first?.sourceHint ?? "",
                     s10.dominantInterference?.beatHz ?? 0, s10.dominantInterference?.swingDb ?? 0,
                     s10.dominantInterference?.carrierHz ?? 0,
                     s10.dominantInterference?.f1Hz ?? 0, s10.dominantInterference?.f2Hz ?? 0,
                     s10.dominantInterference?.bandLabel ?? "none"))
        check(abs((s10.topPeaks.first?.freqHz ?? 0) - 565.4) < 1.2, "Expected 565.4 Hz static peak to remain loudest")
        check(s10.dominantInterference != nil, "Must detect 348.6/349.7 Hz interference beat beneath louder 565.4 Hz static tone")
        check(abs((s10.dominantInterference?.beatHz ?? 0) - 1.01) < 0.45,
              "Expected ~1.01 Hz interference beat, got \(s10.dominantInterference?.beatHz ?? 0)")
        check((s10.dominantInterference?.swingDb ?? 0) > 8.0,
              "Expected >8 dB swing on interference doublet, got \(s10.dominantInterference?.swingDb ?? 0)")
        check(abs((s10.dominantInterference?.carrierHz ?? 0) - 349.15) < 5.0,
              "Expected carrier ~349 Hz, got \(s10.dominantInterference?.carrierHz ?? 0)")

        // 11. v6.0 Musical note mapper, 5-band Warble Radar, Click-to-Solo bandpass attenuation, and Warble Hunter score
        let noteC3 = AcousticEngine.musicalNote(forHz: 130.81)
        let noteC4 = AcousticEngine.musicalNote(forHz: 261.63)
        check(noteC3.hasPrefix("C3"), "Expected 130.81 Hz -> C3, got \(noteC3)")
        check(noteC4.hasPrefix("C4"), "Expected 261.63 Hz -> C4, got \(noteC4)")

        var warbleWave = [Float](repeating: 0, count: n10)
        var steadyWave = [Float](repeating: 0, count: n10)
        for i in 0..<n10 {
            let t = Double(i) / sr
            let sW = 0.25 * sin(2.0 * .pi * 220.0 * t)
                   + 0.25 * sin(2.0 * .pi * 222.5 * t)
                   + 0.30 * sin(2.0 * .pi * 1200.0 * t)
            warbleWave[i] = Float(sW * 0.5)
            steadyWave[i] = Float((0.35 * sin(2.0 * .pi * 220.0 * t) + 0.30 * sin(2.0 * .pi * 1200.0 * t)) * 0.5)
        }
        let s11W = engine.analyze(samples: warbleWave, sampleRate: sr)
        let s11S = engine.analyze(samples: steadyWave, sampleRate: sr)
        check(s11W.warbleBands.count == 7, "Expected 7 warble bands, got \(s11W.warbleBands.count)")
        let midBand = s11W.warbleBands.first { $0.label.contains("180-320") }
        check(midBand != nil, "Expected Mid Case (180-320) band")
        check(abs((midBand?.warbleHz ?? 0) - 2.5) < 0.45, "Expected ~2.5 Hz warble in 180-320 band, got \(midBand?.warbleHz ?? 0)")
        check((midBand?.swingDb ?? 0) > 8.0, "Expected >8 dB swing in 180-320 band, got \(midBand?.swingDb ?? 0)")

        let filtered = AcousticEngine.bandpassFilter(samples: warbleWave, sampleRate: sr, lowHz: 180.0, highHz: 320.0)
        let sFilt = engine.analyze(samples: filtered, sampleRate: sr)
        let p220 = sFilt.topPeaks.filter { abs($0.freqHz - 221.0) < 6.0 }.map { $0.levelDb }.max() ?? -140.0
        let p1200 = sFilt.topPeaks.filter { abs($0.freqHz - 1200.0) < 10.0 }.map { $0.levelDb }.max() ?? -140.0
        check(p220 - p1200 > 25.0, "Bandpass 180-320 must attenuate 1200 Hz by >25 dB (220Hz=\(p220), 1200Hz=\(p1200))")

        let whWarble = AcousticEngine.computeWarbleHunterScore(snapshot: s11W)
        let whSteady = AcousticEngine.computeWarbleHunterScore(snapshot: s11S)
        check(whSteady.score < whWarble.score,
              "Steady tone (\(whSteady.score)) must score lower than 2.5 Hz warble (\(whWarble.score))")
        print(String(format: "Test11 v6 DSP: C3=%@ C4=%@ midWarble=%.2fHz swing=%.1fdB bpAtten=%.1fdB hunter(steady=%.1f < warble=%.1f)",
                     noteC3, noteC4, midBand?.warbleHz ?? 0, midBand?.swingDb ?? 0, p220 - p1200, whSteady.score, whWarble.score))

        // 12. Test v6.1 non-saturating perceptual dissonance, mains-hum tagging, and calibrated delta fan table
        var quietMainsWave = [Float](repeating: 0, count: n10)
        for i in 0..<n10 {
            let t = Double(i) / sr
            let s = 0.0008 * sin(2.0 * .pi * 120.0 * t) + 0.0006 * sin(2.0 * .pi * 210.0 * t)
            quietMainsWave[i] = Float(s)
        }
        let s12Q = engine.analyze(samples: quietMainsWave, sampleRate: sr)
        check(s12Q.dissonanceScore < 30.0, "Quiet mains+tone must not saturate (got \(s12Q.dissonanceScore))")
        check(s12Q.topPeaks.contains { abs($0.freqHz - 120.0) < 2.0 && $0.sourceHint.contains("Mains Hum") },
              "Expected 120 Hz peak tagged as Mains Hum")
        let calDelta = AcousticEngine.estimateDeltaFans(z0: 10, z1: 100)
        check(calDelta["FANB"] == 1820.0 && calDelta["FAN5"] == 1820.0 && calDelta["FANA"] == 1260.0,
              "Expected calibrated delta RPMs (FANB=1820, FAN5=1820, FANA=1260), got \(calDelta)")
        print(String(format: "Test12 v6.1 perceptual: quietMainsDiss=%.1f (<30) loudWarbleDiss=%.1f (>65) calFANB100=%.0f",
                     s12Q.dissonanceScore, s1.dissonanceScore, calDelta["FANB"] ?? 0))

        // 13. parseTailscaleStatusJSON: Linux online vs offline vs non-Linux roles
        let tsSample = #"""
        {
          "Self": {"HostName": "workstation-mac", "OS": "macOS", "TailscaleIPs": ["100.64.0.1"]},
          "Peer": {
            "node-a": {"HostName": "server-a", "DNSName": "server-a.example.ts.net.", "OS": "linux", "Online": true, "TailscaleIPs": ["100.64.0.10"]},
            "node-c": {"HostName": "cloud-vm", "DNSName": "cloud-vm.example.ts.net.", "OS": "linux", "Online": true, "TailscaleIPs": ["100.64.0.11"]},
            "node-off": {"HostName": "offline-box", "DNSName": "offline-box.example.ts.net.", "OS": "linux", "Online": false, "TailscaleIPs": ["100.64.0.12"]},
            "node-ios": {"HostName": "phone", "DNSName": "phone.example.ts.net.", "OS": "iOS", "Online": true, "TailscaleIPs": ["100.64.0.13"]}
          }
        }
        """#.data(using: .utf8)!
        let tsDevs = NetworkDiscoveryEngine.parseTailscaleStatusJSON(tsSample)
        check(tsDevs.count == 4, "Expected 4 Tailscale peers, got \(tsDevs.count)")
        let tsAlpha = tsDevs.first { $0.id == "server-a" }
        let tsOff = tsDevs.first { $0.id == "offline-box" }
        let tsIos = tsDevs.first { $0.osName == "ios" }
        check(tsAlpha?.role == .acousticPeer && tsAlpha?.online == true, "Online Linux TS peer defaults to acousticPeer pending probe")
        check(tsOff?.role == .ignored && tsIos?.role == .ignored, "Offline or non-Linux TS peers default to ignored")

        // 14. parseSSHConfig + parseGatewaySSHConfig + mergeDiscoveredDevices + readOnlyLocked
        let macCfg = """
        Host *
          ServerAliveInterval 60
        Host server-a
          User admin
        Host server-a-cp
          User admin
        Host cloud-vm
          HostName 198.51.100.10
          User admin
        """
        let gwCfg = """
        Host server-b
          HostName 192.0.2.10
          User admin
        Host server-b-root
          HostName 192.0.2.10
          User root
        Host gpu-chassis
          HostName 192.0.2.20
          User admin
        Host readonly-node
          HostName 192.0.2.30
          User monitor
        """
        let sshDevs = NetworkDiscoveryEngine.parseSSHConfig(macCfg)
        let gwDevs = NetworkDiscoveryEngine.parseGatewaySSHConfig(gwCfg, gatewayTarget: "server-a-cp").map { d -> DiscoveredDevice in
            var copy = d
            if copy.id == "readonly-node" { copy.readOnlyLocked = true }
            return copy
        }
        let merged = NetworkDiscoveryEngine.mergeDiscoveredDevices([tsDevs, sshDevs, gwDevs], savedRoles: ["readonly-node": .controllable, "server-b": .controllable])
        let mPrimary = merged.first { $0.id == "server-a" }
        let mChassis = merged.first { $0.id == "gpu-chassis" }
        let mSecondary = merged.first { $0.id == "server-b" }
        let mLocked = merged.first { $0.id == "readonly-node" }
        check(merged.filter { $0.id == "server-a" }.count == 1, "server-a + server-a-cp + Tailscale server-a must deduplicate to 1 row")
        check((mPrimary?.sources.contains(.tailscale) ?? false) && (mPrimary?.sources.contains(.sshConfig) ?? false),
              "Merged server-a must combine Tailscale + SSH sources")
        check(mChassis?.gatewayHopHost == "server-a-cp" && (mChassis?.sources.contains(.gatewayHop) ?? false),
              "gpu-chassis must keep server-a-cp gateway hop")
        check(mSecondary?.role == .controllable, "Saved role for server-b should be preserved")
        check(mLocked?.role == .acousticPeer && mLocked?.isReadOnlyLocked == true,
              "readOnlyLocked node must ALWAYS remain read-only acousticPeer even if savedRoles tries controllable")

        // 15. classifyHardwareProbeJSON across 5 distinct hardware profiles
        func probeClassify(_ jsonStr: String, id: String) -> DiscoveredDevice {
            let base = DiscoveredDevice(id: id, displayName: id, sshTarget: id, sources: [.sshConfig])
            return NetworkDiscoveryEngine.classifyHardwareProbeJSON(jsonStr.data(using: .utf8)!, device: base)
        }
        let pChassis = probeClassify(#"""
        {"hostname":"gpu-chassis","os_pretty":"Ubuntu 24.04.4 LTS","board_vendor":"Supermicro","board_name":"H12SSL-i","hwmon_chips":[{"hwmon_id":"hwmon7","name":"blackhole","fan_count":1,"pwm_count":0,"temp_count":1,"pwm_writable":false},{"hwmon_id":"hwmon8","name":"blackhole","fan_count":1,"pwm_count":0,"temp_count":1,"pwm_writable":false}],"gpu_fans":[{"index":0,"name":"NVIDIA RTX PRO 4000 Blackwell","fan_pct":40,"temp_c":56.0}],"ipmitool_present":true,"ipmi_dev_present":true,"tt_smi_present":false,"gpufand_active":true,"cpu_fan_curve_active":false}
        """#, id: "gpu-chassis")
        check(pChassis.backends.contains(.supermicroIpmi) && pChassis.backends.contains(.gpufandDaemon) && pChassis.backends.contains(.blackholeHwmon) && pChassis.backends.contains(.nvidiaNvml) && pChassis.role == .controllable,
              "Chassis classification mismatch: \(pChassis.backends) role=\(pChassis.role)")

        let pPrimary = probeClassify(#"""
        {"hostname":"server-a","os_pretty":"Ubuntu 24.04.4 LTS","board_vendor":"TYAN","board_name":"S8036GM2NE","hwmon_chips":[],"gpu_fans":[{"index":0,"name":"NVIDIA RTX A2000 12GB","fan_pct":48,"temp_c":76.0}],"ipmitool_present":true,"ipmi_dev_present":true,"tt_smi_present":false,"gpufand_active":false,"cpu_fan_curve_active":true}
        """#, id: "server-a")
        check(pPrimary.backends.contains(.tyanIpmi) && pPrimary.backends.contains(.cpuFanCurveDaemon) && pPrimary.backends.contains(.nvidiaNvml) && pPrimary.role == .controllable,
              "Primary classification mismatch: \(pPrimary.backends)")

        let pWorkstation = probeClassify(#"""
        {"hostname":"workstation","os_pretty":"Ubuntu 24.04 LTS","board_vendor":"ASUS","board_name":"Pro WS WRX80E","hwmon_chips":[{"hwmon_id":"hwmon3","name":"nct6798","fan_count":5,"pwm_count":3,"temp_count":6,"pwm_writable":true}],"gpu_fans":[],"ipmitool_present":false,"ipmi_dev_present":false,"tt_smi_present":false,"gpufand_active":false,"cpu_fan_curve_active":false}
        """#, id: "workstation")
        check(pWorkstation.backends.contains(.hwmonPwm) && pWorkstation.role == .controllable && pWorkstation.canCalibrateDirectly,
              "Generic writable hwmon workstation must be controllable + direct-calibratable")

        let pDell = probeClassify(#"""
        {"hostname":"dellnode","os_pretty":"Rocky 9","board_vendor":"Dell Inc.","board_name":"PowerEdge R750","hwmon_chips":[],"gpu_fans":[],"ipmitool_present":true,"ipmi_dev_present":true,"tt_smi_present":false,"gpufand_active":false,"cpu_fan_curve_active":false}
        """#, id: "dellnode")
        check(pDell.backends.contains(.dellIdracIpmi) && pDell.role == .controllable,
              "Dell PowerEdge with ipmitool must classify as dellIdracIpmi")

        let pCloud = probeClassify(#"""
        {"hostname":"cloud-vm","os_pretty":"Ubuntu 24.04 LTS","board_vendor":"Supermicro","board_name":"X11SCE-F","hwmon_chips":[],"gpu_fans":[],"ipmitool_present":true,"ipmi_dev_present":false,"tt_smi_present":false,"gpufand_active":false,"cpu_fan_curve_active":false}
        """#, id: "cloud-vm")
        check(pCloud.backends == [.none] && pCloud.role == .ignored,
              "Supermicro node without /dev/ipmi* or hwmon fans (cloud-vm) must classify as none + auto-ignored, got \(pCloud.backends) role=\(pCloud.role)")

        // 16. AutoCalibrationMath.inferBladeCount
        let b7 = AutoCalibrationMath.inferBladeCount(peakFreqHz: 1960.0 * 7.0 / 60.0, rpm: 1960.0)
        let b11 = AutoCalibrationMath.inferBladeCount(peakFreqHz: 2727.0 * 11.0 / 60.0, rpm: 2727.0)
        let bNoise = AutoCalibrationMath.inferBladeCount(peakFreqHz: 60.0, rpm: 2100.0)
        check(b7?.blades == 7 && (b7?.errorHz ?? 99.0) < 0.2, "Expected 7 blades for 1960 RPM @ 228.7 Hz, got \(String(describing: b7))")
        check(b11?.blades == 11 && (b11?.errorHz ?? 99.0) < 0.5, "Expected 11 blades for 11-blade 2727 RPM @ 500 Hz")
        check(bNoise == nil, "60 Hz unrelated mains tone must not match 2100 RPM fan blades")

        // 17. AutoCalibrationMath.detectPlateauAndJitter
        let calSamples: [(pwm: Int, rpm: Double)] = [
            (82, 1540), (82, 1540), (82, 1540),
            (84, 1540), (84, 1680), (84, 1540),
            (85, 1680), (85, 1680), (90, 1680), (90, 1680)
        ]
        let pj = AutoCalibrationMath.detectPlateauAndJitter(samples: calSamples)
        check(pj.plateaus[82] == 1540.0 && pj.plateaus[85] == 1680.0 && pj.jitterPwms == [84],
              "Expected 84% flagged as jitter boundary and clean 82/85 plateaus, got \(pj)")

        // 18. inferZoneFanMapping + detectSameRoomPresence
        let zFans = AutoCalibrationMath.inferZoneFanMapping(
            baselineRpms: ["FAN1": 980, "FAN2": 1820, "FAN5": 1820, "FANB": 1680],
            pulsedRpms: ["FAN1": 1400, "FAN2": 2940, "FAN5": 2380, "FANB": 1680]
        )
        check(zFans == ["FAN1", "FAN2", "FAN5"], "Expected case zone to map only shifted fans [FAN1, FAN2, FAN5], got \(zFans)")
        let sameRoom = AutoCalibrationMath.detectSameRoomPresence(baselinePeakDb: -62.0, pulsedPeakDb: -58.5, matchedBladeCount: 7)
        let remoteHost = AutoCalibrationMath.detectSameRoomPresence(baselinePeakDb: -62.0, pulsedPeakDb: -61.8, matchedBladeCount: nil)
        check(sameRoom.inRoom == true && remoteHost.inRoom == false,
              "Same-room pulse (+3.5 dB, 7b) must verify room presence while -61.8 dB remote stays false")
        print("Test13-18 autodetection & autocalibration unit tests PASSED")

        // 19. High-frequency (2.2-4.6 kHz) warble detection & .alphaBetaHF hunter scoring
        let n19 = Int(sr * 4.0)
        var hfWarbleWave = [Float](repeating: 0, count: n19)
        var hfCleanWave = [Float](repeating: 0, count: n19)
        for i in 0..<n19 {
            let t = Double(i) / sr
            let sW = 0.16 * sin(2.0 * .pi * 2263.0 * t)
                   + 0.16 * sin(2.0 * .pi * 2267.0 * t)
                   + 0.14 * sin(2.0 * .pi * 4520.0 * t)
                   + 0.14 * sin(2.0 * .pi * 4525.5 * t)
            hfWarbleWave[i] = Float(sW * 0.5)
            hfCleanWave[i] = Float((0.18 * sin(2.0 * .pi * 1132.0 * t) + 0.12 * sin(2.0 * .pi * 1509.0 * t)) * 0.5)
        }
        let s19W = engine.analyze(samples: hfWarbleWave, sampleRate: sr, alphaRpmHint: 9700.0)
        let s19C = engine.analyze(samples: hfCleanWave, sampleRate: sr, alphaRpmHint: 9700.0)
        check(s19W.warbleBands.count == 7, "Expected 7 warble bands, got \(s19W.warbleBands.count)")
        check((s19W.hfPeakHz ?? 0.0) >= 1800.0 && s19W.hfWhineScore > 30.0,
              "Expected HF whine detection (>30) for 2263/4520 Hz peaks, got hfWhine=\(s19W.hfWhineScore)")
        let hfBand2x = s19W.warbleBands.first { $0.lowHz == 1800.0 }
        let hfBand4x = s19W.warbleBands.first { $0.lowHz == 3600.0 }
        check(abs((hfBand2x?.warbleHz ?? 0) - 4.0) < 0.6 && (hfBand2x?.swingDb ?? 0) > 6.0,
              "Expected ~4 Hz warble in 1.8-3.6 kHz band, got \(String(describing: hfBand2x))")
        check(abs((hfBand4x?.warbleHz ?? 0) - 5.5) < 0.6 && (hfBand4x?.swingDb ?? 0) > 6.0,
              "Expected ~5.5 Hz warble in 3.6-8.0 kHz band, got \(String(describing: hfBand4x))")
        let whHfBad = AcousticEngine.computeWarbleHunterScore(snapshot: s19W, mode: .alphaBetaHF)
        let whHfClean = AcousticEngine.computeWarbleHunterScore(snapshot: s19C, mode: .alphaBetaHF)
        check(whHfClean.score < whHfBad.score,
              ".alphaBetaHF hunter must score clean chord (\(whHfClean.score)) strictly below HF warble (\(whHfBad.score))")
        print(String(format: "Test19 HF 2.2-4.6kHz warble: 2x=%.2fHz(%.1fdB) 4x=%.2fHz(%.1fdB) hfWhine=%.1f score(clean=%.1f < bad=%.1f)",
                     hfBand2x?.warbleHz ?? 0, hfBand2x?.swingDb ?? 0, hfBand4x?.warbleHz ?? 0, hfBand4x?.swingDb ?? 0,
                     s19W.hfWhineScore, whHfClean.score, whHfBad.score))

        // 20. 3x/4x harmonic clash penalty & Delta roomObstacleHz avoidance
        // Suppose alphaBpf=800 Hz (3x=2400 Hz) and betaBpf=600 Hz (4x=2400 Hz -> exact 3x/4x collision!) vs betaBpf=640 Hz (4x=2560 Hz)
        let clashHarm = AcousticEngine.computeControllableScore(snapshot: s19W, alphaBpfHz: 800.0, betaBpfHz: 600.02, staticBgHz: [])
        let clearHarm = AcousticEngine.computeControllableScore(snapshot: s19W, alphaBpfHz: 800.0, betaBpfHz: 642.0, staticBgHz: [])
        check(clashHarm.diss > clearHarm.diss,
              "3x/4x collision (2400 vs 2400 Hz, diss=\(clashHarm.diss)) must have higher dissonance than clear 642 Hz (\(clearHarm.diss))")
        let deltaObsFans = AcousticEngine.estimateDeltaFans(z0: 10, z1: 90, liveFanaRpm: 1400.0)
        let f2Hz = (deltaObsFans["FAN2"] ?? 2100.0) * 7.0 / 60.0
        let scNoObs = AcousticEngine.computeDeltaTTScore(fans: deltaObsFans, ttRpms: liveTT, z0: 10, z1: 90, snapshot: nil, roomObstacleHz: [])
        let scWithObs = AcousticEngine.computeDeltaTTScore(fans: deltaObsFans, ttRpms: liveTT, z0: 10, z1: 90, snapshot: nil, roomObstacleHz: [f2Hz])
        check(scWithObs.internalDiss > scNoObs.internalDiss && scWithObs.cost > scNoObs.cost,
              "Delta score must penalize cross-machine collision at \(f2Hz) Hz")
        print("Test20 3x/4x harmonic + Delta roomObstacleHz tests PASSED")

        // 21. spectralFlatness & hfWhineScore: smooth broadband noise vs piercing 4.5 kHz whistle
        var state: UInt64 = 0x9E3779B97F4A7C15
        var broadbandNoise = [Float](repeating: 0, count: n19)
        var whistleWave = [Float](repeating: 0, count: n19)
        for i in 0..<n19 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let r = (Double(state >> 33) / Double(1 << 31)) * 2.0 - 1.0
            broadbandNoise[i] = Float(r * 0.04)
            let t = Double(i) / sr
            whistleWave[i] = Float(r * 0.005 + 0.25 * sin(2.0 * .pi * 4500.0 * t))
        }
        let s21Smooth = engine.analyze(samples: broadbandNoise, sampleRate: sr)
        let s21Whistle = engine.analyze(samples: whistleWave, sampleRate: sr)
        check(s21Smooth.spectralFlatness > s21Whistle.spectralFlatness * 2.0 && s21Smooth.hfWhineScore < 15.0 && s21Whistle.hfWhineScore > 30.0,
              "Broadband flatness (\(s21Smooth.spectralFlatness)) must exceed whistle (\(s21Whistle.spectralFlatness)) with low HF whine (\(s21Smooth.hfWhineScore) vs \(s21Whistle.hfWhineScore))")
        print(String(format: "Test21 spectral smoothness: flat(noise=%.3f > whistle=%.3f) hfWhine(noise=%.1f < whistle=%.1f)",
                     s21Smooth.spectralFlatness, s21Whistle.spectralFlatness, s21Smooth.hfWhineScore, s21Whistle.hfWhineScore))

        // 22. diagnoseRoomClashes classifications
        let dHf = AcousticEngine.diagnoseRoomClashes(snapshot: s19W)
        let dDelta = AcousticEngine.diagnoseRoomClashes(snapshot: s11W)
        let dOk = AcousticEngine.diagnoseRoomClashes(snapshot: s21Smooth)
        check(dHf.severity == "alert" && (dHf.recommendedTarget == "alphaBeta" || dHf.recommendedTarget == "fleet"),
              "Expected alert/alphaBeta diagnosis for HF warble, got \(dHf)")
        check(dDelta.severity == "alert" && (dDelta.recommendedTarget == "delta" || dDelta.recommendedTarget == "fleet"),
              "Expected alert/delta diagnosis for 220 Hz warble, got \(dDelta)")
        check(dOk.severity == "ok" && dOk.recommendedTarget == "none",
              "Expected ok/none diagnosis for smooth broadband noise, got \(dOk)")
        print("Test22 diagnoseRoomClashes PASSED (\(dHf.headline) | \(dDelta.headline) | \(dOk.headline))")

        // 23. 35-blade Zeta RTX PRO 6000 blower + 9-blade Alpha CPU attribution (1271 / 1437 / 1455 / 1570 Hz)
        let z23Hints: [FanRpmHint] = [
            FanRpmHint(label: "Zeta GPU0", rpm: 2691.0, blades: [35, 36, 15, 1], toleranceHz: 14.0, toleranceRatio: 0.012, priority: 0),
            FanRpmHint(label: "Zeta GPU1", rpm: 2470.0, blades: [35, 36, 15, 1], toleranceHz: 14.0, toleranceRatio: 0.012, priority: 0),
            FanRpmHint(label: "Zeta GPU2", rpm: 2179.0, blades: [35, 36, 15, 1], toleranceHz: 14.0, toleranceRatio: 0.012, priority: 0),
            FanRpmHint(label: "Alpha CPU", rpm: 9700.0, blades: [9, 7], toleranceHz: 20.0, toleranceRatio: 0.015, priority: 0),
        ]
        var s23Sig = [Float](repeating: 0, count: n19)
        for i in 0..<n19 {
            let t = Double(i) / sr
            s23Sig[i] = Float(
                0.22 * sin(2.0 * .pi * 1271.0 * t)
                + 0.24 * sin(2.0 * .pi * 1437.0 * t)
                + 0.25 * sin(2.0 * .pi * 1455.0 * t)
                + 0.28 * sin(2.0 * .pi * 1570.0 * t)
            )
        }
        let s23 = engine.analyze(
            samples: s23Sig,
            sampleRate: sr,
            alphaRpmHint: 9700.0,
            betaRpmHint: nil,
            extraFanHints: z23Hints
        )
        let peakAt: (Double) -> TonalPeak? = { target in
            s23.topPeaks.min(by: { abs($0.freqHz - target) < abs($1.freqHz - target) })
        }
        let p1271 = peakAt(1271.0)
        let p1437 = peakAt(1437.0)
        let p1455 = peakAt(1455.0)
        let p1570 = peakAt(1570.0)
        check((p1271?.sourceHint.contains("Zeta GPU2") ?? false) && (p1271?.sourceHint.contains("35b") ?? false),
              "1271 Hz must attribute to Zeta GPU2 (35b), got \(p1271?.sourceHint ?? "nil")")
        check((p1437?.sourceHint.contains("Zeta GPU1") ?? false) && (p1437?.sourceHint.contains("35b") ?? false),
              "1437 Hz must attribute to Zeta GPU1 (35b), got \(p1437?.sourceHint ?? "nil")")
        check(p1455?.sourceHint.contains("Alpha CPU") ?? false,
              "1455 Hz must attribute to Alpha CPU (9b), got \(p1455?.sourceHint ?? "nil")")
        check((p1570?.sourceHint.contains("Zeta GPU0") ?? false) && (p1570?.sourceHint.contains("35b") ?? false),
              "1570 Hz must attribute to Zeta GPU0 (35b), got \(p1570?.sourceHint ?? "nil")")
        print("Test23 Zeta 35b & Alpha 9b attribution PASSED (\(p1271?.sourceHint ?? ""), \(p1437?.sourceHint ?? ""), \(p1455?.sourceHint ?? ""), \(p1570?.sourceHint ?? ""))")

        // 24. Major-Harmony interval scoring, ChordHarmonySummary, and optimizer bias
        let m3 = AcousticEngine.majorIntervalCost(f1: 1000.0, f2: 1250.0)
        let p5 = AcousticEngine.majorIntervalCost(f1: 1000.0, f2: 1500.0)
        let m2 = AcousticEngine.majorIntervalCost(f1: 1271.0, f2: 1312.0)
        let tritone = AcousticEngine.majorIntervalCost(f1: 1000.0, f2: 1414.0)
        check(m3.cost < 0.0 && m3.label.contains("Major 3rd"), "1000:1250 must score as Major 3rd, got \(m3)")
        check(p5.cost < m3.cost && p5.label.contains("Perfect 5th"), "1000:1500 must score strongest as Perfect 5th, got \(p5)")
        check(m2.cost > 20.0 && m2.label.contains("Minor 2nd"), "1271:1312 must be penalized as Minor 2nd, got \(m2)")
        check(tritone.cost > 15.0 && tritone.label.contains("Tritone"), "1000:1414 must be penalized as Tritone, got \(tritone)")

        let majorPeaks = [
            TonalPeak(freqHz: 1046.5, levelDb: -50.0, levelDba: -48.0, snrDb: 20.0, inferredBladeCount: 35, inferredRpm: nil, sourceHint: "C6"),
            TonalPeak(freqHz: 1318.5, levelDb: -50.0, levelDba: -48.0, snrDb: 20.0, inferredBladeCount: 35, inferredRpm: nil, sourceHint: "E6"),
            TonalPeak(freqHz: 1568.0, levelDb: -50.0, levelDba: -48.0, snrDb: 20.0, inferredBladeCount: 35, inferredRpm: nil, sourceHint: "G6"),
        ]
        let chromaticPeaks = [
            TonalPeak(freqHz: 1271.0, levelDb: -50.0, levelDba: -48.0, snrDb: 20.0, inferredBladeCount: 35, inferredRpm: nil, sourceHint: "D#6"),
            TonalPeak(freqHz: 1312.0, levelDb: -50.0, levelDba: -48.0, snrDb: 20.0, inferredBladeCount: 35, inferredRpm: nil, sourceHint: "E6"),
            TonalPeak(freqHz: 1437.0, levelDb: -50.0, levelDba: -48.0, snrDb: 20.0, inferredBladeCount: 35, inferredRpm: nil, sourceHint: "F6"),
            TonalPeak(freqHz: 1570.0, levelDb: -50.0, levelDba: -48.0, snrDb: 20.0, inferredBladeCount: 35, inferredRpm: nil, sourceHint: "G6"),
        ]
        let hMajor = AcousticEngine.evaluateRoomChordHarmony(peaks: majorPeaks)
        let hChrom = AcousticEngine.evaluateRoomChordHarmony(peaks: chromaticPeaks)
        check(hMajor.isMajorConsonant && hMajor.score > hChrom.score + 25.0 && hMajor.label.contains("Major Triad"),
              "C6-E6-G6 must score Major Triad consonant (\(hMajor)) well above chromatic cluster (\(hChrom))")
        check(!hChrom.isMajorConsonant && hChrom.label.contains("Chromatic"),
              "1271-1312-1437-1570 chromatic cluster must fail consonant gate, got \(hChrom)")

        let scP5 = AcousticEngine.computeControllableScore(snapshot: s1, alphaBpfHz: 1500.0, betaBpfHz: 1000.0, staticBgHz: [], majorHarmony: true)
        let scTritone = AcousticEngine.computeControllableScore(snapshot: s1, alphaBpfHz: 1414.0, betaBpfHz: 1000.0, staticBgHz: [], majorHarmony: true)
        check(scP5.cost < scTritone.cost,
              "Major harmony mode must prefer Perfect 5th (cost=\(scP5.cost)) over Tritone (cost=\(scTritone.cost))")

        let dFansMajor = AcousticEngine.estimateDeltaFans(z0: 10, z1: 90, liveFanaRpm: 1400.0)
        let scMajorDelta = AcousticEngine.computeDeltaTTScore(fans: dFansMajor, ttRpms: liveTT, z0: 10, z1: 90, snapshot: nil, roomObstacleHz: [], majorHarmony: true)
        check(scMajorDelta.cost.isFinite, "computeDeltaTTScore with majorHarmony must be finite")
        print(String(format: "Test24 Major Harmony PASSED (triad=%.1f [%@] vs chrom=%.1f [%@], p5=%.1f < tritone=%.1f)",
                     hMajor.score, hMajor.label, hChrom.score, hChrom.label, scP5.cost, scTritone.cost))

        // 25. Zeta upward-only thermal floor & suggestZetaMajorChords sub-80C beat separation
        check(AcousticEngine.zetaThermalFloor(tempC: 88.0, livePct: 80) == 100, "Zeta >=87C must enforce 100%")
        check(AcousticEngine.zetaThermalFloor(tempC: 84.0, livePct: 70) == 85, "Zeta 84C floor must be 85%")
        check(AcousticEngine.zetaThermalFloor(tempC: 74.0, livePct: 54) == 54, "Zeta <80C floor must preserve livePct 54%")

        let zetaLiveTemps = [84.0, 74.0, 73.0, 81.0]
        let zetaLivePcts = [85, 54, 54, 70]
        let zetaLiveRpms = [2846.0, 1794.0, 1802.0, 2345.0]
        let zetaCands = AcousticOptimizer.suggestZetaMajorChords(
            tempsC: zetaLiveTemps,
            livePcts: zetaLivePcts,
            liveRpms: zetaLiveRpms,
            roomObstacleHz: [1455.0],
            majorHarmony: true,
            maxCandidates: 6
        )
        check(!zetaCands.isEmpty, "suggestZetaMajorChords must return candidates")
        let topZeta = zetaCands[0]
        for i in 0..<4 {
            check(topZeta.duties[i] >= topZeta.baseDuties[i] && topZeta.duties[i] <= 100,
                  "Zeta GPU\(i) duty \(topZeta.duties[i])% must never drop below floor \(topZeta.baseDuties[i])%")
        }
        check(topZeta.duties[1] != topZeta.duties[2],
              "Top Zeta chord must separate 54/54% unison beat on GPU1/GPU2, got \(topZeta.duties)")
        let hotZeta = AcousticOptimizer.suggestZetaMajorChords(
            tempsC: [87.0, 84.0, 81.0, 81.0],
            livePcts: [100, 85, 70, 70],
            liveRpms: [3360.0, 2856.0, 2352.0, 2352.0]
        )
        check((hotZeta.first?.duties[0] ?? 0) == 100, "Hot 87C Zeta GPU0 must remain pinned at 100%")
        print("Test25 Zeta thermal floor & Major-Chord separation PASSED (top=\(topZeta.duties) [\(topZeta.chordSummary)] harmony=\(String(format: "%.0f", topZeta.harmonyScore))%)")

        // 26. Cooling zone acoustic autodetection (quiet Noctua 100% Max Cool vs loud case fans)
        let silentNoctuaSweep: [(duty: Int, splDba: Double, swingDb: Double, score: Double, zonePeakDba: Double?)] = [
            (duty: 80, splDba: -41.5, swingDb: 12.1, score: 118.0, zonePeakDba: -64.0),
            (duty: 90, splDba: -41.4, swingDb: 12.3, score: 119.5, zonePeakDba: -63.0),
            (duty: 100, splDba: -41.2, swingDb: 12.5, score: 120.2, zonePeakDba: -61.5),
        ]
        let quietRes = AcousticEngine.classifyCoolingZoneAcousticImpact(
            zoneName: "Delta Noctua (z1)",
            sweepPoints: silentNoctuaSweep,
            referenceLoudZoneDeltaDba: 3.4
        )
        check(quietRes.isQuietMaxCool && quietRes.recommendedTargetDuty == 100 && quietRes.recommendedMinDuty == 100,
              "Silent Noctua across 80->100% (Δ0.3 dBA vs loud Δ3.4 dBA) must autodetect MAX_COOL=100%, got \(quietRes)")

        let loudCaseSweep: [(duty: Int, splDba: Double, swingDb: Double, score: Double, zonePeakDba: Double?)] = [
            (duty: 8, splDba: -42.0, swingDb: 11.0, score: 112.0, zonePeakDba: -54.0),
            (duty: 12, splDba: -40.2, swingDb: 13.5, score: 124.0, zonePeakDba: -49.0),
            (duty: 16, splDba: -38.1, swingDb: 16.0, score: 138.0, zonePeakDba: -44.0),
        ]
        let loudRes = AcousticEngine.classifyCoolingZoneAcousticImpact(
            zoneName: "Delta Case (z0)",
            sweepPoints: loudCaseSweep,
            referenceLoudZoneDeltaDba: 3.9
        )
        check(!loudRes.isQuietMaxCool && loudRes.recommendedTargetDuty == 8,
              "Loud case fans (+3.9 dBA, peak -44 dBA) must NOT max-cool and should pick quietest 8%, got \(loudRes)")
        print("Test26 Zone acoustic autodetection PASSED (\(quietRes.reason) | \(loudRes.reason))")

        print("ALL FANSYMPHONY TESTS PASSED")
    }
}
