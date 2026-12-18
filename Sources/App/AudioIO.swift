import AVFoundation
import Foundation

enum AudioError: LocalizedError {
    case format, noInput, playbackOverflow
    case queue(String, Int32)
    var errorDescription: String? {
        switch self {
        case .format: return "无法建立音频格式，请重新开始或更换音频设备。"
        case .noInput: return "系统没有可用的音频输入设备。请重新连接耳机或使用手机麦克风。"
        case let .queue(operation, code): return "\(operation)失败（\(code)）。麦克风已授权不代表录音已启动，请查看连接诊断。"
        case .playbackOverflow: return "译音积压超过 20 秒，已停止同传。请检查网络后重新开始。"
        }
    }
}

// Serializes the final partial packet with a possible in-flight tap callback.
// The continuation is nonblocking and is finished by the model after stopCapture.
final class CapturePackets: @unchecked Sendable {
    private let lock = NSLock()
    private var framer = PCMFramer()
    private var stopped = false
    private let emit: @Sendable (Data) -> Void

    init(emit: @escaping @Sendable (Data) -> Void) { self.emit = emit }

    func append(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        guard !stopped else { return }
        framer.append(data).forEach(emit)
    }

    func finish() {
        lock.lock(); defer { lock.unlock() }
        guard !stopped else { return }
        stopped = true
        if let last = framer.finish() { emit(last) }
    }
}

@MainActor
final class AudioIO {
    private var tapPackets: CapturePackets?
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var capture: PCMInputQueue?
    private(set) var echoCancelledCapture = false
    private var meterInstalled = false
    var onLevel: (@Sendable (Float) -> Void)?
    var onOutputLevel: (@Sendable (Float) -> Void)?
    var onInputBuffer: (@Sendable (Int) -> Void)?
    private var playbackGeneration = UUID()
    private var pendingPCM = Data()
    private(set) var pendingSamples = 0
    private let outputFormat: AVAudioFormat
    private let outputRate: Double
    init(outputRate: Double = 16000) {
        self.outputRate = outputRate
        outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: outputRate,
                                    channels: 1, interleaved: false)!
    }
    var onPlaybackChanged: ((Bool) -> Void)?
    var isPlaying: Bool { pendingSamples > 0 }

    func start(voiceProcessing: Bool, emit: @escaping @Sendable (Data) -> Void,
               failure: @escaping @Sendable (String) -> Void) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default,
                                options: [.defaultToSpeaker, .allowBluetooth])
        try session.setPreferredIOBufferDuration(0.02)
        try session.setActive(true)
        guard session.isInputAvailable else { throw AudioError.noInput }
        let usesSpeaker = voiceProcessing && session.currentRoute.outputs.contains { $0.portType == .builtInSpeaker }
        if usesSpeaker { try engine.inputNode.setVoiceProcessingEnabled(true) }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: outputFormat)
        let reportOutput = onOutputLevel
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { reportOutput?(0); return }
            var energy: Float = 0
            for i in 0..<Int(buffer.frameLength) { let value = samples[i * buffer.stride]; energy += value * value }
            reportOutput?(min(1, sqrt(energy / Float(buffer.frameLength)) * 6))
        }
        meterInstalled = true
        // Capture and render on the same Voice Processing I/O unit so the
        // echo canceller receives the actual loudspeaker reference.
        if usesSpeaker {
            let input = engine.inputNode
            let hardware = input.outputFormat(forBus: 0)
            guard hardware.sampleRate > 0, hardware.channelCount > 0,
                  let mono = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000,
                                           channels: 1, interleaved: true),
                  let converter = AVAudioConverter(from: hardware, to: mono) else { throw AudioError.format }
            let packets = CapturePackets(emit: emit)
            tapPackets = packets
            let received = onInputBuffer
            let meter = onLevel
            input.installTap(onBus: 0, bufferSize: 1024, format: hardware) { buffer, _ in
                let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * 16000 / hardware.sampleRate)) + 32
                guard let out = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: capacity) else { return }
                var supplied = false
                var error: NSError?
                let result = converter.convert(to: out, error: &error) { _, status in
                    if supplied { status.pointee = .noDataNow; return nil }
                    supplied = true; status.pointee = .haveData; return buffer
                }
                if result == .error { failure("麦克风重采样失败"); return }
                guard out.frameLength > 0, let samples = out.int16ChannelData?[0] else { return }
                let data = Data(bytes: samples, count: Int(out.frameLength) * 2)
                received?(data.count)
                meter?(PCMLevel.normalized(data))
                packets.append(data)
            }
            echoCancelledCapture = true
        }
        engine.prepare()
        try engine.start()
        player.play()
        if echoCancelledCapture { return }
        let queue = PCMInputQueue(emit: emit, meter: onLevel ?? { _ in },
                                  received: onInputBuffer ?? { _ in }, failure: failure)
        capture = queue
        try queue.start()
    }
    #if DEBUG
    // Drive the same player graph as live playback without depending on the simulator microphone.
    func startRenderTest() throws {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: outputFormat)
        try engine.enableManualRenderingMode(.offline, format: outputFormat, maximumFrameCount: 1024)
        try engine.start()
        player.play()
    }

    func renderTestBlock() throws -> [Float] {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: 1024),
              try engine.renderOffline(1024, to: buffer) == .success,
              let channel = buffer.floatChannelData?[0] else { throw AudioError.format }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }
    #endif

    // Typed turns do not need microphone permission or a capture tap.
    func startPlaybackOnly() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio)
        try session.setActive(true)
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: outputFormat)
        engine.prepare()
        try engine.start()
        player.play()
    }

    func stopCapture() {
        if echoCancelledCapture { engine.inputNode.removeTap(onBus: 0); echoCancelledCapture = false }
        tapPackets?.finish(); tapPackets = nil
        capture?.stop(); capture = nil
    }
    func play(_ data: Data) throws {
        pendingPCM.append(data)
        let count = pendingPCM.count / 2
        guard count > 0 else { return }
        guard pendingSamples + count <= Int(outputRate * 20) else { throw AudioError.playbackOverflow }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(count)),
              let samples = buffer.floatChannelData?[0] else { throw AudioError.format }
        buffer.frameLength = AVAudioFrameCount(count)
        let bytes = [UInt8](pendingPCM.prefix(count * 2))
        for index in 0..<count {
            let raw = UInt16(bytes[2 * index]) | (UInt16(bytes[2 * index + 1]) << 8)
            samples[index] = Float(Int16(bitPattern: raw)) / 32768
        }
        pendingPCM.removeFirst(count * 2)
        pendingSamples += count
        onPlaybackChanged?(true)
        let generation = playbackGeneration
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.playbackGeneration == generation else { return }
                self.pendingSamples = max(0, self.pendingSamples - count)
                self.onPlaybackChanged?(self.pendingSamples > 0)
            }
        }
        if !player.isPlaying { player.play() }
    }
    func clearPlayback() {
        playbackGeneration = UUID()
        if player.engine != nil { player.stop() }
        pendingSamples = 0; pendingPCM.removeAll()
        onPlaybackChanged?(false); onOutputLevel?(0)
    }
    func shutdown() {
        stopCapture(); clearPlayback(); engine.stop()
        if meterInstalled { engine.mainMixerNode.removeTap(onBus: 0); meterInstalled = false }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    var isSpeaker: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .builtInSpeaker }
    }
    var inputName: String {
        AVAudioSession.sharedInstance().currentRoute.inputs.map(\.portName).joined(separator: "、")
    }
    var routeName: String {
        AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portName).joined(separator: "、")
    }
}
