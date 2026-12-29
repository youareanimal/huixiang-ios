import SwiftUI

#if !os(iOS)
@main struct TourApp: App {
    var body: some Scene { WindowGroup { Tour() } }
}
#endif

struct Tour: View {
    @State private var page = 0
    @State private var room = 0
    @State private var silent = true
    @State private var sound = true
    @State private var sent = false
    let rooms = ["午后茶馆", "游戏小队", "自习室"]
    let groups = [["小满", "阿泽"], ["林一", "北辰", "栗子"], ["夏至"]]
    let tabs = ["频道", "聊天", "文件"]
    let icons = ["waveform", "bubble.left.and.bubble.right", "folder"]
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.16, green: 0.14, blue: 0.39), Color(red: 0.06, green: 0.09, blue: 0.18), Color(red: 0.04, green: 0.21, blue: 0.27)], startPoint: .topLeading, endPoint: .bottomTrailing).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Image(systemName: "waveform").font(.title)
                    Text("回响").font(.largeTitle).bold()
                    Spacer()
                    Text("离线体验").font(.caption).padding(10).background(Color.white.opacity(0.12), in: Capsule())
                }
                Text("星河社区  ·  7 人在线").foregroundColor(.white.opacity(0.7))
                ScrollView {
                    VStack(spacing: 12) {
                        if page == 0 {
                            ForEach(0..<3, id: \.self) { i in
                                Button {
                                    room = i
                                    silent = true
                                    sent = false
                                } label: {
                                    VStack(alignment: .leading, spacing: 12) {
                                        HStack {
                                            Image(systemName: room == i ? "waveform" : "number")
                                            Text(rooms[i]).font(.headline)
                                            Spacer()
                                            Text(room == i ? "已加入" : "加入").font(.caption)
                                        }.foregroundColor(room == i ? .mint : .white)
                                        ForEach(groups[i], id: \.self) { name in
                                            person(name, name == "小满")
                                        }
                                        if room == i { person("我", !silent) }
                                    }.padding().background(Color.white.opacity(room == i ? 0.16 : 0.07), in: RoundedRectangle(cornerRadius: 22))
                                }.buttonStyle(.plain)
                            }
                        } else if page == 1 {
                            card(rooms[room], "频道消息")
                            card(groups[room][0], "晚上好，听得到吗？")
                            if sent { card("我", "听得很清楚！") }
                            else { Button("回复「听得很清楚！」") { sent = true }.buttonStyle(.borderedProminent) }
                        } else {
                            card(rooms[room], "频道文件 · 仅展示")
                            card("社区指南.pdf", "1.2 MB")
                            card("聚会合照.jpg", "3.6 MB")
                        }
                    }
                }
                HStack {
                    Button { sound.toggle(); if !sound { silent = true } } label: {
                        Image(systemName: sound ? "speaker.wave.2.fill" : "speaker.slash.fill").padding()
                    }
                    Button { silent.toggle() } label: {
                        Label(silent ? "打开麦克风" : "关闭麦克风", systemImage: silent ? "mic.slash.fill" : "mic.fill").padding().frame(maxWidth: .infinity)
                    }.disabled(!sound)
                }.tourGlass()
                HStack {
                    ForEach(0..<3, id: \.self) { i in
                        Button { page = i } label: {
                            VStack(spacing: 5) {
                                Image(systemName: icons[i])
                                Text(tabs[i]).font(.caption)
                            }.frame(maxWidth: .infinity).padding(.vertical, 10)
                             .background(Color.white.opacity(page == i ? 0.16 : 0), in: Capsule())
                        }
                    }
                }.padding(5).tourGlass()
            }.padding(20).foregroundColor(.white).buttonStyle(.plain)
        }
    }
    func person(_ name: String, _ talking: Bool) -> some View {
        HStack {
            Image(systemName: "person.circle.fill").font(.title2)
            Text(name)
            Spacer()
            Image(systemName: talking ? "waveform" : "mic.slash")
        }.foregroundColor(talking ? .mint : .white.opacity(0.8))
    }
    func card(_ name: String, _ info: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(name).font(.headline)
            Text(info).foregroundColor(.white.opacity(0.75))
        }.frame(maxWidth: .infinity, alignment: .leading).padding().background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 20))
    }
}

extension View {
    func tourGlass() -> some View {
        #if os(iOS)
        self.glassEffect(.regular, in: Capsule())
        #else
        self.background(Color.white.opacity(0.12), in: Capsule())
        #endif
    }
}
