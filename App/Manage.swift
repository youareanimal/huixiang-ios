import SwiftUI

enum Operation: Identifiable {
    case create(Int), rename(Channel), remove(Channel), kick(Member), ban(Member)
    var id: String { title }
    var title: String {
        switch self {
        case .create: return "创建频道"
        case .rename: return "重命名频道"
        case .remove: return "删除频道"
        case .kick: return "移出服务器"
        case .ban: return "封禁成员"
        }
    }
}

struct Manage: View {
    @EnvironmentObject var session: Session
    @Environment(\.dismiss) private var dismiss
    let action: Operation
    @State private var name = ""
    @State private var reason = ""
    @State private var password = ""
    @State private var seconds = 3600
    @State private var kind = "temporary"
    var body: some View {
        NavigationStack {
            Form {
                switch action {
                case .create:
                    TextField("频道名称", text: $name)
                    SecureField("频道密码（可选）", text: $password)
                    Picker("类型", selection: $kind) {
                        Text("临时").tag("temporary")
                        Text("半永久").tag("semi")
                        Text("永久").tag("permanent")
                    }
                case .rename(let channel):
                    TextField("频道名称", text: $name).onAppear { name = channel.name }
                case .remove(let channel):
                    Text("确定删除「\(channel.name)」？此操作无法撤销。")
                case .kick(let member), .ban(let member):
                    Text(member.nickname)
                    TextField("原因", text: $reason)
                    if case .ban = action {
                        Picker("封禁时长", selection: $seconds) {
                            Text("1 小时").tag(3600)
                            Text("1 天").tag(86400)
                            Text("7 天").tag(604800)
                        }
                    }
                }
                Button(action.title, role: destructive ? .destructive : nil) { submit() }
                    .disabled(!destructive && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .navigationTitle(action.title)
            .toolbar { Button("取消") { dismiss() } }
        }.presentationDetents([.medium,.large])
    }
    var destructive: Bool {
        switch action {
        case .create, .rename: return false
        default: return true
        }
    }
    func submit() {
        var request: [String:Any]
        switch action {
        case .create(let parent):
            request = ["act":"create","name":name,"parent":parent,"kind":kind,"password":!password.isEmpty,"newPassword":password]
        case .rename(let channel): request = ["act":"edit","cid":channel.id,"name":name]
        case .remove(let channel): request = ["act":"delete","cid":channel.id]
        case .kick(let member), .ban(let member):
            guard session.state?.channels.flatMap({ $0.clients }).contains(where: { $0.id == member.id && $0.uid == member.uid }) == true else {
                dismiss()
                session.notice = "该成员已离开"
                return
            }
            request = ["act":"kick","clid":member.id,"reason":reason,"fromChannel":false]
            if session.direct { request["expectedUID"] = member.uid }
            if case .ban = action { request["act"] = "ban"; request["seconds"] = seconds }
        }
        request["t"] = "channel"
        session.send(request)
        dismiss()
    }
}
