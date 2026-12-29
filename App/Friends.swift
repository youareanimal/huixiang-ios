import SwiftUI

extension Session {
    func connectCloud() {
        guard !username.isEmpty, !["connecting", "connected"].contains(inbox.phase) else { return }
        inbox.error = ""
        inbox.phase = "connecting"
        inbox.rooms.removeAll()
        send(["t":"cloud", "act":"connect"])
        watchCloud("connect")
    }

    func openCloud(_ friend: Friend) {
        guard inbox.contacts.contains(where: { $0.id == friend.id && $0.matrixId == friend.matrixId }) else {
            inbox.error = "好友资料已变更，请返回好友列表重新选择"
            return
        }
        guard inbox.phase == "connected", inbox.fetching.insert(friend.id).inserted else { return }
        inbox.error = ""
        inbox.rooms[friend.id] = nil
        send(["t":"cloud", "act":"open", "friendId":friend.id])
        watchCloud("open:" + friend.id)
    }

    func cloudHistory(_ room: String) {
        guard inbox.phase == "connected", inbox.fetching.insert(room).inserted else { return }
        send(["t":"cloud", "act":"history", "roomId":room])
        watchCloud("history:" + room)
    }

    func sendCloud(_ room: String) {
        guard let text = inbox.prepareSend(room) else { return }
        inbox.error = ""
        send(["t":"cloud", "act":"send", "roomId":room, "text":text])
        watchCloud("send:" + room)
    }
}

