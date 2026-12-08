import AVFoundation
import Foundation
import os.lock

public final class FloatRingBuffer {
    private var storage: [Float]
    private var writeIndex: Int = 0
    private var filledCount: Int = 0
    private var lock = os_unfair_lock_s()
    public let capacity: Int

    public init(capacity: Int) {
        self.capacity = max(1024, capacity)
        self.storage = [Float](repeating: 0, count: self.capacity)
    }

    public func append(_ ptr: UnsafePointer<Float>, count: Int) {
        guard count > 0 else { return }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        if count >= capacity {
            let offset = count - capacity
            for i in 0..<capacity {
                storage[i] = ptr[offset + i]
            }
            writeIndex = 0
            filledCount = capacity
            return
        }
        let first = min(count, capacity - writeIndex)
        for i in 0..<first {
            storage[writeIndex + i] = ptr[i]
        }
        let rem = count - first
        if rem > 0 {
            for i in 0..<rem {
                storage[i] = ptr[first + i]
            }
        }
        writeIndex = (writeIndex + count) % capacity
        filledCount = min(capacity, filledCount + count)
    }

    public func latest(count requested: Int) -> [Float] {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        let n = min(max(0, requested), filledCount)
        guard n > 0 else { return [] }
        var out = [Float](repeating: 0, count: n)
        let start = (writeIndex - n + capacity) % capacity
        let first = min(n, capacity - start)
        for i in 0..<first {
            out[i] = storage[start + i]
        }
        let rem = n - first
        if rem > 0 {
            for i in 0..<rem {
                out[first + i] = storage[i]
            }
        }
        return out
    }

    public func reset() {
        os_unfair_lock_lock(&lock)
        writeIndex = 0
        filledCount = 0
        os_unfair_lock_unlock(&lock)
    }
}

public final class MicCapture {
    public let targetSampleRate: Double = 48_000.0
    public let ring: FloatRingBuffer
    private var engine: AVAudioEngine?
    private var suppressLock = os_unfair_lock_s()
    private var _suppressCapture: Bool = false
    public var suppressCapture: Bool {
        get {
            os_unfair_lock_lock(&suppressLock)
            defer { os_unfair_lock_unlock(&suppressLock) }
            return _suppressCapture
        }
        set {
            os_unfair_lock_lock(&suppressLock)
            _suppressCapture = newValue
            os_unfair_lock_unlock(&suppressLock)
        }
    }
    public private(set) var isRunning: Bool = false
    public private(set) var inputName: String = "Default Mic"
    public private(set) var inputRate: Double = 48_000.0
    public var onPcmChunk: (([Float]) -> Void)?

    public init(maxSeconds: Double = 16.0) {
        self.ring = FloatRingBuffer(capacity: Int(48_000.0 * maxSeconds))
    }

