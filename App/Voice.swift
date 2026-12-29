import AVFoundation
import Copus

private let mono = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!

private final class Capture {
    let encoder: OpaquePointer
    let converter: AVAudioConverter
    let socket: URLSessionWebSocketTask
    let codec: UInt8
    let automatic: Bool
    private var hangover = 0
    private var samples = [Float]()

    init(_ source: AVAudioFormat, _ socket: URLSessionWebSocketTask, _ codec: UInt8, _ automatic: Bool) throws {
        guard let converter = AVAudioConverter(from: source, to: mono),
              let encoder = opus_encoder_create(48000, 1, 2048, nil) else { throw CocoaError(.coderInvalidValue) }
        self.converter = converter
        self.encoder = encoder
        self.socket = socket
        self.codec = codec
        self.automatic = automatic
    }
    deinit { opus_encoder_destroy(encoder) }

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
                    if hangover == 0 { socket.send(.data(Data([1, codec]))) { _ in } }
                }
                if hangover == 0 { samples.removeFirst(960); continue }
            }
            var packet = [UInt8](repeating: 0, count: 1275)
            let n = opus_encode_float(encoder, samples, 960, &packet, 1275)
            samples.removeFirst(960)
            if n > 0 {
                socket.send(.data(Data([1, codec]) + Data(packet.prefix(Int(n))))) { _ in }
            }
        }
    }
}

final class Voice {
    private let engine = AVAudioEngine()
    private var players = [Int: AVAudioPlayerNode]()
    private var decoders = [Int: OpaquePointer]()
    private var capture: Capture?

    private func activate() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setPreferredSampleRate(48000)
        try session.setActive(true)
    }

    func play(_ data: Data) throws {
        guard data.count > 4, data[0] == 2, [4,5].contains(data[1]) else { return }
        let id = Int(data[2]) * 256 + Int(data[3])
        if players[id] == nil {
            if players.count >= 64 { return }
            if !engine.isRunning { try activate() }
            guard let decoder = opus_decoder_create(48000, 1, nil) else { return }
            decoders[id] = decoder
            let player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: mono)
            players[id] = player
        }
        guard let player = players[id], let decoder = decoders[id],
              let buffer = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 5760),
              let pcm = buffer.floatChannelData else { return }
        let count = opus_decode_float(decoder, Array(data.dropFirst(4)), Int32(data.count - 4), pcm[0], 5760, 0)
        guard count > 0 else { return }
        buffer.frameLength = AVAudioFrameCount(count)
        if !engine.isRunning { try engine.start() }
        player.scheduleBuffer(buffer)
        if !player.isPlaying { player.play() }
    }

    func record(codec: UInt8, socket: URLSessionWebSocketTask, automatic: Bool) throws {
        guard capture == nil else { return }
        try activate()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CocoaError(.coderInvalidValue) }
        let capture = try Capture(format, socket, codec, automatic)
        self.capture = capture
        input.installTap(onBus: 0, bufferSize: 960, format: format) { buffer, _ in
            capture.consume(buffer)
        }
        if !engine.isRunning { try engine.start() }
    }

    func end() {
        guard let capture else { return }
        engine.inputNode.removeTap(onBus: 0)
        capture.socket.send(.data(Data([1, capture.codec]))) { _ in }
        self.capture = nil
    }

    func stop() {
        end()
        engine.stop()
        for player in players.values { player.stop(); engine.detach(player) }
        players.removeAll()
        for decoder in decoders.values { opus_decoder_destroy(decoder) }
        decoders.removeAll()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
