import AVFoundation
import Foundation

public final class IOSMicCapture: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var ring: [Float]
    private var writeIdx = 0
    private var filled = 0
    private let capacity: Int

    public private(set) var inputRate: Double = 48_000.0
    public private(set) var isRunning: Bool = false
    public var onPcmChunk: (([Float]) -> Void)?

    public init(maxSeconds: Double = 16.0) {
        self.capacity = Int(48_000.0 * maxSeconds)
        self.ring = [Float](repeating: 0, count: capacity)
    }

    public static func ensurePermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    public func start() throws {
        stop()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetooth])
        try session.setPreferredSampleRate(48_000.0)
        try session.setActive(true)

        let input = engine.inputNode
        let hwFmt = input.outputFormat(forBus: 0)
        let targetFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000.0, channels: 1, interleaved: false)!
        self.inputRate = 48_000.0

        let converter = AVAudioConverter(from: hwFmt, to: targetFmt)
        input.installTap(onBus: 0, bufferSize: 2048, format: hwFmt) { [weak self] buf, _ in
            guard let self else { return }
            let samples: [Float]
            if hwFmt.sampleRate == targetFmt.sampleRate && hwFmt.channelCount == 1,
               let ch = buf.floatChannelData?[0] {
                samples = Array(UnsafeBufferPointer(start: ch, count: Int(buf.frameLength)))
            } else if let conv = converter {
                let ratio = targetFmt.sampleRate / max(hwFmt.sampleRate, 1.0)
                let outCap = AVAudioFrameCount(max(64, Int(Double(buf.frameLength) * ratio) + 32))
                guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetFmt, frameCapacity: outCap) else { return }
                var err: NSError?
                var fed = false
                conv.convert(to: outBuf, error: &err) { _, outStatus in
                    if fed {
                        outStatus.pointee = .noDataNow
                        return nil
                    }
                    fed = true
                    outStatus.pointee = .haveData
                    return buf
                }
                if err == nil, let ch = outBuf.floatChannelData?[0] {
                    samples = Array(UnsafeBufferPointer(start: ch, count: Int(outBuf.frameLength)))
                } else {
                    return
                }
            } else {
                return
            }
            self.appendSamples(samples)
            self.onPcmChunk?(samples)
        }

        engine.prepare()
        try engine.start()
        isRunning = true
    }

    public func stop() {
        if isRunning {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            isRunning = false
        }
    }

    private func appendSamples(_ chunk: [Float]) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        for s in chunk {
            ring[writeIdx] = s
            writeIdx = (writeIdx + 1) % capacity
            if filled < capacity { filled += 1 }
        }
        lock.unlock()
    }

    public func snapshotSamples(seconds: Double) -> [Float] {
        let want = min(capacity, Int(48_000.0 * seconds))
        lock.lock()
        let count = min(filled, want)
        var out = [Float](repeating: 0, count: count)
        if count > 0 {
            let start = (writeIdx - count + capacity) % capacity
            if start + count <= capacity {
                out.replaceSubrange(0..<count, with: ring[start..<(start + count)])
            } else {
                let first = capacity - start
                out.replaceSubrange(0..<first, with: ring[start..<capacity])
                out.replaceSubrange(first..<count, with: ring[0..<(count - first)])
            }
        }
        lock.unlock()
        return out
    }
}

public final class IOSBandAudioMonitor: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var attached = false

    public func play(samples: [Float], sampleRate: Double = 48_000.0) {
        stop()
        guard !samples.isEmpty else { return }
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buf.frameLength = AVAudioFrameCount(samples.count)
        if let ch = buf.floatChannelData?[0] {
            _ = samples.withUnsafeBufferPointer { ptr in
                memcpy(ch, ptr.baseAddress!, samples.count * MemoryLayout<Float>.size)
            }
        }
        if !attached {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: fmt)
            attached = true
        }
        try? engine.start()
        player.scheduleBuffer(buf, at: nil, options: .loops)
        player.play()
    }

    public func stop() {
        if player.isPlaying { player.stop() }
        if engine.isRunning { engine.stop() }
    }
}