struct Friends: View {
    @EnvironmentObject private var session: Session
    @State private var query = ""
    @AppStorage("cloudReadReceipts") private var receipts = false
    private var contacts: [Friend] {
        session.inbox.contacts.filter {
            query.isEmpty || $0.displayName.localizedCaseInsensitiveContains(query)
                || $0.subtitle.localizedCaseInsensitiveContains(query)
        }
    }
    var body: some View {
        List {
            Section {
                Toggle("发送已读回执", isOn: $receipts)
            } footer: {
                Text("云消息通过回响网关收发。首次打开会话时，网关可能创建聊天室并邀请对方。")
            }
            if session.inbox.phase != "connected" {
                if session.inbox.phase == "connecting" {
                    ProgressView("正在连接云聊天…")
                } else {
                    Button("连接云聊天") { session.connectCloud() }
                }
            }
            if !session.inbox.error.isEmpty {
                Text(session.inbox.error).foregroundStyle(.orange)
            }
            if session.inbox.loading { ProgressView("正在加载联系人…") }
            else if contacts.isEmpty {
                ContentUnavailableView(query.isEmpty ? "暂无好友" : "未找到好友", systemImage: "person.2")
            }
            ForEach(contacts) { friend in
                let room = session.inbox.rooms[friend.id] ?? ""
                let preview = session.inbox.lines[room]?.last?.displayText
                let available = !(friend.matrixId ?? "").isEmpty
                NavigationLink {
                    CloudConversation(friend: friend)
                } label: {
                    HStack(spacing: 12) {
                        Text(String(friend.displayName.prefix(1))).font(.headline)
                            .frame(width: 44, height: 44)
                            .background(.indigo.opacity(0.15), in: Circle())
                        VStack(alignment: .leading, spacing: 5) {
                            Text(friend.displayName).font(.headline)
                            Text(available ? (preview ?? friend.subtitle) : "未启用云聊天")
                                .lineLimit(1).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }.badge(session.inbox.unread[room] ?? 0)
                 .disabled(!available || session.inbox.phase != "connected")
            }
        }
        .navigationTitle("好友")
        .searchable(text: $query, prompt: "搜索好友")
        .onAppear { session.connectCloud() }
        .toolbar {
            Button("刷新", systemImage: "arrow.clockwise") {
                session.send(["t":"account","act":"refresh"])
                if session.inbox.phase == "connected" {
                    session.send(["t":"cloud","act":"refresh"])
                } else { session.connectCloud() }
            }
        }
    }
}

private struct CloudConversation: View {
    @EnvironmentObject private var session: Session
    @Environment(\.scenePhase) private var phase
    let friend: Friend
    @State private var visible = false
    @State private var lastRead: String?
    @State private var confirmed = false
    @AppStorage("cloudReadReceipts") private var receipts = false
    private var room: String? {
        guard confirmed, session.inbox.contacts.contains(where: {
            $0.id == friend.id && $0.matrixId == friend.matrixId
        }) else { return nil }
        return session.inbox.rooms[friend.id]
    }
    private var messages: [CloudLine] { session.inbox.lines[room ?? ""] ?? [] }

    private func markRead() {
        guard visible, phase == .active, let room, session.inbox.phase == "connected" else { return }
        session.inbox.visibleRoom = room
        session.inbox.unread[room] = nil
        guard receipts, let last = messages.last, last.id != lastRead else { return }
        lastRead = last.id
        session.send(["t":"cloud","act":"read","roomId":room,"eventId":last.id])
    }

    var body: some View {
        VStack(spacing: 8) {
            if !session.inbox.error.isEmpty {
                Text(session.inbox.error).font(.callout).foregroundStyle(.orange)
            }
            if session.inbox.phase != "connected" {
                Button("重新连接") { session.connectCloud() }.buttonStyle(.glass)
            } else if !confirmed {
                ContentUnavailableView {
                    Label("与" + friend.displayName + "聊天", systemImage: "bubble.left.and.bubble.right")
                } description: {
                    Text("如果还没有会话，网关可能创建聊天室并向对方发送邀请。")
                } actions: {
                    Button("打开会话") {
                        confirmed = true
                        session.openCloud(friend)
                    }.buttonStyle(.glassProminent)
                }
            } else if let room {
                timeline(room)
                if session.inbox.locked.contains(room) {
                    Label("加密会话暂不支持收发", systemImage: "lock.fill").padding()
                } else {
                    composer(room)
                }
            } else if session.inbox.fetching.contains(friend.id) {
                ProgressView("正在打开会话…")
            } else {
                Button("重新打开会话") { session.openCloud(friend) }.buttonStyle(.glass)
            }
        }
        .navigationTitle(friend.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            visible = true
            if !confirmed && session.inbox.rooms[friend.id] != nil {
                confirmed = true
                session.openCloud(friend)
            }
            markRead()
        }
        .onDisappear { visible = false; session.inbox.visibleRoom = nil }
        .onChange(of: session.inbox.phase) {
            if visible && confirmed && session.inbox.phase == "connected" { session.openCloud(friend) }
        }
        .onChange(of: phase) {
            if phase == .active { markRead() }
            else { session.inbox.visibleRoom = nil }
        }
        .onChange(of: room) { markRead() }
        .onChange(of: messages.last?.id) { markRead() }
    }

    private func timeline(_ room: String) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 14) {
                    if session.inbox.fetching.contains(room) { ProgressView() }
                    else if session.inbox.more.contains(room) {
                        Button("更早的消息") { session.cloudHistory(room) }.buttonStyle(.glass)
                    }
                    if messages.isEmpty { Text("还没有消息").foregroundStyle(.secondary) }
                    ForEach(messages) { line in
                        let mine = line.sender == session.inbox.userID
                        VStack(alignment: mine ? .trailing : .leading, spacing: 4) {
                            Text(line.displayText).textSelection(.enabled).padding(12)
                                .foregroundStyle(mine ? Color.white : Color.primary)
                                .background(mine ? Color.indigo : Color.secondary.opacity(0.13),
                                            in: RoundedRectangle(cornerRadius: 18))
                            Text(Date(timeIntervalSince1970: Double(line.time) / 1000), style: .time)
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        .padding(mine ? .leading : .trailing, 36)
                        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
                    }
                }.padding()
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: messages.last?.id) {
                if let id = messages.last?.id { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
    }

    private func composer(_ room: String) -> some View {
        let text = (session.inbox.drafts[room] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let sending = session.inbox.pending[room] != nil
        return VStack {
            if text.utf16.count > 4096 { Text("消息过长，请分开发送").foregroundStyle(.orange) }
            HStack {
                TextField("发送云消息", text: Binding(
                    get: { session.inbox.drafts[room] ?? "" },
                    set: { session.inbox.drafts[room] = $0 }
                ), axis: .vertical).lineLimit(1...4).padding()
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24))
                if sending { ProgressView() }
                else {
                    Button("发送", systemImage: "arrow.up") { session.sendCloud(room) }
                        .labelStyle(.iconOnly).buttonStyle(.glassProminent).controlSize(.large)
                        .disabled(text.isEmpty || text.utf16.count > 4096)
                }
            }
        }.padding()
    }
}
