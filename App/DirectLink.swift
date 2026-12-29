import Foundation

protocol VoiceTransport: AnyObject {
    func transmit(_ packet: Data)
}
extension URLSessionWebSocketTask: VoiceTransport {
    func transmit(_ packet: Data) { send(.data(packet)) { _ in } }
}

/// Serialize access from the microphone tap and the main actor. Rust owns the UDP socket.
final class DirectLink: VoiceTransport {
    private let lock = NSLock()
    private var handle: OpaquePointer?
    init(_ config: Data) throws {
        handle = config.withUnsafeBytes { hx_open($0.bindMemory(to: UInt8.self).baseAddress, config.count) }
        if handle == nil { throw URLError(.cannotConnectToHost) }
    }
    func transmit(_ packet: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { return }
        _ = packet.withUnsafeBytes { hx_send(handle, $0.bindMemory(to: UInt8.self).baseAddress, packet.count) }
    }
    func next() throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { return nil }
        var pointer: UnsafeMutablePointer<UInt8>?
        let length = hx_poll(handle, &pointer)
        if length < 0 { throw URLError(.networkConnectionLost) }
        guard length > 0, let pointer else { return nil }
        defer { hx_free(pointer, length) }
        return Data(bytes: pointer, count: length)
    }
    func close() {
        lock.lock()
        defer { lock.unlock() }
        if let handle { hx_close(handle) }
        handle = nil
    }
    deinit { close() }
}
