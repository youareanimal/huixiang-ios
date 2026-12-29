import Foundation

struct Member: Decodable, Identifiable {
    let id: Int
    let nickname: String
    let uid: String
    var streaming: Bool?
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

struct Friend: Decodable, Identifiable {
    let id, name, subtitle: String
    let matrixId: String?
    var displayName: String { name.isEmpty ? id : name }
}

struct CloudLine: Decodable, Identifiable {
    let id, sender, body: String
    let time: Int64
    let encrypted: Bool
    var displayText: String { encrypted ? "加密消息，当前客户端无法读取" : body }
}

struct CloudEvent: Decodable {
    let t: String
    let phase, userId, roomId, friendId, peer, error, errorText: String?
    let loading, encrypted, more, ok: Bool?
    let items: [Friend]?
    let messages: [CloudLine]?
    let message: CloudLine?
}

struct CloudInbox {
    var contacts = [Friend]()
    var loading = false
    var phase = "idle"
    var userID = ""
    var error = ""
    var rooms: [String: String] = [:]
    var lines: [String: [CloudLine]] = [:]
    var drafts: [String: String] = [:]
    var pending: [String: String] = [:]
    var more = Set<String>()
    var locked = Set<String>()
    var unread: [String: Int] = [:]
    var fetching = Set<String>()
    var visibleRoom: String?

    mutating func prepareSend(_ room: String) -> String? {
        let body = (drafts[room] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase == "connected", rooms.values.contains(room), !locked.contains(room),
              pending[room] == nil, !body.isEmpty, body.utf16.count <= 4096 else { return nil }
        pending[room] = drafts[room]
        return body
    }

    mutating func apply(_ event: CloudEvent) {
        if let problem = event.errorText ?? event.error, !problem.isEmpty { error = problem }
        switch event.t {
        case "contacts":
            contacts = event.items ?? []
            loading = event.loading ?? false
        case "cloud":
            phase = event.phase ?? "idle"
            userID = event.userId ?? ""
            if phase != "connected" {
                pending.removeAll()
                fetching.removeAll()
            }
        case "cloudChat":
            let friend = event.friendId ?? ""
            fetching.remove(friend)
            guard let room = event.roomId, !room.isEmpty else { return }
            fetching.remove(room)
            if !friend.isEmpty {
                guard let contact = contacts.first(where: { $0.id == friend }),
                      event.peer == nil || event.peer == contact.matrixId else {
                    error = "好友身份不匹配，请刷新联系人"
                    return
                }
                rooms[friend] = room
            }
            if event.encrypted == true { locked.insert(room) }
            if event.more == true { more.insert(room) } else { more.remove(room) }
            merge(event.messages ?? [], in: room)
        case "cloudMessage":
            guard let room = event.roomId, let line = event.message,
                  lines[room]?.contains(where: { $0.id == line.id }) != true else { return }
            merge([line], in: room)
            if line.sender != userID && visibleRoom != room { unread[room, default: 0] += 1 }
        case "cloudSend":
            guard let room = event.roomId, let sent = pending.removeValue(forKey: room) else { return }
            if event.ok == true && drafts[room] == sent { drafts[room] = nil }
        default: break
        }
    }

    private mutating func merge(_ page: [CloudLine], in room: String) {
        var merged = lines[room] ?? []
        var known = Set(merged.map(\.id))
        for item in page where known.insert(item.id).inserted {
            if item.encrypted { locked.insert(room) }
            merged.append(item)
        }
        merged.sort { $0.time < $1.time }
        lines[room] = merged
    }
}
