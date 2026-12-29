import AVFoundation
import SwiftUI
import Combine

@MainActor final class Session: ObservableObject {
    @Published var state: Snapshot?
    @Published var notice = ""
    @Published var busy = false
    @Published var username = ""
    @Published var identities = [Identity]()
    @Published var selected = ""
    @Published var bookmarks = [Bookmark]()
    @Published var messages = [Chat]()
    @Published var files = [Entry]()
    @Published var directory = "/"
    @Published var automatic = false
    @Published var mic = false
    @Published var muted = false
    private var socket: URLSessionWebSocketTask?
    private var origin: URL?
    private let voice = Voice()
    private let network = URLSession(configuration: .ephemeral)
    var connected: Bool { state?.phase == "connected" }

    func close() {
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        origin = nil
        state = nil
        busy = false
        username = ""
        selected = ""
        identities = []
        bookmarks = []
        messages = []
        files = []
        directory = "/"
        mic = false
        muted = false
        voice.stop()
    }

    func start(_ gateway: String, token: String, command: [String: Any]) {
        guard !busy else { return }
        notice = ""
        if socket != nil && !username.isEmpty {
            busy = true
            send(command)
            return
        }
        guard var parts = URLComponents(string: gateway), parts.scheme == "https",
              parts.host != nil, parts.user == nil, parts.password == nil,
              ["","/"].contains(parts.path), parts.query == nil, parts.fragment == nil,
              let base = parts.url else { notice = "请输入可信的 HTTPS 网关根地址"; return }
        parts.scheme = "wss"
        parts.path = "/ws"
        guard let url = parts.url else { return }
        if socket != nil { close() }
        var command = command
        if command["guest"] as? Bool == true {
            command["identity"] = Guest.read(base)
        }
        origin = base
        let ws = network.webSocketTask(with: url)
        socket = ws
        busy = true
        ws.resume()
        Task {
            while socket === ws {
                try? await Task.sleep(for: .seconds(20))
                guard socket === ws else { return }
                send(["t":"ping","v":Int(Date().timeIntervalSince1970)])
            }
        }
        Task {
            do {
                if !token.isEmpty {
                    try await ws.send(.string(Self.json(["t":"auth","token":token])))
                    guard case .string(let reply) = try await ws.receive(),
                          Self.object(reply)?["t"] as? String == "ready" else { throw URLError(.userAuthenticationRequired) }
                }
                try await ws.send(.string(Self.json(command)))
                while ws === socket {
                    let frame = try await ws.receive()
                    guard ws === socket else { return }
                    switch frame {
                    case .string(let text): try receive(text)
                    case .data(let data):
                        if connected && !muted {
                            do { try voice.play(data) }
                            catch { muted = true; microphone(false); notice = error.localizedDescription }
                        }
                    @unknown default: break
                    }
                }
            } catch {
                guard ws === socket else { return }
                close()
                notice = error.localizedDescription
            }
        }
    }