    public static func ensurePermission() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { cont in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    cont.resume(returning: granted)
                }
            }
        default:
            return false
        }
    }

    public func start() throws {
        if isRunning { return }
        ring.reset()
        let eng = AVAudioEngine()
        let input = eng.inputNode
        let hwFormat = input.outputFormat(forBus: 0)
        guard hwFormat.channelCount > 0 && hwFormat.sampleRate > 0 else {
            throw NSError(domain: "FanSymphony.Mic", code: 1, userInfo: [NSLocalizedDescriptionKey: "No active audio input device"])
        }
        inputRate = hwFormat.sampleRate
        if let dev = AVCaptureDevice.default(for: .audio) {
            inputName = dev.localizedName
        }

        let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: targetSampleRate, channels: 1, interleaved: false)!
        let converter = AVAudioConverter(from: hwFormat, to: targetFormat)
        let ringRef = self.ring
        let targetSr = self.targetSampleRate
        let chunkCb = self.onPcmChunk

        input.installTap(onBus: 0, bufferSize: 4096, format: hwFormat) { [weak self] buffer, _ in
            if self?.suppressCapture == true { return }
            if abs(hwFormat.sampleRate - targetSr) < 1.0, let ch = buffer.floatChannelData {
                let frameLen = Int(buffer.frameLength)
                if hwFormat.channelCount == 1 {
                    ringRef.append(ch[0], count: frameLen)
                    if let cb = chunkCb, frameLen > 0 {
                        cb(Array(UnsafeBufferPointer(start: ch[0], count: frameLen)))
                    }
                } else {
                    var mono = [Float](repeating: 0, count: frameLen)
                    let scale = 1.0 / Float(hwFormat.channelCount)
                    for c in 0..<Int(hwFormat.channelCount) {
                        let cPtr = ch[c]
                        for i in 0..<frameLen { mono[i] += cPtr[i] * scale }
                    }
                    mono.withUnsafeBufferPointer { mp in
                        ringRef.append(mp.baseAddress!, count: frameLen)
                    }
                    chunkCb?(mono)
                }
                return
            }
            guard let conv = converter else { return }
            let ratio = targetSr / hwFormat.sampleRate
            let outFrames = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio) + 64)
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outFrames) else { return }
            var err: NSError?
            var didConsume = false
            conv.convert(to: outBuf, error: &err) { _, outStatus in
                if didConsume {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                didConsume = true
                outStatus.pointee = .haveData
                return buffer
            }
            if err == nil, let outPtr = outBuf.floatChannelData?[0], outBuf.frameLength > 0 {
                let nOut = Int(outBuf.frameLength)
                ringRef.append(outPtr, count: nOut)
                if let cb = chunkCb {
                    cb(Array(UnsafeBufferPointer(start: outPtr, count: nOut)))
                }
            }
        }

        eng.prepare()
        try eng.start()
        self.engine = eng
        self.isRunning = true
    }

    public func stop() {
        guard isRunning else { return }
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        isRunning = false
    }

    public func latestSamples(seconds: Double) -> [Float] {
        ring.latest(count: Int(targetSampleRate * seconds))
    }

    public static func writeWavData(samples: [Float], sampleRate: Double = 48_000.0) -> Data {
        let sr = UInt32(sampleRate)
        let n = samples.count
        let dataBytes = UInt32(n * 2)
        var d = Data(capacity: 44 + Int(dataBytes))
        func appendLE32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
        }
        func appendLE16(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
        }
        d.append(contentsOf: "RIFF".utf8)
        appendLE32(36 + dataBytes)
        d.append(contentsOf: "WAVE".utf8)
        d.append(contentsOf: "fmt ".utf8)
        appendLE32(16)          // PCM chunk size
        appendLE16(1)           // PCM
        appendLE16(1)           // mono
        appendLE32(sr)
        appendLE32(sr * 2)      // byte rate
        appendLE16(2)           // block align
        appendLE16(16)          // bits per sample
        d.append(contentsOf: "data".utf8)
        appendLE32(dataBytes)
        for s in samples {
            let clamped = max(-1.0, min(1.0, s))
            var v = Int16(clamped * 32767.0).littleEndian
            withUnsafeBytes(of: &v) { d.append(contentsOf: $0) }
        }
        return d
    }

    public static func loadWavMono(url: URL) throws -> (samples: [Float], sampleRate: Double) {
        let file = try AVAudioFile(forReading: url)
        let fmt = file.processingFormat
        let count = AVAudioFrameCount(file.length)
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: count) else {
            throw NSError(domain: "FanSymphony.Wav", code: 2, userInfo: [NSLocalizedDescriptionKey: "Buffer allocation failed"])
        }
        try file.read(into: buf)
        let n = Int(buf.frameLength)
        var out = [Float](repeating: 0, count: n)
        let chCount = Int(fmt.channelCount)
        if let ch = buf.floatChannelData, chCount > 0 {
            let scale = 1.0 / Float(chCount)
            for c in 0..<chCount {
                let ptr = ch[c]
                for i in 0..<n { out[i] += ptr[i] * scale }
            }
        }
        return (out, fmt.sampleRate)
    }
}

public final class BandAudioPlayer {
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var sessionToken: Int = 0

    public init() {}

    public func stop() {
        sessionToken &+= 1
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
    }

    public func playFiltered(
        samples: [Float],
        sampleRate: Double = 48_000.0,
        lowHz: Double,
        highHz: Double,
        onComplete: @escaping @Sendable () -> Void
    ) {
        stop()
        let filtered = AcousticEngine.bandpassFilter(samples: samples, sampleRate: sampleRate, lowHz: lowHz, highHz: highHz, gainBoost: 4.0)
        guard !filtered.isEmpty,
              let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(filtered.count)) else {
            DispatchQueue.main.async { onComplete() }
            return
        }
        buf.frameLength = AVAudioFrameCount(filtered.count)
        if let dst = buf.floatChannelData?[0] {
            for i in 0..<filtered.count { dst[i] = filtered[i] }
        }
        let eng = AVAudioEngine()
        let node = AVAudioPlayerNode()
        eng.attach(node)
        eng.connect(node, to: eng.mainMixerNode, format: fmt)
        do {
            try eng.start()
            self.engine = eng
            self.player = node
            let tok = self.sessionToken
            node.scheduleBuffer(buf, at: nil, options: []) { [weak self] in
                DispatchQueue.main.async {
                    if self?.sessionToken == tok {
                        self?.stop()
                        onComplete()
                    }
                }
            }
            node.play()
        } catch {
            self.stop()
            DispatchQueue.main.async { onComplete() }
        }
    }
}
