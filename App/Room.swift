import SwiftUI

struct Room: View {
    @EnvironmentObject var session: Session
    let snapshot: Snapshot
    @State private var operation: Operation?
    @State private var peer: Member?
    @State private var tab = 0
    @State private var locked: Channel?
    @State private var password = ""
    @AppStorage("ptt") private var ptt = false
    var body: some View {
        TabView(selection: $tab) {
            Tab("频道", systemImage: "waveform", value: 0) {
                NavigationStack {
                    List {
                        ForEach(snapshot.tree) { row($0, depth: 0) }
                    }
                    .navigationTitle(snapshot.serverName)
                    .toolbar {
                        Menu {
                            Button("创建频道") { operation = .create(0) }
                            Toggle("语音活动检测", isOn: $session.automatic)
                                .onChange(of: session.automatic) { session.microphone(false) }
                                .disabled(ptt)
                            Toggle("按住说话", isOn: $ptt)
                                .onChange(of: ptt) { session.automatic = false; session.microphone(false) }
                            Button(snapshot.away ? "返回" : "暂离") { session.send(["t":"away","away":!snapshot.away]) }
                            Button("断开并退出", role: .destructive) { session.close() }
                        } label: { Image(systemName: "ellipsis") }
                    }
                    .safeAreaInset(edge: .bottom) { controls }
                }
            }
            Tab("聊天", systemImage: "bubble.left.and.bubble.right", value: 1) {
                Conversation(snapshot: snapshot, peer: $peer)
            }
            Tab("文件", systemImage: "folder", value: 2) { Files(channel: snapshot.ownChannel) }
        }
        .sheet(item: $operation) { Manage(action: $0) }
        .alert("频道密码", isPresented: Binding(get: { locked != nil }, set: { if !$0 { locked = nil } }), presenting: locked) { channel in
            SecureField("密码", text: $password)
            Button("加入") { session.send(["t":"join","cid":channel.id,"password":password]); password = "" }
            Button("取消", role: .cancel) { password = "" }
        }
    }

    private func row(_ channel: Channel, depth: Int) -> AnyView {
        AnyView(Group {
            Button {
                if snapshot.ownChannel == channel.id { return }
                if channel.password { locked = channel }
                else { session.send(["t":"join","cid":channel.id]) }
            } label: {
                HStack {
                    Label(channel.name, systemImage: channel.password ? "lock.fill" : "number")
                    Spacer()
                    if snapshot.ownChannel == channel.id { Image(systemName: "waveform") }
                    Text("\(channel.clients.count)").foregroundStyle(.secondary)
                }
            }.contextMenu {
                Button("新建子频道") { operation = .create(channel.id) }
                Button("重命名") { operation = .rename(channel) }
                Button("删除", role: .destructive) { operation = .remove(channel) }
            }.disabled(channel.spacer)
            .padding(.leading, CGFloat(min(depth, 5)) * 12)
            ForEach(channel.clients) { member in
                Menu {
                    if member.id != snapshot.ownId {
                        Button("移出服务器", role: .destructive) { operation = .kick(member) }
                        Button("封禁", role: .destructive) { operation = .ban(member) }
                    }
                    Button("私聊") { peer = member; tab = 1 }
                    Button("戳一戳") { session.send(["t":"poke","clid":member.id]) }
                } label: {
                    HStack {
                        Image(systemName: member.talking ? "waveform.circle.fill" : "person.circle")
                            .foregroundStyle(member.talking ? Color.green : Color.secondary)
                        Text(member.nickname).foregroundStyle(.primary)
                        Spacer()
                        if member.away { Image(systemName: "moon") }
                        if member.inputMuted { Image(systemName: "mic.slash") }
                        if member.outputMuted { Image(systemName: "speaker.slash") }
                    }
                }.padding(.leading, CGFloat(min(depth, 5) + 1) * 12)
            }
            ForEach(channel.children) { row($0, depth: depth + 1) }
        })
    }

    private var controls: some View {
        GlassEffectContainer {
            HStack {
                Button {
                    session.muted.toggle()
                    if session.muted { session.microphone(false) }
                    session.send(["t":"mute","input":!session.mic,"output":session.muted])
                } label: {
                    Label("扬声器", systemImage: session.muted ? "speaker.slash.fill" : "speaker.wave.2.fill").labelStyle(.iconOnly)
                }.buttonStyle(.glass)
                if ptt {
                    Text(session.mic ? "松开结束" : "按住说话").padding().glassEffect(.regular.interactive())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { _ in
                            if !session.mic && !session.muted { session.microphone(true) }
                        }.onEnded { _ in session.microphone(false) })
                        .onDisappear { session.microphone(false) }
                } else {
                    Button(session.mic ? "关闭麦克风" : "打开麦克风", systemImage: session.mic ? "mic.fill" : "mic.slash.fill") {
                        session.microphone(!session.mic)
                    }.buttonStyle(.glassProminent).disabled(session.muted)
                }
            }.controlSize(.large).padding()
        }
    }
}

struct Conversation: View {
    @EnvironmentObject var session: Session
    let snapshot: Snapshot
    @Binding var peer: Member?
    @State private var draft = ""
    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(session.messages.enumerated()), id: \.offset) { _, line in
                    if peer == nil ? (line.mode == 2 && line.channel == snapshot.ownChannel) :
                        (line.mode == 1 && line.peerUid == peer?.uid) {
                        VStack(alignment: .leading) {
                            Text(line.name).font(.caption).foregroundStyle(.secondary)
                            Text(line.text).textSelection(.enabled)
                        }
                    }
                }
            }
            .defaultScrollAnchor(.bottom)
            .navigationTitle(peer?.nickname ?? snapshot.current?.name ?? "频道")
            .toolbar {
                Menu("会话") {
                    Button("当前频道") { peer = nil }
                    ForEach(snapshot.channels.flatMap { $0.clients }) { member in
                        Button(member.nickname) { peer = member }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack {
                    TextField("输入消息", text: $draft, axis: .vertical).lineLimit(1...4).padding().glassEffect()
                    Button("发送") {
                        session.send(["t":"say","text":draft,"client":peer?.id ?? 0,"channel":peer == nil ? snapshot.ownChannel : 0])
                        draft = ""
                    }.buttonStyle(.glassProminent).disabled(draft.isEmpty || (peer != nil && !snapshot.channels.flatMap { $0.clients }.contains { $0.id == peer?.id && $0.uid == peer?.uid }))
                }.padding()
            }
        }
    }
}