    static func json(_ map: [String:Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: map), as: UTF8.self)
    }
    static func object(_ text: String) -> [String:Any]? {
        try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String:Any]
    }
    func send(_ map: [String:Any]) {
        guard let ws = socket, let text = try? Self.json(map) else { return }
        Task {
            do { try await ws.send(.string(text)) }
            catch { if socket === ws { close(); notice = error.localizedDescription } }
        }
    }
    func receive(_ text: String) throws {
        guard let packet = Self.object(text) else { return }
        let decoder = JSONDecoder()
        let data = Data(text.utf8)
        if let message = packet["error"] as? String, !message.isEmpty {
            notice = message
            busy = false
        }
        switch packet["t"] as? String {
        case "identity":
            if let origin, username.isEmpty, let value = packet["v"] as? String {
                Guest.store(value, for: origin)
            }
        case "history":
            guard let channel = packet["channel"] as? Int, channel == state?.ownChannel,
                  let rows = packet["lines"] as? [[String:Any]] else { return }
            let history = try rows.map { line -> Chat in
                var record = line
                record["channel"] = channel
                record["mode"] = 2
                return try decoder.decode(Chat.self, from: JSONSerialization.data(withJSONObject: record))
            }
            for item in history where !messages.contains(where: { $0.channel == item.channel && $0.mode == 2 && $0.time == item.time && $0.text == item.text && $0.from == item.from }) {
                messages.append(item)
            }
            messages.sort { $0.time < $1.time }
        case "state":
            let next = try decoder.decode(Snapshot.self, from: data)
            let changed = !connected || state?.ownChannel != next.ownChannel
            if next.phase == "connected" {
                busy = false
                if changed {
                    microphone(false)
                    voice.stop()
                    send(["t":"history","channel":next.ownChannel,"before":0,"limit":50])
                    files = []
                    directory = "/"
                }
            } else if connected {
                close()
                notice = next.error ?? "服务器连接已断开"
                return
            }
            state = next
        case "account":
            let phase = packet["phase"] as? String
            if phase == "signedIn" {
                username = packet["username"] as? String ?? ""
                identities = try decoder.decode([Identity].self, from: JSONSerialization.data(withJSONObject: packet["identities"] ?? []))
                if !identities.contains(where: { $0.id == selected }) {
                    selected = identities.first { $0.name.lowercased() == "default" }?.id ?? identities.first?.id ?? ""
                }
                if !connected { busy = false }
            } else if phase == "guest", packet["error"] is String { close() }
        case "bookmarks":
            if let list = packet["items"] as? [Any] {
                bookmarks = try decoder.decode([Bookmark].self, from: JSONSerialization.data(withJSONObject:list))
            }
        case "chat":
            messages.append(try decoder.decode(Chat.self, from: data))
            if messages.count > 500 { messages.removeFirst() }
        case "poke": notice = "\(packet["name"] as? String ?? "成员") 戳了你"
        case "files":
            if packet["cid"] as? Int == state?.ownChannel, packet["path"] as? String == directory,
               let list = packet["entries"] as? [Any] {
                files = try decoder.decode([Entry].self, from: JSONSerialization.data(withJSONObject:list))
            }
        default: break
        }
    }
    func microphone(_ enabled: Bool) {
        mic = enabled
        if !enabled {
            voice.end()
            send(["t":"mute","input":true,"output":muted])
            return
        }
        guard let ws = socket, let codec = state?.current?.codec, [4,5].contains(codec) else {
            mic = false
            notice = "当前频道不支持 Opus"
            return
        }
        Task {
            let allowed = await AVAudioApplication.requestRecordPermission()
            guard mic, ws === socket else { return }
            do {
                guard allowed else { throw URLError(.noPermissionsToReadFile) }
                try voice.record(codec: UInt8(codec), socket: ws, automatic: automatic)
                send(["t":"mute","input":false,"output":muted])
            } catch { microphone(false); notice = error.localizedDescription }
        }
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

extension Session {
    func list(_ path: String) {
        guard let state else { return }
        directory = path
        files = []
        send(["t":"file","act":"list","cid":state.ownChannel,"path":path])
    }

    func transfer(name: String, source: URL? = nil) async throws -> URL? {
        guard let origin, let state, let token = state.fileToken, !token.isEmpty,
              !name.contains("/"), !name.isEmpty, name != ".", name != ".." else { throw URLError(.badURL) }
        let folder = directory
        let path = (folder as NSString).appendingPathComponent(name)
        let url = origin.appending(path: source == nil ? "files/download" : "files/upload")
            .appending(queryItems: [URLQueryItem(name:"cid", value:String(state.ownChannel)),
                                    URLQueryItem(name:"path", value:path), URLQueryItem(name:"overwrite", value:"0")])
        var request = URLRequest(url: url)
        request.setValue(token, forHTTPHeaderField: "X-File-Token")
        func validate(_ response: URLResponse) throws {
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  self.state?.fileToken == token, self.state?.ownChannel == state.ownChannel else {
                throw URLError(.badServerResponse)
            }
        }
        if let source {
            let access = source.startAccessingSecurityScopedResource()
            defer { if access { source.stopAccessingSecurityScopedResource() } }
            request.httpMethod = "POST"
            let (_, response) = try await network.upload(for: request, fromFile: source, delegate: NoRedirect())
            try validate(response)
            if directory == folder { list(folder) }
            return nil
        }
        let (temp, response) = try await network.download(for: request, delegate: NoRedirect())
        try validate(response)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let result = root.appendingPathComponent(name)
        try FileManager.default.moveItem(at: temp, to: result)
        return result
    }
}
