import AVFoundation
import Darwin
import Copus

private let mono = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!

private final class Capture {
    let encoder: OpaquePointer
    let converter: AVAudioConverter
    let socket: VoiceTransport
    let codec: UInt8
    let automatic: Bool
    private var hangover = 0
    private var samples = [Float]()

    init(_ source: AVAudioFormat, _ socket: VoiceTransport, _ codec: UInt8, _ automatic: Bool) throws {
        guard let converter = AVAudioConverter(from: source, to: mono),
              let encoder = opus_encoder_create(48000, 1, 2048, nil) else { throw CocoaError(.coderInvalidValue) }
        self.converter = converter
        self.encoder = encoder
        self.socket = socket
        self.codec = codec
        self.automatic = automatic
    }
    deinit { opus_encoder_destroy(encoder) }

    func install(on input: AVAudioInputNode, format: AVAudioFormat) {
        // Keep the render callback outside main-actor isolation.
        input.installTap(onBus: 0, bufferSize: 960, format: format) { [self] buffer, _ in
            consume(buffer)
        }
    }

    func consume(_ buffer: AVAudioPCMBuffer) {
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * 48000 / buffer.format.sampleRate) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: capacity) else { return }
        var supplied = false
        let result = converter.convert(to: output, error: nil) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard result != .error, let pcm = output.floatChannelData else { return }
        samples.append(contentsOf: UnsafeBufferPointer(start: pcm[0], count: Int(output.frameLength)))
        while samples.count >= 960 {
            if automatic {
                let power = samples.prefix(960).reduce(Float.zero) { $0 + $1 * $1 } / 960
                if power > 0.0001 { hangover = 15 }
                else if hangover > 0 {
                    hangover -= 1
                    if hangover == 0 { socket.transmit(Data([1, codec])) }
                }
                if hangover == 0 { samples.removeFirst(960); continue }
            }
            var packet = [UInt8](repeating: 0, count: 1275)
            let n = opus_encode_float(encoder, samples, 960, &packet, 1275)
            samples.removeFirst(960)
            if n > 0 {
                socket.transmit(Data([1, codec]) + Data(packet.prefix(Int(n))))
            }
        }
    }
}

@MainActor final class Voice {
    private let engine = AVAudioEngine()
    private var players = [Int: AVAudioPlayerNode]()
    private var decoders = [Int: OpaquePointer]()
    private var capture: Capture?
    private var queuedFrames: [Int: Int] = [:]
    private var lastPacket: [Int: ContinuousClock.Instant] = [:]

    private func release(_ id: Int) {
        if let player = players.removeValue(forKey: id) {
            player.stop()
            engine.detach(player)
        }
        if let decoder = decoders.removeValue(forKey: id) { opus_decoder_destroy(decoder) }
        queuedFrames[id] = nil
        lastPacket[id] = nil
    }

    func silence() {
        for id in Array(players.keys) { release(id) }
    }

    private func activate(recording: Bool = false) throws {
        let session = AVAudioSession.sharedInstance()
        if recording {
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
        } else {
            try session.setCategory(.playback, mode: .spokenAudio)
        }
        try session.setPreferredSampleRate(48000)
        try session.setActive(true)
    }

    private var levels: [Int: Float] = [:]

    func configure(_ levels: [Int: Float]) {
        self.levels = levels
        for (id, player) in players {
            player.volume = levels[id] ?? 1
        }
    }

    func play(_ data: Data) throws {
        guard data.count > 4, data[0] == 2, [4,5].contains(data[1]) else { return }
        let id = Int(data[2]) * 256 + Int(data[3])
        let volume = levels[id] ?? 1
        guard volume > 0 else { return }
        if players[id] == nil {
            for (old, time) in lastPacket where time.duration(to: .now) > .seconds(10) {
                release(old)
            }
            guard players.count < 64 else { return }
            if !engine.isRunning { try activate() }
            guard let decoder = opus_decoder_create(48000, 1, nil) else { return }
            decoders[id] = decoder
            let player = AVAudioPlayerNode()
            player.volume = volume
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: mono)
            players[id] = player
        }
        guard let player = players[id], let decoder = decoders[id],
              let buffer = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 5760),
              let pcm = buffer.floatChannelData else { return }
        lastPacket[id] = .now
        let count = opus_decode_float(decoder, Array(data.dropFirst(4)), Int32(data.count - 4), pcm[0], 5760, 0)
        guard count > 0 else { return }
        buffer.frameLength = AVAudioFrameCount(count)
        if !engine.isRunning { try engine.start() }
        // Bound per-speaker latency when audio arrives in bursts.
        let frames = Int(count)
        if queuedFrames[id, default: 0] + frames > 11520 {
            release(id)
            return
        }
        queuedFrames[id, default: 0] += frames
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self, weak player] _ in
            Task { @MainActor in
                guard let self, let player, self.players[id] === player else { return }
                self.queuedFrames[id, default: 0] -= frames
                if self.queuedFrames[id] == 0 { player.pause() }
            }
        }
        if !player.isPlaying {
            // Hold two 20 ms frames before the first render of a talk burst.
            let when = mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.04)
            player.play(at: AVAudioTime(hostTime: when))
        }
    }

    func record(codec: UInt8, socket: VoiceTransport, automatic: Bool) throws {
        guard capture == nil else { return }
        silence()
        engine.stop()
        try activate(recording: true)
        let input = engine.inputNode
        if !input.isVoiceProcessingEnabled {
            try input.setVoiceProcessingEnabled(true)
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CocoaError(.coderInvalidValue) }
        let capture = try Capture(format, socket, codec, automatic)
        self.capture = capture
        capture.install(on: input, format: format)
        if !engine.isRunning { try engine.start() }
    }

    func end() {
        guard let capture else { return }
        engine.inputNode.removeTap(onBus: 0)
        capture.socket.transmit(Data([1, capture.codec]))
        self.capture = nil
        engine.stop()
        silence()
        try? engine.inputNode.setVoiceProcessingEnabled(false)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func stop() {
        end()
        engine.stop()
        silence()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
