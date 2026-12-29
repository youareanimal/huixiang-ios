import SwiftUI

struct Conversation: View {
    @EnvironmentObject var session: Session
    let snapshot: Snapshot
    @Binding var peer: Member?
    @State private var search = ""
    @State private var visible = false
    @Environment(\.scenePhase) private var phase

    private var thread: ThreadKey {
        if let peer { return .member(peer.uid) }
        return .channel(snapshot.ownChannel)
    }
    private var members: [Member] {
        snapshot.channels.flatMap { $0.clients }.filter { !$0.uid.isEmpty && $0.id != snapshot.ownId }
    }
    private var offlinePeers: [Member] {
        var seen = Set(members.map(\.uid))
        return session.transcript.lines.reversed().compactMap { line in
            guard line.mode == 1, line.from != snapshot.ownId,
                  let uid = line.peerUid, !uid.isEmpty, seen.insert(uid).inserted else { return nil }
            return Member(id: line.from, nickname: line.name, uid: uid, talking: false,
                          inputMuted: false, outputMuted: false, away: true)
        }
    }
    private var recipient: Member? { members.first { $0.uid == peer?.uid } }
    private var lines: [Chat] {
        session.transcript.lines.filter {
            $0.thread == thread && (search.isEmpty || $0.text.localizedCaseInsensitiveContains(search)
                || $0.name.localizedCaseInsensitiveContains(search))
        }
    }
    private func updateVisibility() {
        session.transcript.visible = visible && phase == .active && search.isEmpty ? thread : nil
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 14) {
                        if peer == nil {
                            if session.loadingHistory { ProgressView() }
                            else if session.moreHistory {
                                Button("加载更早的消息") { session.earlierMessages() }.buttonStyle(.glass)
                            }
                        }
                        if lines.isEmpty && !session.loadingHistory {
                            ContentUnavailableView(search.isEmpty ? "还没有消息" : "没有匹配的消息",
                                                   systemImage: "bubble.left.and.bubble.right")
                        }
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            Bubble(line: line, mine: line.from == snapshot.ownId)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }.padding()
                }
                .defaultScrollAnchor(.bottom)
                .onChange(of: lines.last) { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: thread) {
                    search = ""
                    updateVisibility()
                    proxy.scrollTo("end", anchor: .bottom)
                }
            }
            .navigationTitle(peer?.nickname ?? snapshot.current?.name ?? "频道")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "搜索消息或发言人")
            .toolbar {
                Menu("会话") {
                    Button(label("当前频道", .channel(snapshot.ownChannel))) { peer = nil }
                    ForEach(offlinePeers, id: \.uid) { member in
                        Button(label(member.nickname + "（离线）", .member(member.uid))) { peer = member }
                    }
                    ForEach(members) { member in
                        Button(label(member.nickname, .member(member.uid))) { peer = member }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { composer }
        }
        .onAppear { visible = true; updateVisibility() }
        .onDisappear { visible = false; updateVisibility() }
        .onChange(of: phase) { updateVisibility() }
        .onChange(of: search) { updateVisibility() }
    }

    private func label(_ title: String, _ key: ThreadKey) -> String {
        guard let n = session.transcript.unread[key] else { return title }
        return "\(title) · \(n) 条未读"
    }

    private var composer: some View {
        let key = thread
        let body = (session.drafts[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let offline = peer != nil && recipient == nil
        return HStack(alignment: .bottom) {
            TextField(offline ? "对方已离线" : "输入消息", text: Binding(
                get: { session.drafts[key] ?? "" }, set: { session.drafts[key] = $0 }
            ), axis: .vertical)
            .lineLimit(1...4).padding().glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24))
            Button("发送", systemImage: "arrow.up") {
                guard key == thread, !offline, !body.isEmpty else { return }
                session.send(["t":"say","text":body,"client":recipient?.id ?? 0,
                              "channel":peer == nil ? snapshot.ownChannel : 0])
                session.drafts[key] = nil
            }.labelStyle(.iconOnly).buttonStyle(.glassProminent).controlSize(.large)
             .disabled(body.isEmpty || offline)
        }.padding()
    }
}

private struct Bubble: View {
    let line: Chat
    let mine: Bool
    var body: some View {
        VStack(alignment: mine ? .trailing : .leading, spacing: 5) {
            HStack {
                Text(line.name).fontWeight(.medium)
                Text(Date(timeIntervalSince1970: Double(line.time) / 1000), style: .time)
            }.font(.caption).foregroundStyle(.secondary)
            Text(line.text).textSelection(.enabled).padding(12)
                .foregroundStyle(mine ? Color.white : Color.primary)
                .background(mine ? Color.indigo : Color.secondary.opacity(0.13), in: RoundedRectangle(cornerRadius: 18))
        }
        .padding(mine ? .leading : .trailing, 36)
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }
}
