import Foundation

struct Member: Decodable, Identifiable {
    let id: Int
    let nickname: String
    let uid: String
    let talking, inputMuted, outputMuted, away: Bool
}
struct Channel: Decodable, Identifiable {
    let id, codec: Int
    let name, topic: String
    let password, spacer: Bool
    let clients: [Member]
    let children: [Channel]
    var flattened: [Channel] { [self] + children.flatMap { $0.flattened } }
}
struct Snapshot: Decodable {
    let phase, serverName: String
    let ownId, ownChannel: Int
    let tree: [Channel]
    let away, inputMuted, outputMuted: Bool
    let error, fileToken: String?
    var channels: [Channel] { tree.flatMap { $0.flattened } }
    var current: Channel? { channels.first { $0.id == ownChannel } }
}
struct Identity: Decodable, Identifiable { let id, name: String }
struct Bookmark: Decodable, Identifiable { let id, name, address, password: String }
struct Chat: Decodable, Hashable {
    let name, text: String
    let peerUid: String?
    let from, channel, mode: Int
    let time: Int64
}
struct Entry: Decodable { let name: String; let folder: Bool; let size: Int64 }
struct Endpoint {
    let host: String
    let port: Int
    init?(_ address: String) {
        let raw = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let u = URLComponents(string: raw.contains("://") ? raw : "ts3server://" + raw),
              u.scheme == "ts3server", let host = u.host, !host.isEmpty, u.user == nil else { return nil }
        let query = u.queryItems?.first { $0.name == "port" }?.value
        guard let port = Int(query ?? String(u.port ?? 9987)), (1...65535).contains(port) else { return nil }
        self.host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        self.port = port
    }
}

struct RetryPolicy {
    private(set) var attempts = 0
    mutating func nextDelay() -> Int? {
        guard attempts < 5 else { return nil }
        defer { attempts += 1 }
        return 1 << attempts
    }
}

enum ThreadKey: Hashable {
    case channel(Int)
    case member(String)
}

extension Chat {
    var thread: ThreadKey? {
        if mode == 2 { return .channel(channel) }
        if mode == 1, let peerUid, !peerUid.isEmpty { return .member(peerUid) }
        return nil
    }
}

struct Transcript {
    private(set) var lines = [Chat]()
    private(set) var unread = [ThreadKey: Int]()
    var visible: ThreadKey? {
        didSet { if let visible { unread[visible] = nil } }
    }

    mutating func append(_ line: Chat, ownID: Int) {
        guard let thread = line.thread else { return }
        lines.append(line)
        if lines.count > 2000 { lines.removeFirst(lines.count - 2000) }
        if thread != visible && line.from != ownID { unread[thread, default: 0] += 1 }
    }

    mutating func merge(_ history: [Chat]) {
        let known = Set(lines)
        lines.append(contentsOf: history.filter { !known.contains($0) })
        lines.sort { $0.time < $1.time }
    }
}
