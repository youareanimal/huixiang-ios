import SwiftUI
import AVFoundation

struct Room: View {
    @EnvironmentObject var session: Session
    let snapshot: Snapshot
    @Environment(\.scenePhase) private var phase
    @State private var search = ""
    @State private var operation: Operation?
    @State private var peer: Member?
    @State private var tab = 0
    @State private var locked: Channel?
    @State private var password = ""
    @AppStorage("backgroundVoice") private var backgroundVoice = true
    @AppStorage("backgroundMic") private var backgroundMic = false
    @AppStorage("ptt") private var ptt = false
    var body: some View {
        TabView(selection: $tab) {
            Tab("频道", systemImage: "waveform", value: 0) {
                NavigationStack {
                    List {
                        if search.isEmpty {
                            ForEach(snapshot.tree) { row($0, depth: 0) }
                        } else {
                            ForEach(snapshot.channels.filter { channel in
                                channel.name.localizedCaseInsensitiveContains(search) ||
                                channel.clients.contains { $0.nickname.localizedCaseInsensitiveContains(search) }
                            }) { row($0, depth: 0) }
                        }
                    }
                    .navigationTitle(snapshot.serverName)
                    .searchable(text: $search, prompt: "搜索频道或成员")
                    .toolbar {
                        Menu {
                            NavigationLink("语音与通知") { Preferences() }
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
            .badge(session.transcript.unread.values.reduce(0, +))
            if !session.username.isEmpty {
                Tab("好友", systemImage: "person.2", value: 3) {
                    NavigationStack { Friends() }
                }.badge(session.inbox.unread.values.reduce(0, +))
            }
            if !session.direct {
                Tab("视频", systemImage: "video", value: 4) { VideoPanel(video: session.video, snapshot: snapshot) }
                Tab("文件", systemImage: "folder", value: 2) { Files(channel: snapshot.ownChannel) }
            }
        }
        .safeAreaInset(edge: .top) { SharingIndicator(video: session.video) }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
            if note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
                session.audioInterrupted()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { note in
            if note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                session.audioInterrupted()
                if !session.muted { session.toggleOutput() }
            }
        }
        .onChange(of: phase) {
            if phase == .background { session.background(allowVoice: backgroundVoice, allowMic: backgroundMic && !ptt) }
            if phase == .active { session.foreground() }
            if phase != .active && ptt { session.microphone(false) }
        }
        .onChange(of: tab) {
            if tab != 0 && ptt { session.microphone(false) }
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
                    if member.id != snapshot.ownId && (!session.direct || !member.uid.isEmpty) {
                        Button("移出服务器", role: .destructive) { operation = .kick(member) }
                        Button("封禁", role: .destructive) { operation = .ban(member) }
                    }
                    if !member.uid.isEmpty && member.id != snapshot.ownId {
                        Button("私聊") { peer = member; tab = 1 }
                        Menu("本地音量") {
                            Picker("本地音量", selection: Binding(
                                get: { session.volumes[member.uid] ?? 100 },
                                set: { session.setVolume($0, for: member.uid) }
                            )) {
                                Text("静音").tag(0)
                                ForEach([25, 50, 75, 100], id: \.self) { value in
                                    Text("\(value)%").tag(value)
                                }
                            }
                        }
                    }
                    Button("戳一戳") { session.send(["t":"poke","clid":member.id]) }
                } label: {
                    HStack {
                        let talking = member.talking || session.speakers.contains(member.id)
                        Image(systemName: talking ? "waveform.circle.fill" : "person.circle")
                            .foregroundStyle(talking ? Color.green : Color.secondary)
                        Text(member.nickname).foregroundStyle(.primary)
                        Spacer()
                        if let level = session.volumes[member.uid], level < 100 {
                            Text(level == 0 ? "本地静音" : "\(level)%").font(.caption)
                        }
                        if member.away { Image(systemName: "moon") }
                        if member.inputMuted { Image(systemName: "mic.slash") }
                        if member.outputMuted { Image(systemName: "speaker.slash") }
                    }
                }.padding(.leading, CGFloat(min(depth, 5) + 1) * 12)
            }
            if search.isEmpty {
                ForEach(channel.children) { row($0, depth: depth + 1) }
            }
        })
    }

    private var controls: some View {
        GlassEffectContainer {
            HStack {
                Button {
                    session.toggleOutput()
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
