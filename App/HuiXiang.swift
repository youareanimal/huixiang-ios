import SwiftUI

@main struct HuiXiang: App {
    @StateObject private var session = Session()
    var body: some Scene {
        WindowGroup {
            Group {
                if session.connected, let snapshot = session.state {
                    Room(snapshot: snapshot)
                } else {
                    Lobby()
                }
            }
            .environmentObject(session)
            .tint(.indigo)
            .alert("回响", isPresented: Binding(get: { !session.notice.isEmpty }, set: { if !$0 { session.notice = "" } })) {
                Button("知道了") { session.notice = "" }
            } message: { Text(session.notice) }
        }
    }
}

struct Lobby: View {
    @EnvironmentObject var session: Session
    @AppStorage("directMode") private var direct = false
    @AppStorage("gateway") private var gateway = ""
    @AppStorage("nickname") private var nick = ""
    @AppStorage("saved") private var saved = ""
    @State private var token = ""
    @State private var email = ""
    @State private var pass = ""
    @State private var otp = ""
    @State private var address = ""
    @State private var password = ""
    @State private var channel = ""
    @State private var channelPass = ""
    @State private var account = false
    private var favorites: [String] { saved.components(separatedBy: "\n").filter { !$0.isEmpty } }
    private var loggedIn: Bool { !session.username.isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("连接方式", selection: $direct) {
                        Text("原生直连").tag(true)
                        Text("回响网关").tag(false)
                    }.pickerStyle(.segmented).disabled(loggedIn)
                    .onChange(of: direct) {
                        account = false
                        password = ""
                        channelPass = ""
                    }
                } footer: {
                    if direct { Text("游客直连支持频道管理、文字和 Opus 语音。账号、文件与视频请使用网关。") }
                }
                if !direct {
                Section {
                    TextField("https://网关域名", text: $gateway).keyboardType(.URL)
                    SecureField("访问口令（可选）", text: $token)
                } header: { Text("回响网关") }
                footer: { Text("登录凭据、语音和文件会经过该网关。请仅使用你信任的服务器。") }
                .disabled(loggedIn || session.busy)
                }
                Section {
                    if loggedIn {
                        Label(session.username, systemImage: "person.crop.circle.fill")
                        NavigationLink {
                            Friends()
                        } label: {
                            Label("好友与云聊天", systemImage: "person.2")
                        }.badge(session.inbox.unread.values.reduce(0, +))
                        Picker("同步身份", selection: $session.selected) {
                            ForEach(session.identities) { Text($0.name).tag($0.id) }
                        }
                        Button("退出账号", role: .destructive) { password = ""; session.close() }
                    } else {
                        if !direct {
                        Picker("身份", selection: $account) {
                            Text("游客").tag(false)
                            Text("myTeamSpeak").tag(true)
                        }.pickerStyle(.segmented)
                        }
                        if account && !direct {
                            TextField("邮箱", text: $email).keyboardType(.emailAddress)
                            SecureField("密码", text: $pass)
                            SecureField("二步验证码（可选）", text: $otp)
                            Button("登录") {
                                session.start(gateway, token: token, command: ["t":"account","act":"login","email":email,"password":pass,"otp":otp])
                                pass = ""
                                otp = ""
                            }.disabled(session.busy || email.isEmpty || pass.isEmpty)
                        } else {
                            TextField("昵称", text: $nick)
                        }
                    }
                }
                if !account || loggedIn {
                    Section("TeamSpeak") {
                        HStack {
                            TextField("服务器地址或邀请链接", text: $address).keyboardType(.URL)
                            Button {
                                if let target = Endpoint(address) {
                                    let host = target.host.contains(":") ? "[\(target.host)]" : target.host
                                    let item = "\(host):\(target.port)"
                                    saved = ([item] + favorites.filter { $0 != item }).joined(separator: "\n")
                                }
                            } label: { Image(systemName: "bookmark.badge.plus") }
                            .accessibilityLabel("保存地址").buttonStyle(.glass).disabled(Endpoint(address) == nil)
                        }
                        SecureField("服务器密码（可选）", text: $password)
                        DisclosureGroup("指定频道") {
                            TextField("频道路径", text: $channel)
                            SecureField("频道密码", text: $channelPass)
                        }
                    }
                    if !session.bookmarks.isEmpty {
                        Section("云书签") {
                            ForEach(session.bookmarks) { item in
                                Button(item.name.isEmpty ? item.address : item.name) {
                                    address = item.address
                                    password = item.password
                                }
                            }
                        }
                    }
                    if !favorites.isEmpty {
                        Section("我的收藏") {
                            ForEach(favorites, id: \.self) { item in
                                Button(item) { address = item; password = "" }
                            }.onDelete { indices in
                                var list = favorites
                                list.remove(atOffsets: indices)
                                saved = list.joined(separator: "\n")
                            }
                        }
                    }
                }
            }
            .disabled(session.busy)
            .navigationTitle("回响")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink { Preferences() } label: { Image(systemName: "gearshape") }
                }
                ToolbarItem(placement: .topBarTrailing) { NavigationLink("离线体验") { Tour() } }
            }
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .scrollContentBackground(.hidden)
            .background(LinearGradient(colors: [.indigo.opacity(0.17), .cyan.opacity(0.06), .clear], startPoint: .topLeading, endPoint: .bottomTrailing).ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                if session.busy {
                    VStack(spacing: 10) {
                        ProgressView(session.status)
                        Button("取消连接") { session.close() }.buttonStyle(.glass)
                    }.padding().glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24)).padding()
                } else if !account || loggedIn {
                    Button(action: connect) {
                        Label("连接服务器", systemImage: "waveform").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent).controlSize(.large).padding()
                    .disabled(Endpoint(address) == nil || (!direct && gateway.isEmpty) || (loggedIn ? session.selected.isEmpty : nick.trimmingCharacters(in: .whitespaces).isEmpty))
                }
            }
        }
    }

    private func connect() {
        guard let target = Endpoint(address) else { return }
        var command: [String:Any] = ["t":"connect","host":target.host,"port":target.port,
            "nickname":loggedIn ? session.username : nick,"guest":!loggedIn,
            "password":password,"channel":channel,"channelPassword":channelPass]
        if loggedIn { command["cloudIdentityId"] = session.selected }
        if direct { session.startDirect(command) }
        else { session.start(gateway, token: token, command: command) }
    }
}
