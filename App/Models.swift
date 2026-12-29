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
struct Chat: Decodable {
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
