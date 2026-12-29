import SwiftUI
import UserNotifications

@MainActor enum Alerts {
    static func post(_ title: String, detail: String, group: String) {
        guard UIApplication.shared.applicationState == .background,
              UserDefaults.standard.bool(forKey: "messageAlerts") else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = UserDefaults.standard.bool(forKey: "alertDetails") ? String(detail.prefix(140)) : "打开回响查看"
        content.sound = .default
        content.threadIdentifier = group
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil),
            withCompletionHandler: nil)
    }
}

struct Preferences: View {
    @AppStorage("messageAlerts") var alerts = false
    @AppStorage("alertDetails") var details = false
    @AppStorage("backgroundVoice") var background = true
    @AppStorage("backgroundMic") var backgroundMic = false
    @AppStorage("channelAlerts") var channels = false
    @State private var denied = false
    var body: some View {
        Form {
            Section {
                Toggle("后台保持语音", isOn: $background)
                Toggle("切到后台时保留已开启的麦克风", isOn: $backgroundMic)
                    .disabled(!background)
            } footer: {
                Text("按住说话和视频共享进入后台后停止。系统可能暂停没有活跃音频的连接。")
            }
            Section {
                Toggle("后台新消息提醒", isOn: $alerts)
                    .onChange(of: alerts) {
                        guard alerts else { return }
                        Task {
                            let allowed = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert,.sound])
                            if allowed != true { alerts = false; denied = true }
                        }
                    }
                Toggle("包含频道消息", isOn: $channels).disabled(!alerts)
                Toggle("通知显示内容", isOn: $details).disabled(!alerts)
                if denied, let url = URL(string: UIApplication.openSettingsURLString) {
                    Link("在系统设置中允许通知", destination: url)
                }
            } footer: { Text("仅在应用仍能接收消息时通知。默认隐藏消息正文。") }
        }.navigationTitle("语音与通知")
    }
}
