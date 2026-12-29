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
    @Published var inbox = CloudInbox()
    @Published var transcript = Transcript()
    @Published var moreHistory = false
    @Published var loadingHistory = false
    @Published var status = "正在连接…"
    private struct Target {
        let gateway: String
        let token: String
        let command: [String: Any]
        let account: String
    }
    private var target: Target?
    private var gatewayToken = ""
    private var retry = RetryPolicy()
    private var retryTask: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var lastFrame = ContinuousClock.now
    private var canResume = false
    private var waitingForIdentity = false
    private var previouslyConnected = false
    private var micGeneration = 0
    @Published var files = [Entry]()
    @Published var directory = "/"
    @Published var automatic = false
    @Published var mic = false
    @Published var muted = false
    @Published var drafts: [ThreadKey: String] = [:]
    @Published private(set) var volumes: [String: Int] = [:]
    @Published private(set) var speakers = Set<Int>()
    private var spokeAt: [Int: ContinuousClock.Instant] = [:]
    private var link: DirectLink?
    var direct: Bool { link != nil }
    let video = Video()
    private var suspendedAudio = false
    private var socket: URLSessionWebSocketTask?
    private var origin: URL?
    private let voice = Voice()
    private var network = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
    var connected: Bool { state?.phase == "connected" }

    private var cloudDeadlines: [String: Task<Void, Never>] = [:]

    func watchCloud(_ key: String) {
        cloudDeadlines[key]?.cancel()
        cloudDeadlines[key] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(45)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.cloudDeadlines[key] = nil
            let id = String(key.drop(while: { $0 != ":" }).dropFirst())
            if key == "connect" {
                guard self.inbox.phase == "connecting" else { return }
                self.inbox.phase = "error"
            } else if key.hasPrefix("send:") {
                guard self.inbox.pending.removeValue(forKey: id) != nil else { return }
                self.inbox.error = "未收到发送确认，请核对会话后再重试"
                return
            } else {
                guard self.inbox.fetching.remove(id) != nil else { return }
            }
            self.inbox.error = "云聊天请求超时，请重试"
        }
    }

    private func resetTransport() {
        video.stop(notify: false)
        suspendedAudio = false
        speakers.removeAll()
        spokeAt.removeAll()
        link?.close()
        link = nil
        cloudDeadlines.values.forEach { $0.cancel() }
        cloudDeadlines.removeAll()
        timeout?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        state = nil
        files = []
        directory = "/"
        micGeneration += 1
        mic = false
        voice.stop()
        waitingForIdentity = false
        loadingHistory = false
        moreHistory = false
        transcript.visible = nil
        inbox.visibleRoom = nil
        inbox.phase = "idle"
        inbox.pending.removeAll()
        inbox.fetching.removeAll()
    }

    func close() {
        retryTask?.cancel()
        retryTask = nil
        retry = RetryPolicy()
        resetTransport()
        let previous = network
        if let origin, canResume {
            var request = URLRequest(url: origin.appending(path: "account/resume"))
            request.httpMethod = "DELETE"
            previous.dataTask(with: request).resume()
            previous.finishTasksAndInvalidate()
        } else { previous.invalidateAndCancel() }
        network = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        canResume = false
        previouslyConnected = false
        target = nil
        gatewayToken = ""
        origin = nil
        busy = false
        username = ""
        selected = ""
        identities = []
        bookmarks = []
        inbox = CloudInbox()
        transcript = Transcript()
        drafts = [:]
        volumes = [:]
        voice.configure([:])
        muted = false
        status = "正在连接…"
    }

    private func failed(_ error: Error, on ws: URLSessionWebSocketTask) {
        guard socket === ws else { return }
        let code = (error as? URLError)?.code
        let permanent = error is DecodingError || code == .userAuthenticationRequired ||
            code == .serverCertificateUntrusted || ws.closeCode == .policyViolation
        guard previouslyConnected, !permanent, let target,
              target.account.isEmpty || canResume, let delay = retry.nextDelay() else {
            close()
            notice = error.localizedDescription
            return
        }
        resetTransport()
        busy = true
        status = "连接中断，" + String(delay) + " 秒后重试（" + String(retry.attempts) + "/5）"
        retryTask = Task {
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled else { return }
            status = "正在重新连接…"
            open(target.gateway, token: target.token, command: target.command)
        }
    }

    private func armTimeout(_ ws: URLSessionWebSocketTask) {
        timeout?.cancel()
        timeout = Task {
            do { try await Task.sleep(for: .seconds(40)) } catch { return }
            if busy { failed(URLError(.timedOut), on: ws) }
        }
    }

    func startDirect(_ config: [String:Any]) {
        guard !busy, let identityKey = URL(string:"huixiang://direct-guest") else { return }
        close()
        origin = identityKey
        var options = config
        options["identity"] = Guest.read(identityKey)
        do {
            let transport = try DirectLink(Data(try Self.json(options).utf8))
            link = transport
            busy = true
            status = "正在直连 TeamSpeak…"
            Task {
                var deadline = ContinuousClock.now.advanced(by: .seconds(60))
                do {
                    while link === transport {
                        for _ in 0..<32 {
                            guard let frame = try transport.next() else { break }
                            if frame.first == 2 { play(frame) }
                            else { try receive(String(decoding: frame, as: UTF8.self)) }
                            guard link === transport else { return }
                        }
                        if !spokeAt.isEmpty {
                            let now = ContinuousClock.now
                            for (id, last) in spokeAt where last.duration(to: now) > .milliseconds(350) {
                                speakers.remove(id)
                                spokeAt.removeValue(forKey: id)
                            }
                        }
                        if connected { deadline = .now.advanced(by: .seconds(60)) }
                        else if ContinuousClock.now > deadline { throw URLError(.timedOut) }
                        try await Task.sleep(for: .milliseconds(12))
                    }
                } catch {
                    guard link === transport else { return }
                    close()
                    notice = error.localizedDescription
                }
            }
        } catch { close(); notice = error.localizedDescription }
    }

    func background(allowVoice: Bool, allowMic: Bool) {
        video.stop()
        if !allowVoice || !allowMic { microphone(false) }
        if !allowVoice {
            suspendedAudio = true
            voice.stop()
        }
    }

    func foreground() { suspendedAudio = false }

    private func play(_ data: Data) {
        if direct && data.count > 4 {
            let id = Int(data[2]) * 256 + Int(data[3])
            spokeAt[id] = .now
            if !speakers.contains(id) { speakers.insert(id) }
        }
        guard connected, !muted, !suspendedAudio else { return }
        do { try voice.play(data) }
        catch { muted = true; microphone(false); notice = error.localizedDescription }
    }

    func start(_ gateway: String, token: String, command: [String: Any]) {
        guard !busy else { return }
        notice = ""
        if let socket, !username.isEmpty {
            guard command["t"] as? String == "connect", let origin else { return }
            target = Target(gateway: origin.absoluteString, token: gatewayToken, command: command, account: username)
            busy = true
            armTimeout(socket)
            send(command)
            return
        }
        if socket != nil { close() }
        target = nil
        if command["guest"] as? Bool == true {
            target = Target(gateway: gateway, token: token, command: command, account: "")
        }
        open(gateway, token: token, command: command)
    }

    private func open(_ gateway: String, token: String, command: [String: Any]) {
        guard var parts = URLComponents(string: gateway), parts.scheme == "https",
              parts.host != nil, parts.user == nil, parts.password == nil,
              ["","/"].contains(parts.path), parts.query == nil, parts.fragment == nil,
              let base = parts.url else { notice = "请输入可信的 HTTPS 网关根地址"; return }
        parts.scheme = "wss"
        parts.path = "/ws"
        guard let url = parts.url else { return }
        gatewayToken = token
        waitingForIdentity = previouslyConnected && target?.account.isEmpty == false
        var command = command
        if command["guest"] as? Bool == true {
            command["identity"] = Guest.read(base)
        }
        origin = base
        let ws = network.webSocketTask(with: url)
        socket = ws
        busy = true
        lastFrame = .now
        armTimeout(ws)
        ws.resume()
        Task {
            while socket === ws {
                try? await Task.sleep(for: .seconds(20))
                guard socket === ws else { return }
                if lastFrame.duration(to: .now) > .seconds(55) {
                    failed(URLError(.timedOut), on: ws)
                    return
                }
                send(["t":"ping","v":Int(Date().timeIntervalSince1970)])
            }
        }
        Task {
            do {
                guard ws === socket else { return }
                if !token.isEmpty {
                    try await ws.send(.string(Self.json(["t":"auth","token":token])))
                    guard case .string(let reply) = try await ws.receive(),
                          Self.object(reply)?["t"] as? String == "ready" else { throw URLError(.userAuthenticationRequired) }
                }
                guard socket === ws else { return }
                if !waitingForIdentity { try await ws.send(.string(Self.json(command))) }
                while ws === socket {
                    let frame = try await ws.receive()
                    guard ws === socket else { return }
                    lastFrame = .now
                    switch frame {
                    case .string(let text): try receive(text)
                    case .data(let data):
                        play(data)
                    @unknown default: break
                    }
                }
            } catch {
                guard ws === socket else { return }
                failed(error, on: ws)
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
        if let link {
            if let value = try? Self.json(map) { link.transmit(Data(value.utf8)) }
            return
        }
        guard let ws = socket, let text = try? Self.json(map) else { return }
        Task {
            guard ws === socket else { return }
            do { try await ws.send(.string(text)) }
            catch { failed(error, on: ws) }
        }
    }
    func receive(_ text: String) throws {
        guard let packet = Self.object(text) else { return }
        let decoder = JSONDecoder()
        let data = Data(text.utf8)
        if let kind = packet["t"] as? String,
           ["contacts", "cloud", "cloudChat", "cloudMessage", "cloudSend"].contains(kind) {
            do {
                let event = try decoder.decode(CloudEvent.self, from: data)
                if kind == "cloudChat", let friend = event.friendId, !friend.isEmpty,
                   let room = event.roomId, !room.isEmpty, event.peer?.isEmpty != false {
                    inbox.fetching.remove(friend)
                    inbox.rooms[friend] = nil
                    inbox.error = "无法确认对方身份，已停止打开会话"
                    return
                }
                let before = inbox.unread
                inbox.apply(event)
                if let room = event.roomId, let line = event.message,
                   inbox.unread[room, default: 0] > (before[room] ?? 0) {
                    Alerts.post("好友云消息", detail: line.displayText, group: "cloud")
                }
            } catch {
                inbox.fetching.removeAll()
                inbox.error = "好友数据格式不兼容，请更新网关"
            }
            return
        }
        if let message = packet["error"] as? String, !message.isEmpty {
            notice = message
            if packet["t"] as? String == "history" { loadingHistory = false }
            if packet["t"] as? String == "state" {
                busy = false
                if previouslyConnected && !connected { close(); return }
            }
        }
        switch packet["t"] as? String {
        case "disconnect":
            close()
            notice = packet["error"] as? String ?? "已断开"
        case "recovering":
            microphone(false)
            voice.stop()
            state = nil
            busy = true
            status = "正在恢复直连…"
        case "stream":
            video.receive(packet, members: Set(state?.current?.clients.map { $0.id } ?? []))
        case "remember":
            guard let id = packet["resume"] as? String, let origin, let ws = socket else { return }
            var request = URLRequest(url: origin.appending(path: "account/resume"))
            request.httpMethod = "POST"
            request.httpBody = Data(id.utf8)
            let client = network
            Task {
                guard ws === socket else { return }
                let response = try? await client.data(for: request).1
                if ws === socket { canResume = (response as? HTTPURLResponse)?.statusCode == 204 }
            }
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
            transcript.merge(history)
            loadingHistory = false
            moreHistory = !history.isEmpty && packet["more"] as? Bool == true && transcript.lines.count < 2000
        case "state":
            let next = try decoder.decode(Snapshot.self, from: data)
            let changed = !connected || state?.ownChannel != next.ownChannel
            if next.phase == "connected" {
                busy = false
                previouslyConnected = true
                retry = RetryPolicy()
                timeout?.cancel()
                if changed {
                    moreHistory = false
                    speakers.removeAll()
                    spokeAt.removeAll()
                    video.stop()
                    video.signal = { [weak self] payload in
                        var message = payload
                        message["t"] = "stream"
                        self?.send(message)
                    }
                    loadingHistory = !direct
                    microphone(false)
                    voice.stop()
                    if !direct { send(["t":"history","channel":next.ownChannel,"before":0,"limit":50]) }
                    files = []
                    directory = "/"
                }
            } else if connected {
                close()
                notice = next.error ?? "服务器连接已断开"
                return
            }
            state = next
            if video.mode != nil { video.reconcile(Set(next.current?.clients.map { $0.id } ?? [])) }
            applyVolumes()
        case "account":
            let phase = packet["phase"] as? String
            if phase == "signedIn" {
                username = packet["username"] as? String ?? ""
                identities = try decoder.decode([Identity].self, from: JSONSerialization.data(withJSONObject: packet["identities"] ?? []))
                if !identities.contains(where: { $0.id == selected }) {
                    selected = identities.first { $0.name.lowercased() == "default" }?.id ?? identities.first?.id ?? ""
                }
                if waitingForIdentity, let target {
                    if packet["identitiesLoading"] as? Bool == true { return }
                    guard username == target.account, let id = target.command["cloudIdentityId"] as? String,
                          identities.contains(where: { $0.id == id }) else {
                        close()
                        notice = "无法恢复原账号身份，请重新登录"
                        return
                    }
                    selected = id
                    waitingForIdentity = false
                    send(target.command)
                } else if target == nil { busy = false }
            } else if phase == "guest", packet["error"] is String { close() }
        case "bookmarks":
            if let list = packet["items"] as? [Any] {
                bookmarks = try decoder.decode([Bookmark].self, from: JSONSerialization.data(withJSONObject:list))
            }
        case "chat":
            let line = try decoder.decode(Chat.self, from: data)
            transcript.append(line, ownID: state?.ownId ?? 0)
            if line.from != state?.ownId && (line.mode == 1 || UserDefaults.standard.bool(forKey: "channelAlerts")) {
                Alerts.post(line.mode == 1 ? "收到私聊" : "频道消息", detail: line.name + " · " + line.text, group: "server")
            }
        case "poke":
            Alerts.post("收到戳一戳", detail: packet["name"] as? String ?? "成员", group: "poke")
            notice = "\(packet["name"] as? String ?? "成员") 戳了你"
        case "files":
            if packet["cid"] as? Int == state?.ownChannel, packet["path"] as? String == directory,
               let list = packet["entries"] as? [Any] {
                files = try decoder.decode([Entry].self, from: JSONSerialization.data(withJSONObject:list))
            }
        default: break
        }
    }
    func setVolume(_ percent: Int, for uid: String) {
        guard !uid.isEmpty else { return }
        volumes[uid] = min(100, max(0, percent))
        applyVolumes()
    }

    private func applyVolumes() {
        var levels: [Int: Float] = [:]
        for member in state?.current?.clients ?? [] {
            if let value = volumes[member.uid] { levels[member.id] = Float(value) / 100 }
        }
        voice.configure(levels)
    }

    func toggleOutput() {
        muted.toggle()
        if muted {
            microphone(false)
            voice.silence()
        } else {
            send(["t":"mute","input":!mic,"output":false])
        }
    }

    func audioInterrupted() {
        guard connected else { return }
        microphone(false)
        voice.stop()
    }

    func earlierMessages() {
        guard !loadingHistory, moreHistory, let state,
              let first = transcript.lines.first(where: { $0.thread == .channel(state.ownChannel) }) else { return }
        loadingHistory = true
        send(["t":"history", "channel":state.ownChannel, "before":first.time, "limit":50])
    }

    func microphone(_ enabled: Bool) {
        micGeneration += 1
        let generation = micGeneration
        guard !enabled || (connected && !muted) else { return }
        mic = enabled
        if !enabled {
            voice.end()
            send(["t":"mute","input":true,"output":muted])
            return
        }
        let transport: VoiceTransport? = link.map { $0 as VoiceTransport } ?? socket.map { $0 as VoiceTransport }
        guard let ws = transport, let codec = state?.current?.codec, [4,5].contains(codec) else {
            mic = false
            notice = "当前频道不支持 Opus"
            return
        }
        Task {
            let allowed = await AVAudioApplication.requestRecordPermission()
            guard mic, generation == micGeneration, connected else { return }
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
